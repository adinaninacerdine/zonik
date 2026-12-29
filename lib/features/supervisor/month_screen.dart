import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import '../../core/brand.dart';
import 'rotation_plan.dart';
import 'shifts_screen.dart';
import 'supervisor_controller.dart';
import 'supervisor_models.dart';

/// Planifier une semaine ou un mois depuis le téléphone : horaires des postes,
/// équipe et rythme, préparation, publication (administrateur). Mêmes routes
/// et mêmes règles que l'écran Planning du tableau de bord : ce qui est fait
/// ici s'y retrouve, et inversement.

const _months = [
  'janvier', 'février', 'mars', 'avril', 'mai', 'juin', 'juillet', //
  'août', 'septembre', 'octobre', 'novembre', 'décembre',
];
const _weekdays = ['lun.', 'mar.', 'mer.', 'jeu.', 'ven.', 'sam.', 'dim.'];

String _two(int n) => n.toString().padLeft(2, '0');
String _dayMonth(DateTime d) => '${_two(d.day)}/${_two(d.month)}';
String _dayLabel(DateTime d) =>
    '${_weekdays[d.weekday - 1]} ${_dayMonth(d)}';
String _plural(int n, String one, String many) => '$n ${n > 1 ? many : one}';

/// « janvier 2027 » ou « Semaine du 28/12 au 03/01 ».
String _spanLabel(PlanUnit unit, PlanSpan s) => unit == PlanUnit.month
    ? '${_months[s.from.month - 1]} ${s.from.year}'
    : 'Semaine du ${_dayMonth(s.from)} au ${_dayMonth(s.last)}';

String _hm(DateTime d) {
  final l = d.toLocal();
  return '${_two(l.hour)}:${_two(l.minute)}';
}

int _missing(SupShift s) {
  final n = s.agentsRequired - s.assignments.where((a) => a.expected).length;
  return n < 0 ? 0 : n;
}

String _message(Object e) {
  if (e is! ApiException) return 'Erreur inattendue : $e';
  if (e.isForbidden) {
    return 'Votre compte n\'a pas le droit de modifier le planning.';
  }
  if (e.isNetwork) return '${e.message} Planifier demande une connexion.';
  return e.message;
}

String _outcomeText(RotationOutcome o) {
  final parts = <String>[
    o.assigned == 0
        ? 'Aucune nouvelle affectation.'
        : '${_plural(o.assigned, 'affectation posée', 'affectations posées')}.',
    if (o.full > 0)
      '${_plural(o.full, 'place était déjà prise', 'places étaient déjà prises')}.',
    if (o.refusals.isNotEmpty)
      '${_plural(o.refusals.length, 'refusée', 'refusées')} par les règles : '
          '${o.refusals.take(3).join(' ; ')}'
          '${o.refusals.length > 3 ? '…' : ''}',
  ];
  return parts.join(' ');
}

/// Tout ce qu'il faut savoir d'une période pour la planifier.
class _PlanData {
  const _PlanData({
    required this.posts,
    required this.rotations,
    required this.shifts,
    required this.sites,
    required this.agents,
    required this.periods,
    required this.openSpans,
  });

  final List<SupPost> posts;
  final Map<String, SupRotation> rotations;
  final List<SupShift> shifts;
  final List<SupSite> sites;
  final List<SupEmployee> agents;

  /// Périodes enregistrées, publiées ou en brouillon.
  final List<SupPeriod> periods;

  /// Jours planifiables qui ne sont pas encore publiés : les seuls où les
  /// équipes se placent d'office.
  final List<PlanSpan> openSpans;

  /// Postes qui ont des horaires : les seuls que l'on puisse planifier.
  List<SupPost> get plannable =>
      posts.where((p) => p.coverage.isNotEmpty).toList();

  List<SupSite> get sitesWithoutHours {
    final covered = {for (final p in plannable) p.siteId};
    return sites.where((s) => !covered.contains(s.id)).toList();
  }

  List<SupShift> shiftsOf(String postId) =>
      shifts.where((s) => s.postId == postId).toList();
}

PlanSpan _spanOfPeriod(SupPeriod p) =>
    (from: DateTime.parse(p.start), last: DateTime.parse(p.end));

class PlanScreen extends ConsumerStatefulWidget {
  const PlanScreen({super.key});

  @override
  ConsumerState<PlanScreen> createState() => _PlanScreenState();
}

class _PlanScreenState extends ConsumerState<PlanScreen> {
  PlanUnit _unit = PlanUnit.week;
  late PlanSpan _span;
  _PlanData? _data;
  String? _error;
  bool _loading = false;

  /// Travail en cours (« Préparation… »), null si rien.
  String? _busy;

  /// Dernier résultat, affiché en haut de l'écran.
  String? _notice;

  @override
  void initState() {
    super.initState();
    _span = defaultSpan(_unit, DateTime.now());
    _start();
  }

  /// Reprend le dernier choix semaine / mois fait sur ce téléphone.
  Future<void> _start() async {
    String? saved;
    try {
      saved = await ref.read(supervisorRepositoryProvider).lastPlanUnit();
    } catch (_) {
      // Sans choix enregistré : la semaine.
    }
    if (!mounted) return;
    if (saved == PlanUnit.month.name) {
      setState(() {
        _unit = PlanUnit.month;
        _span = defaultSpan(_unit, DateTime.now());
      });
    }
    await _load();
  }

  bool get _hasPrevious =>
      plannableSpan(moveSpan(_unit, _span, -1), DateTime.now()) != null;

  void _show(PlanUnit unit, PlanSpan span) {
    setState(() {
      _unit = unit;
      _span = span;
      _data = null;
      _notice = null;
    });
    _load();
  }

  Future<void> _changeUnit(PlanUnit unit) async {
    if (unit == _unit || _busy != null) return;
    _show(unit, defaultSpan(unit, DateTime.now()));
    try {
      await ref.read(supervisorRepositoryProvider).rememberPlanUnit(unit.name);
    } catch (_) {
      // Simple confort : le choix sera redemandé la prochaine fois.
    }
  }

  /// true : la session est finie, l'écran se ferme.
  Future<bool> _loggedOut(Object e) async {
    if (e is! ApiException || !e.isUnauthorized) return false;
    await ref.read(supervisorAuthProvider.notifier).logout();
    if (mounted) Navigator.of(context).popUntil((r) => r.isFirst);
    return true;
  }

  Future<void> _load() async {
    final shown = _span;
    final days = plannableSpan(shown, DateTime.now());
    if (days == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    final repo = ref.read(supervisorRepositoryProvider);
    try {
      final results = await Future.wait<Object>([
        repo.fetchPosts(),
        repo.fetchRotations(),
        repo.fetchPeriods(),
        repo.fetchDirectory(),
        repo.fetchShiftsBetween(days.from, days.last),
      ]);
      final posts = results[0] as List<SupPost>;
      final rotations = results[1] as List<SupRotation>;
      final periods = results[2] as List<SupPeriod>;
      final directory = results[3] as AgentDirectory;
      final shifts = results[4] as List<SupShift>;
      if (!mounted || shown != _span) return;
      setState(() {
        _data = _PlanData(
          posts: posts,
          rotations: {for (final r in rotations) r.postId: r},
          shifts: shifts,
          sites: directory.sites,
          agents:
              directory.agents.where((a) => a.active && a.isField).toList(),
          periods: periods,
          openSpans: uncovered(days, [
            for (final p in periods)
              if (p.published) _spanOfPeriod(p),
          ]),
        );
        _loading = false;
      });
    } catch (e) {
      if (await _loggedOut(e)) return;
      if (!mounted || shown != _span) return;
      setState(() {
        _loading = false;
        _error = _message(e);
      });
    }
  }

  /// Exécute un travail long, puis relit la période. [work] rend le résultat
  /// à afficher.
  Future<void> _run(String label, Future<String> Function() work) async {
    if (_busy != null) return;
    setState(() {
      _busy = label;
      _notice = null;
    });
    String result;
    try {
      result = await work();
    } catch (e) {
      if (await _loggedOut(e)) return;
      result = _message(e);
    }
    if (!mounted) return;
    setState(() {
      _busy = null;
      _notice = result;
    });
    await _load();
  }

  /// Crée les vacations de la période, puis place les équipes déjà réglées.
  Future<void> _prepare() async {
    final data = _data;
    final days = plannableSpan(_span, DateTime.now());
    if (data == null || days == null) return;
    final repo = ref.read(supervisorRepositoryProvider);
    await _run('Préparation…', () async {
      final created = await repo.generateShifts(ymd(days.from), ymd(days.last));
      final intro = created == 0
          ? 'Les vacations existaient déjà.'
          : '${_plural(created, 'vacation créée', 'vacations créées')}.';
      if (data.openSpans.isEmpty) {
        return '$intro Cette période est publiée : les équipes n\'y sont plus '
            'placées automatiquement.';
      }
      final teams = [
        for (final p in data.plannable)
          if (data.rotations[p.id] != null) data.rotations[p.id]!,
      ];
      if (teams.isEmpty) {
        return '$intro Touchez un poste pour choisir son équipe.';
      }
      var total = const RotationOutcome();
      for (var i = 0; i < teams.length; i++) {
        if (mounted) {
          setState(() => _busy = 'Équipe ${i + 1} sur ${teams.length}…');
        }
        for (final open in data.openSpans) {
          total += await repo.applyRotation(
              teams[i].id, ymd(open.from), ymd(open.last));
        }
      }
      return '$intro ${_outcomeText(total)}';
    });
  }

  Future<void> _publish() async {
    final data = _data;
    if (data == null) return;
    final label = _spanLabel(_unit, _span);

    // Brouillons déjà enregistrés sur ces jours (période rouverte).
    final drafts = <SupPeriod>[];
    for (final p in data.periods) {
      final s = _spanOfPeriod(p);
      if (s.last.isBefore(_span.from) || s.from.isAfter(_span.last)) continue;
      if (p.published) continue;
      if (s.from.isBefore(_span.from) || s.last.isAfter(_span.last)) {
        setState(() => _notice = 'Du ${_dayMonth(s.from)} au '
            '${_dayMonth(s.last)}, le planning a été rouvert d\'un bloc. '
            'Publiez-le avec le même découpage, semaine ou mois.');
        return;
      }
      drafts.add(p);
    }

    final open = data.shifts.where((s) => _missing(s) > 0).length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Publier ? $label'),
        content: Text([
          if (open > 0)
            'Il reste ${_plural(open, 'vacation', 'vacations')} à couvrir.',
          'Après la publication, toute affectation ajoutée sera marquée '
              '« hors planning ».',
        ].join('\n\n')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Publier'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    // Une semaine du mois peut être déjà publiée : on publie le reste.
    final rest = uncovered(_span, [
      for (final p in data.periods) _spanOfPeriod(p),
    ]);
    await _run('Publication…', () async {
      final repo = ref.read(supervisorRepositoryProvider);
      for (final p in drafts) {
        await repo.publishPeriod(periodId: p.id, from: p.start, to: p.end);
      }
      for (final s in rest) {
        await repo.publishPeriod(from: ymd(s.from), to: ymd(s.last));
      }
      return '$label : planning publié.';
    });
  }

  Future<void> _openPost(SupPost post) async {
    final data = _data;
    if (data == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => _PostPlanScreen(
          post: post,
          span: _span,
          label: _spanLabel(_unit, _span),
          agents: data.agents,
          rotation: data.rotations[post.id],
          shifts: data.shiftsOf(post.id),
          openSpans: data.openSpans,
        ),
      ),
    );
    if (!mounted) return;
    setState(() => _notice = null);
    await _load();
  }

  /// Un site sans horaires : on décrit ce qu'il faut y couvrir.
  Future<void> _addHours(SupSite site) async {
    final data = _data;
    if (data == null) return;
    final need = await showModalBottomSheet<_Need>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _HoursSheet(siteName: site.name),
    );
    final days = plannableSpan(_span, DateTime.now());
    if (need == null || days == null || !mounted) return;
    // Poste créé lors d'un essai interrompu : on le complète.
    String? postId;
    for (final p in data.posts) {
      if (p.siteId == site.id) postId = p.id;
    }
    await _run('Enregistrement des horaires…', () async {
      final repo = ref.read(supervisorRepositoryProvider);
      final id = postId ?? await repo.createPost(site.id, 'Poste');
      for (final slot in need.slots) {
        await repo.addCoverage(
          id,
          label: slot.label,
          startTime: slot.start,
          endTime: slot.end,
          agentsRequired: need.agents,
          validFrom: ymd(DateTime.now()),
        );
      }
      await repo.generateShifts(ymd(days.from), ymd(days.last));
      return 'Horaires de ${site.name} enregistrés. '
          'Touchez le poste pour choisir son équipe.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    final isAdmin =
        ref.watch(supervisorAuthProvider).value?.isAdmin ?? false;
    final idle = _busy == null;

    return Scaffold(
      appBar: AppBar(title: const Text('Planifier')),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: SegmentedButton<PlanUnit>(
              segments: const [
                ButtonSegment(value: PlanUnit.week, label: Text('Semaine')),
                ButtonSegment(value: PlanUnit.month, label: Text('Mois')),
              ],
              selected: {_unit},
              onSelectionChanged: idle ? (s) => _changeUnit(s.first) : null,
            ),
          ),
          Row(
            children: [
              IconButton(
                tooltip: 'Période précédente',
                onPressed: idle && _hasPrevious
                    ? () => _show(_unit, moveSpan(_unit, _span, -1))
                    : null,
                icon: const Icon(Icons.chevron_left),
              ),
              Expanded(
                child: Text(
                  _spanLabel(_unit, _span),
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              IconButton(
                tooltip: 'Période suivante',
                onPressed: idle
                    ? () => _show(_unit, moveSpan(_unit, _span, 1))
                    : null,
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
          if (_loading || !idle) const LinearProgressIndicator(),
          Expanded(
            child: data == null
                ? Center(
                    child: _error == null
                        ? const CircularProgressIndicator()
                        : Padding(
                            padding: const EdgeInsets.all(32),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(_error!, textAlign: TextAlign.center),
                                const SizedBox(height: 16),
                                FilledButton(
                                  onPressed: _load,
                                  child: const Text('Réessayer'),
                                ),
                              ],
                            ),
                          ),
                  )
                : RefreshIndicator(
                    onRefresh: _load,
                    child: _content(data, isAdmin),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _content(_PlanData data, bool isAdmin) {
    final ready = _busy == null && !_loading;
    final plannable = data.plannable;
    final open = data.shifts.where((s) => _missing(s) > 0).length;
    final notice = _busy ?? _notice ?? _error;
    final days = plannableSpan(_span, DateTime.now());
    final started = days != null && days.from != _span.from;
    final published = data.openSpans.isEmpty;
    final partly = !published &&
        days != null &&
        (data.openSpans.length > 1 || data.openSpans.first != days);
    final unitName = _unit == PlanUnit.week ? 'la semaine' : 'le mois';
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        if (notice != null) _InfoBox(text: notice, color: Brand.limeSoft),
        if (published || partly)
          _InfoBox(
            text: published
                ? 'Planning publié. Une affectation ajoutée maintenant est '
                    'marquée « hors planning ».'
                : 'Une partie est déjà publiée. Reste à publier : '
                    '${data.openSpans.map((s) => 'du ${_dayMonth(s.from)} au ${_dayMonth(s.last)}').join(', ')}.',
            color: Colors.white,
          ),
        if (data.shifts.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              open == 0
                  ? 'Toutes les vacations sont couvertes.'
                  : '$open à couvrir sur ${data.shifts.length}'
                      '${started ? ', à partir d\'aujourd\'hui' : ''}.',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: open == 0 ? Brand.slate : Colors.red.shade700,
              ),
            ),
          ),
        if (plannable.isNotEmpty) ...[
          FilledButton.icon(
            onPressed: ready ? _prepare : null,
            icon: const Icon(Icons.auto_fix_high),
            label: Text('Préparer $unitName'),
          ),
          if (isAdmin && !published && data.shifts.isNotEmpty)
            OutlinedButton.icon(
              onPressed: ready ? _publish : null,
              icon: const Icon(Icons.publish),
              label: Text('Publier $unitName'),
            ),
          const SizedBox(height: 12),
        ],
        for (final post in plannable) _postCard(data, post),
        if (data.sitesWithoutHours.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(
            'Sites sans horaires',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const Text(
            'Dites ce qu\'il faut y couvrir pour pouvoir les planifier.',
            style: TextStyle(color: Brand.slate, fontSize: 13),
          ),
          for (final site in data.sitesWithoutHours)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(site.name),
              trailing: TextButton(
                onPressed: ready ? () => _addHours(site) : null,
                child: const Text('Ajouter'),
              ),
            ),
        ],
      ],
    );
  }

  Widget _postCard(_PlanData data, SupPost post) {
    final shifts = data.shiftsOf(post.id);
    final open = shifts.where((s) => _missing(s) > 0).length;
    final rotation = data.rotations[post.id];
    final team = rotation == null ? 0 : patternAgents(rotation.pattern).length;
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 5),
      child: ListTile(
        enabled: _busy == null,
        onTap: () => _openPost(post),
        title: Text(
          post.siteName,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Text([
          '${post.name} · ${post.coverage.map((c) => c.name).join(', ')}',
          team == 0
              ? 'Équipe à choisir'
              : 'Équipe : ${_plural(team, 'agent', 'agents')}',
        ].join('\n')),
        isThreeLine: true,
        trailing: shifts.isEmpty
            ? const Icon(Icons.chevron_right)
            : open == 0
                ? const Icon(Icons.check_circle, color: Colors.green)
                : Text(
                    '$open à couvrir',
                    style: TextStyle(
                      color: Colors.red.shade700,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
      ),
    );
  }
}

class _InfoBox extends StatelessWidget {
  const _InfoBox({required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(text),
    );
  }
}

// -----------------------------------------------------------------------
// Horaires d'un site
// -----------------------------------------------------------------------

typedef _Slot = ({String label, String start, String end});

class _Need {
  const _Need({required this.slots, required this.agents});

  final List<_Slot> slots;

  /// Agents attendus en même temps sur chaque créneau.
  final int agents;
}

enum _Cover { night, day, both }

class _HoursSheet extends StatefulWidget {
  const _HoursSheet({required this.siteName});

  final String siteName;

  @override
  State<_HoursSheet> createState() => _HoursSheetState();
}

class _HoursSheetState extends State<_HoursSheet> {
  _Cover _cover = _Cover.night;
  TimeOfDay _dayStart = const TimeOfDay(hour: 6, minute: 0);
  TimeOfDay _nightStart = const TimeOfDay(hour: 18, minute: 0);
  int _agents = 1;

  static String _t(TimeOfDay t) => '${_two(t.hour)}:${_two(t.minute)}';

  Future<void> _pick({required bool day}) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: day ? _dayStart : _nightStart,
    );
    if (picked == null || !mounted) return;
    setState(() {
      if (day) {
        _dayStart = picked;
      } else {
        _nightStart = picked;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final a = _t(_dayStart);
    final b = _t(_nightStart);
    final _Slot day = (label: 'Jour', start: a, end: b);
    final _Slot night = (label: 'Nuit', start: b, end: a);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.siteName,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 4),
            const Text(
              'Quand faut-il un agent, tous les jours ?',
              style: TextStyle(color: Brand.slate),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              children: [
                for (final (value, label) in const [
                  (_Cover.night, 'La nuit'),
                  (_Cover.day, 'Le jour'),
                  (_Cover.both, 'Jour et nuit'),
                ])
                  ChoiceChip(
                    label: Text(label),
                    selected: _cover == value,
                    onSelected: (_) => setState(() => _cover = value),
                  ),
              ],
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Le jour commence à'),
              trailing: TextButton(
                onPressed: () => _pick(day: true),
                child: Text(a),
              ),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('La nuit commence à'),
              trailing: TextButton(
                onPressed: () => _pick(day: false),
                child: Text(b),
              ),
            ),
            _Stepper(
              label: 'Agents en même temps',
              value: _agents,
              min: 1,
              max: 20,
              onChanged: (v) => setState(() => _agents = v),
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: a == b
                  ? null
                  : () => Navigator.of(context).pop(
                        _Need(
                          agents: _agents,
                          slots: switch (_cover) {
                            _Cover.night => [night],
                            _Cover.day => [day],
                            _Cover.both => [day, night],
                          },
                        ),
                      ),
              child: const Text('Enregistrer'),
            ),
          ],
        ),
      ),
    );
  }
}

class _Stepper extends StatelessWidget {
  const _Stepper({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  final String label;
  final int value;
  final int min;
  final int max;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(child: Text(label)),
        IconButton(
          tooltip: 'Moins',
          onPressed: value > min ? () => onChanged(value - 1) : null,
          icon: const Icon(Icons.remove_circle_outline),
        ),
        SizedBox(
          width: 28,
          child: Text(
            '$value',
            textAlign: TextAlign.center,
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
          ),
        ),
        IconButton(
          tooltip: 'Plus',
          onPressed: value < max ? () => onChanged(value + 1) : null,
          icon: const Icon(Icons.add_circle_outline),
        ),
      ],
    );
  }
}

// -----------------------------------------------------------------------
// Un poste sur la période
// -----------------------------------------------------------------------

class _PostPlanScreen extends ConsumerStatefulWidget {
  const _PostPlanScreen({
    required this.post,
    required this.span,
    required this.label,
    required this.agents,
    required this.rotation,
    required this.shifts,
    required this.openSpans,
  });

  final SupPost post;
  final PlanSpan span;
  final String label;
  final List<SupEmployee> agents;
  final SupRotation? rotation;
  final List<SupShift> shifts;

  /// Jours non publiés : les seuls où l'équipe est placée.
  final List<PlanSpan> openSpans;

  @override
  ConsumerState<_PostPlanScreen> createState() => _PostPlanScreenState();
}

class _PostPlanScreenState extends ConsumerState<_PostPlanScreen> {
  late List<SupShift> _shifts;
  List<String> _team = const [];
  String? _busy;
  String? _notice;

  @override
  void initState() {
    super.initState();
    _shifts = widget.shifts;
    final rotation = widget.rotation;
    if (rotation != null) _team = patternAgents(rotation.pattern);
  }

  Future<void> _reload() async {
    final days = plannableSpan(widget.span, DateTime.now());
    if (days == null) return;
    try {
      final all = await ref
          .read(supervisorRepositoryProvider)
          .fetchShiftsBetween(days.from, days.last,
              siteId: widget.post.siteId);
      if (!mounted) return;
      setState(() =>
          _shifts = all.where((s) => s.postId == widget.post.id).toList());
    } catch (e) {
      if (mounted) setState(() => _notice = _message(e));
    }
  }

  Future<void> _openShift(SupShift shift) async {
    final start = shift.startsAt.toLocal();
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ShiftDetailScreen(
          shift: shift,
          day: DateTime(start.year, start.month, start.day),
          siteName: widget.post.siteName,
          agents: widget.agents,
        ),
      ),
    );
    if (mounted) await _reload();
  }

  /// La vacation tombe un jour non publié.
  bool _isOpen(SupShift s) {
    final d = s.startsAt.toLocal();
    final day = DateTime(d.year, d.month, d.day);
    return widget.openSpans
        .any((o) => !day.isBefore(o.from) && !day.isAfter(o.last));
  }

  Future<void> _chooseTeam() async {
    final plan = await Navigator.of(context).push<_TeamPlan>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => _TeamScreen(
          post: widget.post,
          agents: widget.agents,
          initial: _team,
        ),
      ),
    );
    final days = plannableSpan(widget.span, DateTime.now());
    if (plan == null || days == null || !mounted) return;

    // Des agents sont déjà placés : les garder ou repartir de zéro. On ne
    // touche ni aux jours publiés, ni aux vacations déjà commencées.
    final now = DateTime.now();
    final placed = [
      for (final s in _shifts)
        if (s.startsAt.isAfter(now) && _isOpen(s))
          for (final a in s.assignments)
            if (a.expected && a.id != null) a.id!,
    ];
    var replace = false;
    if (placed.isNotEmpty) {
      final answer = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Des agents sont déjà placés'),
          content: Text(
            '${_plural(placed.length, 'affectation existe', 'affectations existent')} '
            'déjà sur ce poste, sur cette période. Remplacer les retire et '
            'place la nouvelle équipe. Compléter ne remplit que les places '
            'libres.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Annuler'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Compléter'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Remplacer'),
            ),
          ],
        ),
      );
      if (answer == null || !mounted) return;
      replace = answer;
    }

    setState(() {
      _busy = 'Placement de l\'équipe…';
      _notice = null;
    });
    final repo = ref.read(supervisorRepositoryProvider);
    String result;
    try {
      final id = await repo.saveRotation(
        postId: widget.post.id,
        name: 'Équipe ${widget.post.siteName}',
        anchorDate: ymd(days.from),
        pattern: plan.pattern,
      );
      _team = plan.agentIds;
      if (widget.openSpans.isEmpty) {
        result = 'Équipe enregistrée pour la suite. Cette période est '
            'publiée : elle n\'a pas été modifiée.';
      } else {
        await repo.generateShifts(ymd(days.from), ymd(days.last));
        if (replace) await repo.cancelAssignments(placed);
        var total = const RotationOutcome();
        for (final open in widget.openSpans) {
          total +=
              await repo.applyRotation(id, ymd(open.from), ymd(open.last));
        }
        result = _outcomeText(total);
      }
    } catch (e) {
      result = _message(e);
    }
    if (!mounted) return;
    setState(() {
      _busy = null;
      _notice = result;
    });
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final names = {for (final a in widget.agents) a.id: a.fullName};
    final notice = _busy ?? _notice;
    return Scaffold(
      appBar: AppBar(title: Text(widget.post.siteName)),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_busy != null) const LinearProgressIndicator(),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
              children: [
                Text(
                  widget.label,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    for (final c in widget.post.coverage)
                      '${c.name} ${c.startTime}–${c.endTime} · '
                          '${_plural(c.agentsRequired, 'agent', 'agents')}',
                  ].join('\n'),
                  style: const TextStyle(color: Brand.slate),
                ),
                const SizedBox(height: 12),
                if (notice != null)
                  _InfoBox(text: notice, color: Brand.limeSoft),
                if (_team.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      'Équipe : '
                      '${_team.map((id) => names[id] ?? 'agent inactif').join(', ')}',
                    ),
                  ),
                FilledButton.icon(
                  onPressed: _busy == null ? _chooseTeam : null,
                  icon: const Icon(Icons.groups),
                  label: Text(
                    _team.isEmpty ? 'Choisir l\'équipe' : 'Changer l\'équipe',
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  _shifts.isEmpty
                      ? 'Aucune vacation sur cette période. Choisissez '
                          'l\'équipe : elles seront créées en même temps.'
                      : 'Touchez un jour pour changer un agent.',
                  style: const TextStyle(color: Brand.slate, fontSize: 13),
                ),
                for (final s in _shifts) _shiftRow(s),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _shiftRow(SupShift s) {
    final missing = _missing(s);
    final names =
        s.assignments.where((a) => a.expected).map((a) => a.fullName);
    return ListTile(
      dense: true,
      enabled: _busy == null,
      contentPadding: EdgeInsets.zero,
      onTap: () => _openShift(s),
      leading: SizedBox(
        width: 76,
        child: Text(
          _dayLabel(s.startsAt.toLocal()),
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
      ),
      title: Text(names.isEmpty ? 'Personne' : names.join(', ')),
      subtitle: Text(
        '${s.slotLabel ?? s.postName} · ${_hm(s.startsAt)}–${_hm(s.endsAt)}',
      ),
      trailing: missing == 0
          ? const Icon(Icons.check_circle, color: Colors.green, size: 20)
          : Text(
              'Manque $missing',
              style: TextStyle(
                color: Colors.red.shade700,
                fontWeight: FontWeight.w700,
              ),
            ),
    );
  }
}

// -----------------------------------------------------------------------
// Équipe et rythme
// -----------------------------------------------------------------------

class _TeamPlan {
  const _TeamPlan({required this.agentIds, required this.pattern});

  final List<String> agentIds;
  final List<Map<String, List<String>>> pattern;
}

class _TeamScreen extends StatefulWidget {
  const _TeamScreen({
    required this.post,
    required this.agents,
    required this.initial,
  });

  final SupPost post;
  final List<SupEmployee> agents;
  final List<String> initial;

  @override
  State<_TeamScreen> createState() => _TeamScreenState();
}

class _TeamScreenState extends State<_TeamScreen> {
  static const _maxTeam = 20;
  static const _maxRest = 14;

  late final List<SupEmployee> _pool;

  /// Dans l'ordre choisi : c'est l'ordre dans lequel ils se relaient.
  late final List<String> _chosen;
  late int _run;
  late int _rest;
  String _query = '';

  List<SupCoverage> get _slots => widget.post.coverage;

  @override
  void initState() {
    super.initState();
    final known = {for (final a in widget.agents) a.id};
    _chosen = widget.initial.where(known.contains).toList();
    // Les agents du site d'abord : ce sont presque toujours eux.
    _pool = [
      ...widget.agents.where((a) => a.siteId == widget.post.siteId),
      ...widget.agents.where((a) => a.siteId != widget.post.siteId),
    ];
    _run = _slots.length > 1 ? 1 : 2;
    _rest = _suggested();
  }

  int _suggested() {
    var perSlot = 1;
    for (final s in _slots) {
      if (s.agentsRequired > perSlot) perSlot = s.agentsRequired;
    }
    final rest = suggestedRest(
      agents: _chosen.length,
      slots: _slots.length,
      agentsPerSlot: perSlot,
      run: _run,
    );
    return rest > _maxRest ? _maxRest : rest;
  }

  void _toggle(String id) {
    setState(() {
      if (!_chosen.remove(id) && _chosen.length < _maxTeam) _chosen.add(id);
      _rest = _suggested();
    });
  }

  @override
  Widget build(BuildContext context) {
    final q = _query.trim().toLowerCase();
    final shown = q.isEmpty
        ? _pool
        : _pool
            .where((a) =>
                '${a.fullName} ${a.matricule}'.toLowerCase().contains(q))
            .toList();
    final grid = rollingGrid(
      agents: _chosen.length,
      slots: [for (final s in _slots) s.id],
      run: _run,
      rest: _rest,
    );
    final gaps = daysWithGap(
      grid,
      {for (final s in _slots) s.id: s.agentsRequired},
    );
    final cycle = grid.isEmpty ? 0 : grid.first.length;

    return Scaffold(
      appBar: AppBar(title: const Text('Équipe et rythme')),
      body: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              children: [
                Text(
                  'Qui tient ${widget.post.siteName} ?',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                TextField(
                  decoration: const InputDecoration(
                    hintText: 'Nom ou matricule',
                    prefixIcon: Icon(Icons.search),
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (v) => setState(() => _query = v),
                ),
                for (final a in shown)
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: _chosen.contains(a.id),
                    onChanged: (_) => _toggle(a.id),
                    title: Text(a.fullName),
                    subtitle: Text([
                      a.matricule,
                      if (a.siteId == widget.post.siteId) 'son site',
                    ].join(' · ')),
                  ),
              ],
            ),
          ),
          Material(
            elevation: 8,
            color: Colors.white,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _Stepper(
                      label: _slots.length > 1
                          ? 'Jours de suite sur chaque horaire'
                          : 'Jours de travail de suite',
                      value: _run,
                      min: 1,
                      max: 7,
                      onChanged: (v) => setState(() {
                        _run = v;
                        _rest = _suggested();
                      }),
                    ),
                    _Stepper(
                      label: 'Puis jours de repos',
                      value: _rest,
                      min: 0,
                      max: _maxRest,
                      onChanged: (v) => setState(() => _rest = v),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Text(
                        _chosen.isEmpty
                            ? 'Choisissez au moins un agent.'
                            : gaps == 0
                                ? 'Avec ${_plural(_chosen.length, 'agent', 'agents')}, '
                                    'tous les jours sont couverts.'
                                : 'Il manquera quelqu\'un '
                                    '${_plural(gaps, 'jour', 'jours')} sur $cycle. '
                                    'Ajoutez un agent ou réduisez le repos.',
                        style: TextStyle(
                          color: _chosen.isNotEmpty && gaps > 0
                              ? Colors.red.shade700
                              : Brand.slate,
                        ),
                      ),
                    ),
                    FilledButton(
                      onPressed: _chosen.isEmpty
                          ? null
                          : () => Navigator.of(context).pop(
                                _TeamPlan(
                                  agentIds: List.of(_chosen),
                                  pattern: toPattern(grid, _chosen),
                                ),
                              ),
                      child: const Text('Placer cette équipe'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

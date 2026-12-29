import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import '../../core/brand.dart';
import 'month_screen.dart';
import 'supervisor_controller.dart';
import 'supervisor_models.dart';

/// Vacations depuis le téléphone, pour le superviseur d'astreinte : voir ce
/// qui n'est pas couvert aujourd'hui et les jours suivants, déclarer un agent
/// absent, lui trouver un remplaçant et l'affecter. Les règles du planning
/// (repos, chevauchement, qualification) sont vérifiées par le serveur, comme
/// sur le tableau de bord.

String _two(int n) => n.toString().padLeft(2, '0');

/// Heure locale du téléphone, HH:mm.
String _hm(DateTime d) {
  final l = d.toLocal();
  return '${_two(l.hour)}:${_two(l.minute)}';
}

const _weekdays = ['lun.', 'mar.', 'mer.', 'jeu.', 'ven.', 'sam.', 'dim.'];

String _dayLabel(DateTime day, DateTime today) {
  final diff = DateTime(day.year, day.month, day.day)
      .difference(DateTime(today.year, today.month, today.day))
      .inDays;
  if (diff == 0) return 'Aujourd\'hui';
  if (diff == 1) return 'Demain';
  return '${_weekdays[day.weekday - 1]} ${_two(day.day)}/${_two(day.month)}';
}

/// Horaire d'une vacation ; « (+1) » quand elle finit le lendemain.
String _range(SupShift s) {
  final a = s.startsAt.toLocal();
  final b = s.endsAt.toLocal();
  final nextDay = b.day != a.day || b.month != a.month || b.year != a.year;
  return '${_hm(a)} → ${_hm(b)}${nextDay ? ' (+1)' : ''}';
}

/// Agents attendus sur la vacation (affectés et pas absents).
List<SupAssignment> _expected(SupShift s) =>
    s.assignments.where((a) => a.expected).toList();

/// Places encore à pourvoir.
int _missing(SupShift s) {
  final n = s.agentsRequired - _expected(s).length;
  return n < 0 ? 0 : n;
}

String _apiMessage(ApiException e) {
  if (e.isForbidden) {
    return 'Votre compte n\'a pas le droit de modifier le planning.';
  }
  if (e.isNetwork) {
    return 'Pas de réseau : l\'affectation demande une connexion.';
  }
  return e.message;
}

/// Recherche tolérante : minuscules, sans les accents courants.
String _fold(String text) {
  const from = 'àâäéèêëîïôöùûüç';
  const to = 'aaaeeeeiioouuuc';
  final out = StringBuffer();
  for (final rune in text.toLowerCase().runes) {
    final char = String.fromCharCode(rune);
    final i = from.indexOf(char);
    out.write(i >= 0 ? to[i] : char);
  }
  return out.toString();
}

/// Liste des vacations d'une journée, celles à couvrir en premier.
class ShiftsScreen extends ConsumerStatefulWidget {
  const ShiftsScreen({super.key});

  @override
  ConsumerState<ShiftsScreen> createState() => _ShiftsScreenState();
}

class _ShiftsScreenState extends ConsumerState<ShiftsScreen> {
  static const _daysShown = 4;

  late DateTime _day;
  List<SupShift> _shifts = const [];
  Map<String, SupSite> _sites = const {};
  List<SupEmployee> _agents = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _day = DateTime(now.year, now.month, now.day);
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final repo = ref.read(supervisorRepositoryProvider);
    final day = _day;
    try {
      // Agents et sites ne changent pas d'un jour à l'autre : lus une fois.
      if (_sites.isEmpty) {
        final directory = await repo.fetchDirectory();
        _sites = {for (final s in directory.sites) s.id: s};
        _agents = directory.agents;
      }
      final shifts = await repo.fetchShiftsOn(day);
      if (!mounted || day != _day) return;
      // À couvrir d'abord, puis dans l'ordre des heures.
      shifts.sort((a, b) {
        final ma = _missing(a) > 0 ? 0 : 1;
        final mb = _missing(b) > 0 ? 0 : 1;
        if (ma != mb) return ma - mb;
        return a.startsAt.compareTo(b.startsAt);
      });
      setState(() {
        _shifts = shifts;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await ref.read(supervisorAuthProvider.notifier).logout();
        if (mounted) Navigator.of(context).popUntil((r) => r.isFirst);
        return;
      }
      setState(() {
        _loading = false;
        _error = _apiMessage(e);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Erreur inattendue : $e';
      });
    }
  }

  void _selectDay(DateTime day) {
    if (day == _day) return;
    setState(() {
      _day = day;
      _shifts = const [];
    });
    _load();
  }

  Future<void> _open(SupShift shift) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ShiftDetailScreen(
          shift: shift,
          day: _day,
          siteName: _sites[shift.siteId]?.name ?? 'Site',
          agents: _agents,
        ),
      ),
    );
    if (!mounted) return;
    // Au retour, la liste et la carte en direct reflètent ce qui a changé.
    unawaited(ref.read(liveControllerProvider.notifier).refresh());
    await _load();
  }

  Future<void> _openPlan() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => const PlanScreen()),
    );
    if (!mounted) return;
    // Des sites ou des agents ont pu changer : tout est relu.
    _sites = const {};
    unawaited(ref.read(liveControllerProvider.notifier).refresh());
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final toCover = _shifts.where((s) => _missing(s) > 0).length;

    Widget body;
    if (_loading && _shifts.isEmpty) {
      body = const Center(child: CircularProgressIndicator());
    } else if (_error != null && _shifts.isEmpty) {
      body = _Message(
        icon: Icons.cloud_off,
        title: 'Vacations indisponibles',
        text: _error!,
        action: FilledButton(onPressed: _load, child: const Text('Réessayer')),
      );
    } else if (_shifts.isEmpty) {
      body = const _Message(
        icon: Icons.event_busy,
        title: 'Aucune vacation ce jour-là',
        text: 'Touchez « Planifier » pour préparer la semaine ou le mois.',
      );
    } else {
      body = RefreshIndicator(
        onRefresh: _load,
        child: ListView.builder(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 96),
          itemCount: _shifts.length,
          itemBuilder: (context, i) {
            final s = _shifts[i];
            return _ShiftCard(
              shift: s,
              siteName: _sites[s.siteId]?.name ?? 'Site',
              onTap: () => _open(s),
            );
          },
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Vacations'),
        actions: [
          IconButton(
            tooltip: 'Actualiser',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'plan',
        onPressed: _openPlan,
        icon: const Icon(Icons.calendar_month),
        label: const Text('Planifier'),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Row(
              children: [
                for (var i = 0; i < _daysShown; i++)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(
                        _dayLabel(today.add(Duration(days: i)), today),
                      ),
                      selected: _day == today.add(Duration(days: i)),
                      onSelected: (_) =>
                          _selectDay(today.add(Duration(days: i))),
                    ),
                  ),
              ],
            ),
          ),
          if (_shifts.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Text(
                toCover == 0
                    ? 'Toutes les vacations sont couvertes.'
                    : toCover == 1
                        ? '1 vacation à couvrir sur ${_shifts.length}.'
                        : '$toCover vacations à couvrir sur ${_shifts.length}.',
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: toCover == 0 ? Brand.slate : Colors.red.shade700,
                ),
              ),
            ),
          Expanded(child: body),
        ],
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({
    required this.icon,
    required this.title,
    required this.text,
    this.action,
  });

  final IconData icon;
  final String title;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 40, color: Brand.slate),
            const SizedBox(height: 12),
            Text(
              title,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(
              text,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Brand.slate),
            ),
            if (action != null) ...[
              const SizedBox(height: 16),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}

class _ShiftCard extends StatelessWidget {
  const _ShiftCard({
    required this.shift,
    required this.siteName,
    required this.onTap,
  });

  final SupShift shift;
  final String siteName;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final missing = _missing(shift);
    final names = _expected(shift).map((a) => a.fullName).join(', ');
    final absent = shift.assignments.where((a) => a.status == 'absent').length;
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 5),
      child: ListTile(
        onTap: onTap,
        contentPadding: const EdgeInsets.fromLTRB(16, 6, 12, 6),
        title: Text(
          siteName,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Text(
          [
            '${shift.postName} · ${_range(shift)}',
            names.isEmpty ? 'Personne d\'affecté' : names,
            if (absent > 0) absent == 1 ? '1 absent' : '$absent absents',
          ].join('\n'),
        ),
        isThreeLine: true,
        trailing: missing > 0
            ? Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.red.shade700,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  'Manque $missing',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                  ),
                ),
              )
            : const Icon(Icons.check_circle, color: Colors.green),
      ),
    );
  }
}

/// Une vacation : qui est affecté, qui manque, et les gestes du superviseur.
class ShiftDetailScreen extends ConsumerStatefulWidget {
  const ShiftDetailScreen({
    super.key,
    required this.shift,
    required this.day,
    required this.siteName,
    required this.agents,
  });

  final SupShift shift;

  /// Journée d'où l'on vient : sert à relire la vacation après un changement.
  final DateTime day;
  final String siteName;
  final List<SupEmployee> agents;

  @override
  ConsumerState<ShiftDetailScreen> createState() => _ShiftDetailScreenState();
}

class _ShiftDetailScreenState extends ConsumerState<ShiftDetailScreen> {
  late SupShift _shift;
  List<ReplacementCandidate>? _candidates;
  String? _candidatesError;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _shift = widget.shift;
    if (_missing(_shift) > 0) _loadCandidates();
  }

  Future<void> _loadCandidates() async {
    setState(() {
      _candidates = null;
      _candidatesError = null;
    });
    try {
      final list = await ref
          .read(supervisorRepositoryProvider)
          .fetchReplacements(_shift.id);
      if (!mounted) return;
      setState(() => _candidates = list);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _candidatesError = _apiMessage(e));
    } catch (e) {
      if (!mounted) return;
      setState(() => _candidatesError = 'Erreur inattendue : $e');
    }
  }

  /// Relit la vacation sur le serveur après un changement.
  Future<void> _reload() async {
    try {
      final shifts = await ref
          .read(supervisorRepositoryProvider)
          .fetchShiftsOn(widget.day);
      if (!mounted) return;
      for (final s in shifts) {
        if (s.id == _shift.id) {
          setState(() => _shift = s);
          break;
        }
      }
    } catch (_) {
      // Le changement est enregistré : la liste se remettra à jour au retour.
    }
    if (!mounted) return;
    if (_missing(_shift) > 0) {
      await _loadCandidates();
    } else {
      setState(() => _candidates = const []);
    }
  }

  void _toast(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<bool> _confirm({
    required String title,
    required List<String> lines,
    required String action,
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final line in lines)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(line),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(action),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  Future<void> _markAbsent(SupAssignment a) async {
    final id = a.id;
    if (id == null || _busy) return;
    final ok = await _confirm(
      title: 'Déclarer ${a.fullName} absent ?',
      lines: const [
        'Sa place sur cette vacation se libère : vous pourrez affecter un remplaçant.',
      ],
      action: 'Déclarer absent',
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    try {
      await ref.read(supervisorRepositoryProvider).markAbsent(id);
      if (!mounted) return;
      _toast('${a.fullName} déclaré absent.');
      await _reload();
    } on ApiException catch (e) {
      if (mounted) _toast(_apiMessage(e));
    } catch (e) {
      if (mounted) _toast('Erreur inattendue : $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Affecte [employeeId]. Les alertes déjà connues sont dans [warnings] ;
  /// sinon le serveur est interrogé avant d'enregistrer quoi que ce soit.
  Future<void> _assign({
    required String employeeId,
    required String name,
    List<RuleViolation>? warnings,
  }) async {
    if (_busy) return;
    final repo = ref.read(supervisorRepositoryProvider);
    final missing = _missing(_shift);

    // Un absent pas encore remplacé : le nouvel agent prend sa place.
    SupAssignment? absent;
    for (final a in _shift.assignments) {
      if (a.status == 'absent' && a.id != null) {
        absent = a;
        break;
      }
    }
    final role = missing == 0
        ? 'renfort'
        : absent != null
            ? 'remplacant'
            : 'titulaire';
    final replacesId = role == 'remplacant' ? absent?.id : null;

    setState(() => _busy = true);
    try {
      final List<RuleViolation> alerts;
      if (warnings != null) {
        alerts = warnings;
      } else {
        final check = await repo.checkAssignment(
          shiftId: _shift.id,
          employeeId: employeeId,
          role: role,
          replacesId: replacesId,
        );
        if (!mounted) return;
        if (!check.ok) {
          await showDialog<void>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: Text('$name ne peut pas prendre cette vacation'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final v in check.blocking)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Text(v.message),
                    ),
                  if (check.blocking.isEmpty)
                    const Text('Les règles du planning refusent cette affectation.'),
                ],
              ),
              actions: [
                FilledButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('Compris'),
                ),
              ],
            ),
          );
          return;
        }
        alerts = check.warnings;
      }

      final what = role == 'renfort'
          ? 'en renfort'
          : role == 'remplacant'
              ? 'en remplacement de ${absent!.fullName}'
              : 'sur cette vacation';
      final ok = await _confirm(
        title: 'Affecter $name ?',
        lines: [
          '${widget.siteName} · ${_shift.postName}',
          '${_range(_shift)}, $what.',
          for (final v in alerts) 'À savoir : ${v.message}',
        ],
        action: 'Affecter',
      );
      if (!ok || !mounted) return;

      await repo.assignToShift(
        shiftId: _shift.id,
        employeeId: employeeId,
        role: role,
        replacesId: replacesId,
      );
      if (!mounted) return;
      _toast('$name affecté ✓ — pensez à le prévenir.');
      await _reload();
    } on ApiException catch (e) {
      if (!mounted) return;
      _toast(e.isConflict
          ? 'Affectation refusée par les règles du planning.'
          : _apiMessage(e));
    } catch (e) {
      if (mounted) _toast('Erreur inattendue : $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Tous les agents de terrain actifs qui ne sont pas déjà sur la vacation.
  Future<void> _pickOther() async {
    final taken = {for (final a in _expected(_shift)) a.employeeId};
    final pool = widget.agents
        .where((e) => e.active && e.isField && !taken.contains(e.id))
        .toList();
    final chosen = await showModalBottomSheet<SupEmployee>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _AgentPicker(agents: pool),
    );
    if (chosen == null || !mounted) return;
    await _assign(employeeId: chosen.id, name: chosen.fullName);
  }

  @override
  Widget build(BuildContext context) {
    final missing = _missing(_shift);
    final expected = _expected(_shift);
    final absents =
        _shift.assignments.where((a) => a.status == 'absent').toList();
    final candidates = _candidates;

    return Scaffold(
      appBar: AppBar(title: Text(widget.siteName)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          Text(
            _shift.postName,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 4),
          Text(
            '${_range(_shift)} · ${_shift.agentsRequired == 1 ? '1 agent attendu' : '${_shift.agentsRequired} agents attendus'}',
            style: const TextStyle(color: Brand.slate),
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: missing > 0 ? Colors.red.shade50 : Colors.green.shade50,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                Icon(
                  missing > 0 ? Icons.warning_amber : Icons.check_circle,
                  color:
                      missing > 0 ? Colors.red.shade700 : Colors.green.shade700,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    missing == 0
                        ? 'Vacation couverte.'
                        : missing == 1
                            ? 'Il manque 1 agent.'
                            : 'Il manque $missing agents.',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          Text('Affectés', style: Theme.of(context).textTheme.titleMedium),
          if (expected.isEmpty && absents.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'Personne pour le moment.',
                style: TextStyle(color: Brand.slate),
              ),
            ),
          for (final a in expected)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.person),
              title: Text(a.fullName),
              subtitle: Text(switch (a.role) {
                'remplacant' => 'Remplaçant',
                'renfort' => 'Renfort',
                _ => 'Titulaire',
              }),
              trailing: a.id == null
                  ? null
                  : TextButton(
                      onPressed: _busy ? null : () => _markAbsent(a),
                      child: const Text('Absent'),
                    ),
            ),
          for (final a in absents)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.person_off, color: Colors.red.shade700),
              title: Text(a.fullName),
              subtitle: const Text('Déclaré absent'),
            ),
          const SizedBox(height: 20),
          if (missing > 0) ...[
            Text(
              'Remplaçants proposés',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 2),
            const Text(
              'Disponibles et reposés, le mieux placé d\'abord.',
              style: TextStyle(color: Brand.slate, fontSize: 13),
            ),
            const SizedBox(height: 6),
            if (_candidatesError != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  _candidatesError!,
                  style: TextStyle(color: Colors.red.shade700),
                ),
              )
            else if (candidates == null)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (candidates.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  'Aucun agent ne remplit toutes les règles pour ce créneau. '
                  'Choisissez un agent vous-même ci-dessous.',
                  style: TextStyle(color: Brand.slate),
                ),
              )
            else
              for (final c in candidates)
                Card(
                  margin: const EdgeInsets.symmetric(vertical: 4),
                  child: ListTile(
                    enabled: !_busy,
                    onTap: () => _assign(
                      employeeId: c.employeeId,
                      name: c.fullName,
                      warnings: c.warnings,
                    ),
                    title: Text(c.fullName),
                    subtitle: Text(_candidateLine(c)),
                    trailing: const Icon(Icons.chevron_right),
                  ),
                ),
            const SizedBox(height: 12),
          ],
          OutlinedButton.icon(
            onPressed: _busy ? null : _pickOther,
            icon: const Icon(Icons.person_search),
            label: Text(
              missing > 0 ? 'Choisir un autre agent' : 'Ajouter un renfort',
            ),
          ),
        ],
      ),
    );
  }
}

/// Ce qui aide à choisir un remplaçant, en une ligne.
String _candidateLine(ReplacementCandidate c) {
  final hours = c.weekHours.round();
  final parts = <String>[
    if (c.matricule.isNotEmpty) c.matricule,
    if (c.isHome)
      'son site'
    else if (c.knowsSite)
      'connaît le site'
    else if (c.distanceKm != null)
      'à ${c.distanceKm!.toStringAsFixed(1)} km',
    '$hours h cette semaine',
    if (c.warnings.isNotEmpty)
      c.warnings.length == 1 ? '1 alerte' : '${c.warnings.length} alertes',
  ];
  return parts.join(' · ');
}

/// Choix libre d'un agent, avec recherche par nom ou matricule.
class _AgentPicker extends StatefulWidget {
  const _AgentPicker({required this.agents});

  final List<SupEmployee> agents;

  @override
  State<_AgentPicker> createState() => _AgentPickerState();
}

class _AgentPickerState extends State<_AgentPicker> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final q = _fold(_query.trim());
    final shown = q.isEmpty
        ? widget.agents
        : widget.agents
            .where((e) => _fold('${e.fullName} ${e.matricule}').contains(q))
            .toList();
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.75,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: TextField(
                autofocus: false,
                decoration: const InputDecoration(
                  hintText: 'Nom ou matricule',
                  prefixIcon: Icon(Icons.search),
                  border: OutlineInputBorder(),
                ),
                onChanged: (v) => setState(() => _query = v),
              ),
            ),
            Expanded(
              child: shown.isEmpty
                  ? const Center(
                      child: Text(
                        'Aucun agent ne correspond.',
                        style: TextStyle(color: Brand.slate),
                      ),
                    )
                  : ListView.builder(
                      itemCount: shown.length,
                      itemBuilder: (context, i) {
                        final e = shown[i];
                        return ListTile(
                          leading: const Icon(Icons.person_outline),
                          title: Text(e.fullName),
                          subtitle: Text(e.matricule),
                          onTap: () => Navigator.of(context).pop(e),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

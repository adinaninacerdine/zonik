import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:intl/intl.dart';

import '../../core/api_client.dart';
import '../../core/brand.dart';
import '../../providers.dart';
import 'qr_scan_screen.dart';
import 'round_models.dart';
import 'round_providers.dart';

final _hm = DateFormat('HH:mm');
final _dayHm = DateFormat('dd/MM HH:mm');

/// Ronde de l'agent : il scanne les QR codes des points de contrôle du site.
/// Chaque scan est écrit sur le téléphone tout de suite, puis envoyé dès que
/// le réseau le permet.
///
/// Sur un téléphone de site, [author] dit quel agent fait la ronde : personne
/// n'est connecté sur l'appareil.
class RoundScreen extends ConsumerStatefulWidget {
  const RoundScreen({super.key, this.author});

  final RoundAuthor? author;

  @override
  ConsumerState<RoundScreen> createState() => _RoundScreenState();
}

/// Agent qui fait la ronde avec le téléphone partagé du site.
class RoundAuthor {
  const RoundAuthor({
    required this.name,
    required this.actor,
    required this.scope,
    required this.send,
  });

  final String name;

  /// Auteur des scans et cache des points de contrôle (voir RoundRepository).
  final String actor;
  final String scope;

  /// Envoie ce qui attend ; rend un message à afficher, ou null si tout va bien.
  final Future<String?> Function() send;
}

/// Téléphone de site oublié sur l'écran d'une ronde : il se referme seul, pour
/// que le suivant ne scanne pas au nom du précédent.
const _idleClose = Duration(minutes: 20);

class _RoundScreenState extends ConsumerState<RoundScreen> {
  DateTime _lastActivity = DateTime.now();

  RoundsContext? _context;
  List<LocalScan> _scans = const [];
  String? _siteId;
  String? _notice;
  bool _loading = true;
  bool _working = false;
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    // L'état de la ronde dépend de l'heure : on le rafraîchit sans action.
    _ticker = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted) return;
      if (widget.author != null &&
          !_working &&
          (ModalRoute.of(context)?.isCurrent ?? false) &&
          DateTime.now().difference(_lastActivity) > _idleClose) {
        Navigator.of(context).maybePop();
        return;
      }
      setState(() {});
    });
    Future.microtask(() => _load(network: true));
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  /// Relit le cache et les scans locaux ; avec [network], tente aussi de
  /// télécharger les points de contrôle et d'envoyer les scans en attente.
  Future<void> _load({required bool network}) async {
    final author = widget.author;
    final session = author != null
        ? null
        : await ref.read(authRepositoryProvider).currentSyncSession();
    if (author == null && session == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    final rounds = ref.read(roundRepositoryProvider);
    final actor = author?.actor ?? agentActor(session!.owner);
    final scope = author?.scope ?? session!.owner.tenantSlug;

    Future<void> readLocal() async {
      final cached = await rounds.cachedContext(scope);
      final scans = await rounds.recent(actor);
      if (!mounted) return;
      setState(() {
        _context = cached;
        _scans = scans;
        _siteId ??= _defaultSite(cached, scans);
        _loading = false;
      });
    }

    await readLocal();
    if (!network) return;

    if (author != null) {
      final notice = await author.send();
      if (!mounted) return;
      setState(() => _notice = notice);
      await readLocal();
      return;
    }

    final token = session!.token;
    String? notice;
    try {
      await rounds.refreshContext(scope: scope, token: token);
    } on ApiException catch (e) {
      // Hors ligne : on travaille avec les points déjà connus du téléphone.
      if (e.isNetwork) notice = 'Hors ligne : points de contrôle du dernier téléchargement.';
    }
    try {
      final report = await rounds.sync(actor: actor, token: token);
      if (report.error != null && report.pending > 0) {
        notice = '${report.pending} scan(s) en attente d\'envoi (${report.error}).';
      }
    } on ApiException catch (e) {
      notice = 'Session à renouveler : reconnectez-vous pour envoyer vos scans (${e.message}).';
    }
    if (!mounted) return;
    ref.invalidate(agentRoundsContextProvider);
    setState(() => _notice = notice);
    await readLocal();
  }

  /// Site affiché par défaut : celui du dernier scan, sinon celui de la
  /// vacation du jour, sinon le seul site équipé.
  String? _defaultSite(RoundsContext? known, List<LocalScan> scans) {
    if (known == null || known.isEmpty) return null;
    for (final scan in scans) {
      if (known.site(scan.siteId) != null) return scan.siteId;
    }
    final shifts = widget.author != null
        ? const []
        : ref.read(todayShiftsProvider).value ?? const [];
    for (final shift in shifts) {
      if (known.site(shift.siteId) != null) return shift.siteId;
    }
    return known.sites.length == 1 ? known.sites.first.siteId : null;
  }

  Future<void> _scan() async {
    if (_working) return;
    _lastActivity = DateTime.now();
    var actor = widget.author?.actor;
    if (actor == null) {
      final session = await ref.read(authRepositoryProvider).currentSyncSession();
      if (session == null) return;
      actor = agentActor(session.owner);
    }
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);

    final raw = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const QrScanScreen()),
    );
    final code = parseCheckpointQr(raw);
    if (code == null || !mounted) return;

    setState(() => _working = true);
    try {
      final rounds = ref.read(roundRepositoryProvider);
      final match = _context?.match(code);
      final position = await rounds.bestEffortPosition();
      await rounds.record(
        actor: actor,
        code: code,
        match: match,
        position: position,
      );

      final lines = <String>[
        match == null
            ? 'Point scanné ✓ (inconnu de ce téléphone : vérifié à l\'envoi)'
            : '« ${match.checkpoint.name} » scanné ✓',
      ];
      if (position == null) {
        lines.add('⚠ Sans position GPS : ce scan sera à vérifier.');
      } else if (match != null && match.site.lat != null && match.site.lng != null) {
        final distance = Geolocator.distanceBetween(
          position.latitude,
          position.longitude,
          match.site.lat!,
          match.site.lng!,
        );
        if (distance > match.site.radiusM + position.accuracy) {
          lines.add('⚠ À ${distance.round()} m du site : ce scan sera à vérifier.');
        }
      }
      messenger.showSnackBar(SnackBar(content: Text(lines.join('\n'))));
      if (match != null && mounted) setState(() => _siteId = match.site.siteId);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Scan non enregistré : $e')));
    } finally {
      _lastActivity = DateTime.now();
      if (mounted) setState(() => _working = false);
    }
    await _load(network: true);
  }

  @override
  Widget build(BuildContext context) {
    final roundsContext = _context;
    final site = roundsContext?.site(_siteId);
    final pending = _scans.where((s) => s.pending).length;

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.author == null
            ? 'Ronde'
            : 'Ronde de ${widget.author!.name}'),
        actions: [
          if (roundsContext != null && roundsContext.sites.length > 1)
            PopupMenuButton<String>(
              tooltip: 'Changer de site',
              icon: const Icon(Icons.place),
              onSelected: (id) => setState(() => _siteId = id),
              itemBuilder: (context) => [
                for (final s in roundsContext.sites)
                  PopupMenuItem<String>(value: s.siteId, child: Text(s.siteName)),
              ],
            ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _working ? null : _scan,
        icon: _working
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.qr_code_scanner),
        label: Text(_working ? 'Enregistrement…' : 'Scanner un point'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: () => _load(network: true),
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
                children: [
                  if (_notice != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(_notice!,
                          style: TextStyle(color: Colors.orange.shade900)),
                    ),
                  if (pending > 0)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Row(
                        children: [
                          Icon(Icons.cloud_upload, size: 18, color: Colors.grey.shade700),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '$pending scan(s) enregistré(s) sur le téléphone, '
                              'envoi dès que le réseau revient.',
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (roundsContext == null || roundsContext.isEmpty)
                    const _EmptyRounds()
                  else if (site == null)
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          'Scannez un premier point de contrôle : la ronde du '
                          'site s\'affichera ici.',
                          style: TextStyle(color: Colors.grey.shade700),
                        ),
                      ),
                    )
                  else
                    _SiteRoundCard(site: site, scans: _scans, now: DateTime.now()),
                  const SizedBox(height: 20),
                  Text(widget.author == null ? 'Mes scans (24 h)' : 'Ses scans (24 h)',
                      style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 4),
                  if (_scans.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text('Aucun scan pour le moment.',
                          style: TextStyle(color: Colors.grey.shade600)),
                    ),
                  for (final scan in _scans) _ScanTile(scan: scan),
                ],
              ),
            ),
    );
  }
}

class _EmptyRounds extends StatelessWidget {
  const _EmptyRounds();

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Aucun point de contrôle connu',
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
              'Les points apparaissent ici après un premier passage en ligne. '
              'Vous pouvez quand même scanner un QR code : il sera vérifié à l\'envoi.',
              style: TextStyle(color: Colors.grey.shade700),
            ),
          ],
        ),
      ),
    );
  }
}

/// État de la ronde en cours sur un site : chaque point, scanné ou non.
class _SiteRoundCard extends StatelessWidget {
  const _SiteRoundCard({required this.site, required this.scans, required this.now});

  final RoundSite site;
  final List<LocalScan> scans;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final plan = site.plan;
    final slot = plan == null ? null : currentSlot(plan, now);
    // Sans créneau en cours, on montre les scans des 2 dernières heures.
    final from = slot?.start ?? now.subtract(const Duration(hours: 2));
    final to = slot?.end ?? now.add(const Duration(minutes: 1));

    // Premier scan de chaque point dans la fenêtre (rejetés exclus).
    final done = <String, LocalScan>{};
    for (final scan in scans.reversed) {
      if (scan.rejected || scan.siteId != site.siteId || scan.checkpointId == null) continue;
      if (scan.scannedAt.isBefore(from) || !scan.scannedAt.isBefore(to)) continue;
      done.putIfAbsent(scan.checkpointId!, () => scan);
    }
    final total = site.checkpoints.length;
    final count = site.checkpoints.where((c) => done.containsKey(c.id)).length;
    final complete = total > 0 && count == total;

    final String headline;
    if (plan == null) {
      headline = 'Pas de ronde programmée sur ce site';
    } else if (slot == null) {
      headline = 'Pas de ronde attendue en ce moment';
    } else if (complete) {
      headline = 'Ronde faite ✓ — prochaine à ${_hm.format(slot.end)}';
    } else {
      headline = 'Ronde à faire avant ${_hm.format(slot.end)}';
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(site.siteName, style: Theme.of(context).textTheme.titleLarge),
            if (plan != null)
              Text(plan.summary, style: TextStyle(color: Colors.grey.shade600)),
            const SizedBox(height: 12),
            Text(headline, style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                value: total == 0 ? 0 : count / total,
                minHeight: 8,
                backgroundColor: Colors.grey.shade200,
                color: complete ? const Color(0xFF047857) : Brand.ink,
              ),
            ),
            const SizedBox(height: 4),
            Text('$count / $total points', style: TextStyle(color: Colors.grey.shade700)),
            const SizedBox(height: 8),
            for (final checkpoint in site.checkpoints)
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: Icon(
                  done.containsKey(checkpoint.id)
                      ? Icons.check_circle
                      : Icons.radio_button_unchecked,
                  color: done.containsKey(checkpoint.id)
                      ? const Color(0xFF047857)
                      : Colors.grey.shade500,
                ),
                title: Text(checkpoint.name),
                trailing: done.containsKey(checkpoint.id)
                    ? Text(_hm.format(done[checkpoint.id]!.scannedAt))
                    : null,
              ),
            if (plan != null && plan.ordered)
              Text(
                'Ordre imposé : scannez les points dans l\'ordre de la liste.',
                style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
              ),
          ],
        ),
      ),
    );
  }
}

class _ScanTile extends StatelessWidget {
  const _ScanTile({required this.scan});

  final LocalScan scan;

  @override
  Widget build(BuildContext context) {
    final IconData icon;
    final Color color;
    final String state;
    if (scan.rejected) {
      icon = Icons.error;
      color = Colors.red.shade700;
      state = scan.reason ?? 'Refusé';
    } else if (scan.pending) {
      icon = Icons.cloud_upload;
      color = Colors.grey.shade600;
      state = 'En attente d\'envoi';
    } else if (scan.flagged) {
      icon = Icons.warning_amber;
      color = Colors.orange.shade800;
      state = 'Envoyé — à vérifier${scan.reason == null ? '' : ' : ${scan.reason}'}';
    } else {
      icon = Icons.cloud_done;
      color = const Color(0xFF047857);
      state = 'Envoyé';
    }
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, color: color),
      title: Text(scan.checkpointName ?? 'Point de contrôle'),
      subtitle: Text(
        [
          if (scan.siteName != null) scan.siteName!,
          _dayHm.format(scan.scannedAt),
          state,
        ].join(' · '),
      ),
    );
  }
}

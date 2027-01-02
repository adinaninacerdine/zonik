import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart';

import '../../core/api_client.dart';
import '../../core/app_version.dart';
import '../../core/brand.dart';
import '../incidents/incident_card.dart';
import '../incidents/incident_models.dart';
import '../incidents/incident_style.dart';
import '../kiosk/kiosk_controller.dart';
import '../rounds/qr_scan_screen.dart';
import '../rounds/round_models.dart';
import '../rounds/round_providers.dart';

import 'agents_screen.dart';
import 'live_status.dart';
import 'shifts_screen.dart';
import 'site_placement_screen.dart';
import 'supervisor_controller.dart';
import 'supervisor_models.dart';

/// Moroni : centre par défaut tant qu'aucun site n'est géolocalisé.
const _defaultCenter = LatLng(-11.7022, 43.2551);
const _tileUrl = 'https://tile.openstreetmap.org/{z}/{x}/{y}.png';

/// Identifiant de l'app envoyé aux serveurs de tuiles OpenStreetMap (leur
/// règle d'usage exige un User-Agent qui identifie l'application).
const _userAgentPackage = 'com.zonik.pointage';

/// Couleurs des statuts, alignées sur la carte du tableau de bord.
class _StatusStyle {
  const _StatusStyle(this.color, this.onColor);
  final Color color;
  final Color onColor;
}

_StatusStyle _style(SiteLiveStatus s) => switch (s) {
      SiteLiveStatus.covered =>
        const _StatusStyle(Color(0xFF047857), Colors.white),
      SiteLiveStatus.partial =>
        const _StatusStyle(Color(0xFFFBBF24), Color(0xFF0F172A)),
      SiteLiveStatus.pending =>
        const _StatusStyle(Color(0xFF0369A1), Colors.white),
      SiteLiveStatus.lateArrival =>
        const _StatusStyle(Color(0xFFC2410C), Colors.white),
      SiteLiveStatus.uncovered =>
        const _StatusStyle(Color(0xFFDC2626), Colors.white),
      SiteLiveStatus.occupied =>
        const _StatusStyle(Color(0xFF0F766E), Colors.white),
      SiteLiveStatus.idle =>
        const _StatusStyle(Color(0xFFCBD5E1), Color(0xFF334155)),
    };

final _hm = DateFormat('HH:mm');
final _dayHm = DateFormat('dd/MM HH:mm');

String _time(DateTime d) => _hm.format(d.toLocal());
String _dayTime(DateTime d) => _dayHm.format(d.toLocal());

enum _Filter { all, toHandle, ok, unlocated }

/// Espace superviseur : carte des postes, liste des sites, agents, alertes.
class SupervisorHomeScreen extends ConsumerStatefulWidget {
  const SupervisorHomeScreen({super.key});

  @override
  ConsumerState<SupervisorHomeScreen> createState() =>
      _SupervisorHomeScreenState();
}

class _SupervisorHomeScreenState extends ConsumerState<SupervisorHomeScreen> {
  int _tab = 0;
  _Filter _filter = _Filter.all;
  final _mapController = MapController();

  @override
  void dispose() {
    _mapController.dispose();
    super.dispose();
  }

  Future<void> _logout() async {
    final email = ref.read(supervisorAuthProvider).value?.email;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Se déconnecter ?'),
        content: Text([
          if (email != null) 'Compte : $email.',
          'Vous reviendrez à l\'écran de pointage des agents.',
        ].join('\n')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Se déconnecter'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await ref.read(supervisorAuthProvider.notifier).logout();
    }
  }

  void _refresh() {
    ref.read(liveControllerProvider.notifier).refresh();
    ref.invalidate(supervisorAlertsProvider);
    ref.invalidate(supervisorIncidentsProvider);
    ref.invalidate(agentDirectoryProvider);
    ref.invalidate(siteRoundsProvider);
    unawaited(_sendVisits());
  }

  /// Auteur des scans de visite de ce compte sur ce téléphone.
  String? get _visitActor {
    final email = ref.read(supervisorAuthProvider).value?.email;
    return email == null ? null : 'sup:$email';
  }

  /// Envoie les visites restées en attente (hors ligne au moment du scan).
  Future<void> _sendVisits() async {
    final actor = _visitActor;
    if (actor == null) return;
    try {
      final rounds = ref.read(roundRepositoryProvider);
      await ref.read(supervisorRepositoryProvider).withToken(
          (token) => rounds.sync(actor: actor, token: token));
    } catch (e) {
      debugPrint('rondes: envoi des visites impossible ($e)');
    }
  }

  /// Visite de contrôle : le superviseur scanne un point pour tracer son
  /// passage. Le scan ne valide pas la ronde de l'agent.
  Future<void> _scanVisit() async {
    final actor = _visitActor;
    if (actor == null) return;
    final messenger = ScaffoldMessenger.of(context);
    final raw = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => const QrScanScreen(title: 'Visite de contrôle'),
      ),
    );
    final code = parseCheckpointQr(raw);
    if (code == null || !mounted) return;

    final rounds = ref.read(roundRepositoryProvider);
    final supervisor = ref.read(supervisorRepositoryProvider);
    String message;
    try {
      final position = await rounds.bestEffortPosition();
      await rounds.record(actor: actor, code: code, position: position);
      final report = await supervisor.withToken(
          (token) => rounds.sync(actor: actor, token: token));
      if (report.rejected > 0) {
        message = 'QR code refusé : point inconnu ou désactivé.';
      } else if (report.pending > 0) {
        message = 'Hors ligne : visite enregistrée, envoyée au retour du réseau.';
      } else {
        message = position == null
            ? 'Visite enregistrée ✓ (sans position GPS : à vérifier)'
            : 'Visite de contrôle enregistrée ✓';
      }
    } on ApiException catch (e) {
      message = e.message;
    } catch (e) {
      message = 'Visite non enregistrée : $e';
    }
    messenger.showSnackBar(SnackBar(content: Text(message)));
    if (mounted) ref.invalidate(siteRoundsProvider);
  }

  bool get _canConfigure => ref.read(supervisorAuthProvider).value?.canConfigure ?? false;

  void _openSite(SiteLive site, bool planning) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => _SiteDetailSheet(
        site: site,
        planning: planning,
        onPlace: _canConfigure
            ? () {
                Navigator.of(sheetContext).pop();
                _placeSite(site.site);
              }
            : null,
        onAssign: _canConfigure
            ? () {
                Navigator.of(sheetContext).pop();
                _assignAgents(site.site);
              }
            : null,
        onSitePhone: _canConfigure
            ? () {
                Navigator.of(sheetContext).pop();
                _makeSitePhone(site.site);
              }
            : null,
      ),
    );
  }

  /// Ce téléphone devient celui du site : partagé par les agents, sans code.
  Future<void> _makeSitePhone(SupSite site) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Téléphone partagé du site'),
        content: Text(
          'Tous les agents de « ${site.name} » pointeront sur CE téléphone en '
          'montrant leur visage, même sans réseau.\n\n'
          'Vous serez déconnecté de l\'appareil. Ne le faites pas sur votre '
          'téléphone personnel.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Activer'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
        const SnackBar(content: Text('Activation du téléphone…')));
    try {
      await ref.read(kioskControllerProvider.notifier).activate(site.id);
      messenger.hideCurrentSnackBar();
    } on ApiException catch (e) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(e.message)));
    } catch (e) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Activation impossible : $e')));
    }
  }

  /// Rattacher des agents à un site (administrateur ou superviseur).
  Future<void> _assignAgents(SupSite site) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => AssignAgentScreen(site: site)),
    );
  }

  Future<void> _newAgent() async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const NewAgentScreen()),
    );
  }

  /// Vacations du jour et des jours suivants : affecter, remplacer.
  Future<void> _openShifts() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => const ShiftsScreen()),
    );
  }

  /// Créer (site null) ou positionner un site depuis le terrain.
  Future<void> _placeSite(SupSite? site) async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => SitePlacementScreen(site: site)),
    );
  }

  List<LatLng> _points(LiveData data) => [
        for (final s in data.sites)
          if (s.located) LatLng(s.site.lat!, s.site.lng!),
      ];

  void _fitAll(LiveData data) {
    final points = _points(data);
    if (points.isEmpty) return;
    if (points.length == 1) {
      _mapController.move(points.first, 15);
      return;
    }
    _mapController.fitCamera(CameraFit.bounds(
      bounds: LatLngBounds.fromPoints(points),
      padding: const EdgeInsets.all(56),
      maxZoom: 16,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final live = ref.watch(liveControllerProvider);
    final session = ref.watch(supervisorAuthProvider).value;
    final data = live.data;
    final incidents =
        ref.watch(supervisorIncidentsProvider).value ?? const <Incident>[];
    final fresh = [
      for (final i in incidents)
        if (i.isNew) i,
    ];
    // Un nouveau signalement fait vibrer le téléphone, quel que soit l'onglet.
    ref.listen(supervisorIncidentsProvider, (before, after) {
      final known = {
        for (final i in before?.value ?? const <Incident>[]) i.id,
      };
      final added = (after.value ?? const <Incident>[])
          .any((i) => i.isNew && !known.contains(i.id));
      if (added) HapticFeedback.vibrate();
    });

    Widget body;
    if (data == null) {
      body = live.error != null
          ? _ErrorView(message: live.error!, onRetry: _refresh)
          : const Center(child: CircularProgressIndicator());
    } else {
      body = IndexedStack(
        index: _tab,
        children: [
          _mapTab(data),
          _sitesTab(data),
          const AgentsTab(),
          const _AlertsTab(),
        ],
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Quatre icônes à droite : sur un petit écran le titre rétrécit
            // au lieu d'être coupé (« Zonik · Su… »).
            const FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text('Zonik · Superviseur'),
            ),
            if (session != null)
              Text(
                // L'heure de mise à jour d'abord : si la ligne est trop
                // longue, c'est l'e-mail qui est abrégé, pas l'heure.
                [
                  if (AppVersion.name != null) 'v${AppVersion.name}',
                  if (live.lastUpdated != null)
                    'à jour ${_time(live.lastUpdated!)}',
                  session.email,
                ].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall,
              ),
          ],
        ),
        actions: [
          if (session?.canConfigure ?? false)
            IconButton(
              tooltip: 'Vacations : affecter, remplacer',
              visualDensity: VisualDensity.compact,
              onPressed: _openShifts,
              icon: const Icon(Icons.event_available),
            ),
          IconButton(
            tooltip: 'Visite de contrôle : scanner un point',
            visualDensity: VisualDensity.compact,
            onPressed: _scanVisit,
            icon: const Icon(Icons.qr_code_scanner),
          ),
          IconButton(
            tooltip: 'Actualiser',
            visualDensity: VisualDensity.compact,
            onPressed: live.refreshing ? null : _refresh,
            icon: live.refreshing
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: 'Se déconnecter',
            visualDensity: VisualDensity.compact,
            onPressed: _logout,
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: Column(
        children: [
          if (fresh.isNotEmpty)
            _IncidentBanner(
              incidents: fresh,
              onTap: () => setState(() => _tab = 3),
            ),
          if (data != null) _KpiStrip(data: data),
          if (data != null && live.error != null)
            MaterialBanner(
              content: Text(
                  'Actualisation impossible (${live.error}) — dernier état connu affiché.'),
              actions: [
                TextButton(onPressed: _refresh, child: const Text('Réessayer')),
              ],
            ),
          if (data != null && !data.planning)
            Container(
              width: double.infinity,
              color: Colors.grey.shade100,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: const Text(
                'Planning indisponible : seule la présence sur chaque site est affichée.',
                style: TextStyle(fontSize: 12),
              ),
            ),
          Expanded(child: body),
        ],
      ),
      floatingActionButton: !(session?.canConfigure ?? false)
          ? null
          : switch (_tab) {
              1 => FloatingActionButton.extended(
                  heroTag: 'new-site',
                  onPressed: () => _placeSite(null),
                  icon: const Icon(Icons.add_location_alt),
                  label: const Text('Nouveau site'),
                ),
              2 => FloatingActionButton.extended(
                  heroTag: 'new-agent',
                  onPressed: _newAgent,
                  icon: const Icon(Icons.person_add_alt_1),
                  label: const Text('Nouvel agent'),
                ),
              _ => null,
            },
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: [
          const NavigationDestination(
            icon: Icon(Icons.map_outlined),
            selectedIcon: Icon(Icons.map),
            label: 'Carte',
          ),
          NavigationDestination(
            icon: Badge(
              isLabelVisible: (data?.kpis.toHandle ?? 0) > 0,
              label: Text('${data?.kpis.toHandle ?? 0}'),
              child: const Icon(Icons.list_alt_outlined),
            ),
            selectedIcon: const Icon(Icons.list_alt),
            label: 'Sites',
          ),
          const NavigationDestination(
            icon: Icon(Icons.badge_outlined),
            selectedIcon: Icon(Icons.badge),
            label: 'Agents',
          ),
          NavigationDestination(
            icon: Badge(
              isLabelVisible:
                  (data?.kpis.flagged24h ?? 0) + incidents.length > 0,
              label: Text('${(data?.kpis.flagged24h ?? 0) + incidents.length}'),
              child: const Icon(Icons.shield_outlined),
            ),
            selectedIcon: const Icon(Icons.shield),
            label: 'Alertes',
          ),
        ],
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Carte
  // -------------------------------------------------------------------------

  Widget _mapTab(LiveData data) {
    final located = data.sites.where((s) => s.located).toList();
    final points = _points(data);

    return Stack(
      children: [
        FlutterMap(
          mapController: _mapController,
          options: MapOptions(
            initialCenter: points.length == 1 ? points.first : _defaultCenter,
            initialZoom: points.length == 1 ? 15.0 : 12.0,
            // Pas de rotation : le nord reste en haut, plus lisible sur le terrain.
            interactionOptions: const InteractionOptions(
              flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
            ),
            initialCameraFit: points.length > 1
                ? CameraFit.bounds(
                    bounds: LatLngBounds.fromPoints(points),
                    padding: const EdgeInsets.all(56),
                    maxZoom: 16,
                  )
                : null,
          ),
          children: [
            TileLayer(
              urlTemplate: _tileUrl,
              userAgentPackageName: _userAgentPackage,
              maxZoom: 19,
            ),
            CircleLayer(
              circles: [
                for (final s in located)
                  CircleMarker(
                    point: LatLng(s.site.lat!, s.site.lng!),
                    radius: s.site.radiusM,
                    useRadiusInMeter: true,
                    color: _style(s.status).color.withValues(alpha: 0.10),
                    borderColor: _style(s.status).color,
                    borderStrokeWidth: 1,
                  ),
              ],
            ),
            MarkerLayer(
              markers: [
                // Les sites calmes d'abord : les urgents sont dessinés par-dessus.
                for (final s in located.reversed)
                  Marker(
                    point: LatLng(s.site.lat!, s.site.lng!),
                    width: 48,
                    height: 48,
                    child: _SiteMarker(
                      site: s,
                      onTap: () => _openSite(s, data.planning),
                    ),
                  ),
              ],
            ),
            const SimpleAttributionWidget(
              source: Text('OpenStreetMap'),
            ),
          ],
        ),
        Positioned(
          top: 12,
          right: 12,
          child: FloatingActionButton.small(
            heroTag: 'fit-all',
            tooltip: 'Tout voir',
            onPressed: () => _fitAll(data),
            child: const Icon(Icons.zoom_out_map),
          ),
        ),
        if (data.kpis.unlocated > 0)
          Positioned(
            left: 12,
            right: 72,
            top: 12,
            child: Card(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Text(
                  '${data.kpis.unlocated} site(s) sans position GPS : '
                  'visibles dans l\'onglet Sites, pas sur la carte.',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ),
          ),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Liste des sites
  // -------------------------------------------------------------------------

  bool _isOk(SiteLive s) =>
      s.status == SiteLiveStatus.covered || s.status == SiteLiveStatus.occupied;

  Widget _sitesTab(LiveData data) {
    final sites = switch (_filter) {
      _Filter.all => data.sites,
      _Filter.toHandle =>
        data.sites.where((s) => toHandleStatuses.contains(s.status)).toList(),
      _Filter.ok => data.sites.where(_isOk).toList(),
      _Filter.unlocated => data.sites.where((s) => !s.located).toList(),
    };
    final counts = {
      _Filter.all: data.sites.length,
      _Filter.toHandle:
          data.sites.where((s) => toHandleStatuses.contains(s.status)).length,
      _Filter.ok: data.sites.where(_isOk).length,
      _Filter.unlocated: data.kpis.unlocated,
    };
    final filters = data.planning
        ? const [
            (_Filter.all, 'Tous'),
            (_Filter.toHandle, 'À traiter'),
            (_Filter.ok, 'Couverts'),
          ]
        : const [(_Filter.all, 'Tous'), (_Filter.ok, 'Occupés')];
    final canConfigure = ref.watch(supervisorAuthProvider).value?.canConfigure ?? false;

    return RefreshIndicator(
      onRefresh: () => ref.read(liveControllerProvider.notifier).refresh(),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
            child: Wrap(
              spacing: 8,
              children: [
                for (final (key, label) in filters)
                  ChoiceChip(
                    label: Text('$label ${counts[key]}'),
                    selected: _filter == key,
                    onSelected: (_) => setState(() => _filter = key),
                  ),
                if (data.kpis.unlocated > 0)
                  ChoiceChip(
                    avatar: const Icon(Icons.location_off, size: 16),
                    label: Text('Sans GPS ${counts[_Filter.unlocated]}'),
                    selected: _filter == _Filter.unlocated,
                    onSelected: (_) =>
                        setState(() => _filter = _Filter.unlocated),
                  ),
              ],
            ),
          ),
          if (sites.isEmpty)
            Padding(
              padding: const EdgeInsets.all(32),
              child: Text(
                switch (_filter) {
                  _Filter.toHandle => 'Rien à traiter pour l\'instant.',
                  _Filter.unlocated => 'Tous les sites ont une position GPS ✓',
                  _ => 'Aucun site dans ce filtre.',
                },
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.grey.shade600),
              ),
            ),
          for (final s in sites) ...[
            ListTile(
              onTap: () => _openSite(s, data.planning),
              leading: _StatusDot(site: s, size: 40),
              title: Text(s.site.name, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                [
                  statusLabel(s.status, planning: data.planning),
                  if (s.elapsedMin != null && s.status != SiteLiveStatus.partial)
                    'depuis ${formatElapsed(s.elapsedMin!)}',
                  if (!s.located) 'sans position GPS',
                ].join(' · '),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (s.flagged24h > 0)
                    Badge(
                      label: Text('${s.flagged24h}'),
                      child: const Icon(Icons.shield, color: Colors.red),
                    ),
                  if (canConfigure && !s.located)
                    IconButton(
                      tooltip: 'Positionner ce site',
                      onPressed: () => _placeSite(s.site),
                      icon: Icon(Icons.add_location_alt,
                          color: Brand.ink),
                    )
                  else
                    const Icon(Icons.chevron_right),
                ],
              ),
            ),
            const Divider(height: 1),
          ],
          // Place pour le bouton « Nouveau site ».
          const SizedBox(height: 88),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Widgets
// ---------------------------------------------------------------------------

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off, size: 48, color: Colors.grey),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton(onPressed: onRetry, child: const Text('Réessayer')),
          ],
        ),
      ),
    );
  }
}

class _KpiStrip extends StatelessWidget {
  const _KpiStrip({required this.data});

  final LiveData data;

  @override
  Widget build(BuildContext context) {
    final k = data.kpis;
    final items = data.planning
        ? [
            ('Couverts', '${k.coveredSites}/${k.plannedSites}', false),
            ('À traiter', '${k.toHandle}', k.toHandle > 0),
            ('En poste', '${k.agentsPresent}', false),
            ('Alertes 24 h', '${k.flagged24h}', k.flagged24h > 0),
          ]
        : [
            ('Occupés', '${k.occupiedSites}/${k.totalSites}', false),
            ('En poste', '${k.agentsPresent}', false),
            ('Sans GPS', '${k.unlocated}', false),
            ('Alertes 24 h', '${k.flagged24h}', k.flagged24h > 0),
          ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
      child: Row(
        children: [
          for (final (label, value, alert) in items)
            Expanded(
              child: Card(
                margin: const EdgeInsets.symmetric(horizontal: 4),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                  child: Column(
                    children: [
                      Text(
                        value,
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          color: alert ? Colors.red.shade700 : null,
                        ),
                      ),
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 11, color: Colors.grey.shade700),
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

/// Pastille d'un site : effectif présent / requis sur la couleur du statut.
/// Le texte double la couleur (lisible sans distinguer les teintes).
class _StatusDot extends StatelessWidget {
  const _StatusDot({required this.site, this.size = 36});

  final SiteLive site;
  final double size;

  @override
  Widget build(BuildContext context) {
    final style = _style(site.status);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: style.color,
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white, width: 2),
        boxShadow: const [
          BoxShadow(color: Colors.black26, blurRadius: 3, offset: Offset(0, 1)),
        ],
      ),
      child: Text(
        markerText(site),
        style: TextStyle(
          color: style.onColor,
          fontSize: 11,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }
}

class _SiteMarker extends StatelessWidget {
  const _SiteMarker({required this.site, required this.onTap});

  final SiteLive site;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          if (site.status == SiteLiveStatus.uncovered)
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.red.withValues(alpha: 0.25),
              ),
            ),
          _StatusDot(site: site),
          if (site.flagged24h > 0)
            Positioned(
              top: 2,
              right: 2,
              child: Container(
                width: 16,
                height: 16,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: Colors.red.shade700,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white),
                ),
                child: const Text(
                  '!',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SiteDetailSheet extends StatelessWidget {
  const _SiteDetailSheet({
    required this.site,
    required this.planning,
    this.onPlace,
    this.onAssign,
    this.onSitePhone,
  });

  final SiteLive site;
  final bool planning;

  /// Positionner le site sur place (administrateur ou superviseur), sinon null.
  final VoidCallback? onPlace;

  /// Rattacher des agents à ce site (administrateur ou superviseur), sinon null.
  final VoidCallback? onAssign;

  /// Faire de cet appareil le téléphone partagé du site, sinon null.
  final VoidCallback? onSitePhone;

  @override
  Widget build(BuildContext context) {
    final style = _style(site.status);
    final theme = Theme.of(context);
    final expected = site.agents.where((a) => a.planned).length;
    final unassigned = site.required - expected;
    final caption = TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.4,
      color: Colors.grey.shade600,
    );

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.55,
      minChildSize: 0.3,
      maxChildSize: 0.92,
      builder: (context, controller) => ListView(
        controller: controller,
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        children: [
          Text(site.site.name, style: theme.textTheme.titleLarge),
          if (site.site.island != null && site.site.island!.isNotEmpty)
            Text(site.site.island!, style: TextStyle(color: Colors.grey.shade600)),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Chip(
                label: Text(statusLabel(site.status, planning: planning)),
                backgroundColor: style.color.withValues(alpha: 0.15),
                side: BorderSide.none,
                visualDensity: VisualDensity.compact,
              ),
              Text(
                site.required > 0
                    ? '${site.present}/${site.required} agent(s) en poste'
                    : '${site.present} agent(s) sur place',
              ),
            ],
          ),
          if (site.elapsedMin != null) ...[
            const SizedBox(height: 8),
            Text('Vacation commencée depuis ${formatElapsed(site.elapsedMin!)}.'),
          ],
          if (site.currentShifts.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text('VACATION EN COURS', style: caption),
            const SizedBox(height: 4),
            for (final shift in site.currentShifts)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  children: [
                    Expanded(child: Text(shift.postName)),
                    Text(
                      '${_time(shift.startsAt)} – ${_time(shift.endsAt)} · '
                      '${shift.agentsRequired} requis',
                      style: TextStyle(color: Colors.grey.shade700),
                    ),
                  ],
                ),
              ),
          ],
          const SizedBox(height: 16),
          Text('AGENTS', style: caption),
          if (site.agents.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                site.required > 0
                    ? 'Aucun agent affecté à cette vacation.'
                    : 'Personne sur place.',
                style: TextStyle(color: Colors.grey.shade600),
              ),
            ),
          for (final agent in site.agents) _AgentTile(agent: agent),
          if (unassigned > 0)
            Text(
              '$unassigned place(s) sans agent affecté au planning.',
              style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
            ),
          // Rondes du jour : affichées seulement si le site en attend.
          Consumer(
            builder: (context, ref, _) {
              final rounds = ref.watch(siteRoundsProvider(site.site.id)).value;
              if (rounds == null) return const SizedBox.shrink();
              final ends = rounds.currentEndsAt;
              return Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('RONDES AUJOURD\'HUI', style: caption),
                    const SizedBox(height: 4),
                    Text(
                      '${rounds.done} faite(s) · ${rounds.partial} partielle(s) · '
                      '${rounds.missed} manquée(s)',
                      style: TextStyle(
                        color: rounds.missed > 0 ? Colors.red.shade700 : null,
                      ),
                    ),
                    if (rounds.currentTotal != null)
                      Text(
                        'En cours : ${rounds.currentScanned ?? 0}/${rounds.currentTotal} point(s)'
                        '${ends == null ? '' : ', avant ${_time(ends)}'}',
                        style: TextStyle(color: Colors.grey.shade700),
                      ),
                  ],
                ),
              );
            },
          ),
          if (site.nextShift != null) ...[
            const SizedBox(height: 12),
            Text(
              'Prochaine vacation : ${_dayTime(site.nextShift!.startsAt)} '
              '(${site.nextShift!.postName}).',
              style: TextStyle(color: Colors.grey.shade700),
            ),
          ],
          if (site.flagged24h > 0) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Icon(Icons.shield, size: 18, color: Colors.red.shade700),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '${site.flagged24h} pointage(s) signalé(s) depuis 24 h.',
                    style: TextStyle(color: Colors.red.shade700),
                  ),
                ),
              ],
            ),
          ],
          if (!site.located) ...[
            const SizedBox(height: 12),
            Text(
              'Site sans position GPS : il n\'apparaît pas sur la carte et '
              'le contrôle de zone ne s\'applique pas.',
              style: TextStyle(color: Colors.grey.shade600),
            ),
          ],
          if (onPlace != null) ...[
            const SizedBox(height: 16),
            site.located
                ? OutlinedButton.icon(
                    onPressed: onPlace,
                    icon: const Icon(Icons.edit_location_alt),
                    label: const Text('Repositionner le site'),
                  )
                : FilledButton.icon(
                    onPressed: onPlace,
                    icon: const Icon(Icons.add_location_alt),
                    label: const Text('Positionner le site ici'),
                  ),
          ],
          if (onAssign != null) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: onAssign,
              icon: const Icon(Icons.person_add_alt_1),
              label: const Text('Rattacher des agents'),
            ),
          ],
          if (onSitePhone != null) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: onSitePhone,
              icon: const Icon(Icons.phonelink_ring_outlined),
              label: const Text('Utiliser ce téléphone pour le site'),
            ),
          ],
        ],
      ),
    );
  }
}

class _AgentTile extends StatelessWidget {
  const _AgentTile({required this.agent});

  final AgentOnSite agent;

  @override
  Widget build(BuildContext context) {
    final detail = agent.planned
        ? [
            agent.postName,
            if (agent.role != null && agent.role != 'titulaire')
              agent.role == 'remplacant' ? 'remplaçant' : agent.role,
          ].whereType<String>().join(' · ')
        : 'Non planifié sur ce site';
    final subtitle =
        [agent.matricule, detail].whereType<String>().where((s) => s.isNotEmpty).join(' · ');

    final Widget state;
    if (agent.present && agent.since != null) {
      state = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (agent.flagged)
            Icon(Icons.shield, size: 16, color: Colors.red.shade700),
          Text('Depuis ${_time(agent.since!)}'),
        ],
      );
    } else if (agent.elsewhere != null) {
      state = SizedBox(
        width: 120,
        child: Text(
          'Pointé sur ${agent.elsewhere}',
          textAlign: TextAlign.right,
          style: TextStyle(color: Colors.red.shade700, fontSize: 12),
        ),
      );
    } else {
      state = Text('Non pointé', style: TextStyle(color: Colors.red.shade700));
    }

    return ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      leading: CircleAvatar(
        radius: 16,
        backgroundColor:
            agent.present ? Brand.limeSoft : Colors.grey.shade200,
        child: Icon(
          agent.present ? Icons.person : Icons.person_off_outlined,
          size: 18,
          color: agent.present ? Brand.ink : Colors.grey.shade600,
        ),
      ),
      title: Text(agent.fullName, overflow: TextOverflow.ellipsis),
      subtitle: subtitle.isEmpty ? null : Text(subtitle),
      trailing: state,
    );
  }
}

class _AlertsTab extends ConsumerWidget {
  const _AlertsTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final alerts = ref.watch(supervisorAlertsProvider);
    final incidents =
        ref.watch(supervisorIncidentsProvider).value ?? const <Incident>[];

    Future<void> reload() {
      ref.invalidate(supervisorIncidentsProvider);
      return ref.refresh(supervisorAlertsProvider.future);
    }

    Widget title(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: Text(text, style: Theme.of(context).textTheme.titleMedium),
        );

    // Les signalements des agents d'abord, puis les pointages à vérifier.
    return RefreshIndicator(
      onRefresh: reload,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          if (incidents.isNotEmpty)
            SliverList.list(
              children: [
                title('Signalements des agents'),
                for (final i in incidents)
                  IncidentCard(key: ValueKey(i.id), incident: i),
                title('Pointages à vérifier'),
              ],
            ),
          ...alerts.when(
            loading: () => const [
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.all(48),
                  child: Center(child: CircularProgressIndicator()),
                ),
              ),
            ],
            error: (e, _) => [
              SliverToBoxAdapter(
                child: _ErrorView(
                  message: e.toString(),
                  onRetry: () => ref.invalidate(supervisorAlertsProvider),
                ),
              ),
            ],
            data: (list) => [
              if (list.isEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(
                      'Aucun pointage suspect sur les 7 derniers jours.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.grey.shade600),
                    ),
                  ),
                )
              else
                SliverList.separated(
                  itemCount: list.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, i) => _AlertTile(alert: list[i]),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Signalement pas encore vu : en haut de tous les onglets, jusqu'à ce que le
/// superviseur l'ouvre.
class _IncidentBanner extends StatelessWidget {
  const _IncidentBanner({required this.incidents, required this.onTap});

  final List<Incident> incidents;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final first = incidents.first;
    final more = incidents.length - 1;
    return Material(
      color: first.kind.color,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
          child: Row(
            children: [
              Icon(first.kind.icon, color: Colors.white),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '${first.kind.label}, ${first.siteName ?? first.who}, '
                  '${_time(first.reportedAt)}'
                  '${more > 0 ? ' et $more autre${more > 1 ? 's' : ''}' : ''}',
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w700),
                ),
              ),
              const Icon(Icons.chevron_right, color: Colors.white),
            ],
          ),
        ),
      ),
    );
  }
}

class _AlertTile extends StatelessWidget {
  const _AlertTile({required this.alert});

  final SupAlert alert;

  @override
  Widget build(BuildContext context) {
    final p = alert.punch;
    return ListTile(
      leading: CircleAvatar(
        backgroundColor: Colors.red.shade50,
        child: Icon(
          p.faceMatch == false
              ? Icons.face_retouching_off
              : p.insideFence == false
                  ? Icons.wrong_location
                  : Icons.report_gmailerrorred,
          color: Colors.red.shade700,
        ),
      ),
      title: Text(
        [alert.agentName, if (alert.matricule != null) alert.matricule].join(' · '),
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        '${p.type == 'in' ? 'Arrivée' : 'Départ'} ${_dayTime(p.punchedAt)}'
        '${alert.siteName != null ? ' · ${alert.siteName}' : ''}\n'
        '${alert.reasons.join(' · ')}',
      ),
      isThreeLine: true,
    );
  }
}

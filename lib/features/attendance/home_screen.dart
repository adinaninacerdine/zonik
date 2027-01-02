import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:intl/intl.dart';

import '../../core/app_version.dart';
import '../../core/brand.dart';
import '../../core/config.dart';
import '../../data/database.dart';
import '../../providers.dart';
import '../auth/auth_controller.dart';
import '../face/enroll_screen.dart';
import '../face/face_repository.dart';
import '../incidents/incident_repository.dart';
import '../incidents/report_screen.dart';
import '../liveness/liveness_screen.dart';
import '../planning/planning_repository.dart';
import '../rounds/round_providers.dart';
import '../rounds/round_screen.dart';
import 'connection_status.dart';
import 'duty_status.dart';
import 'geofence.dart';
import 'punch_done_screen.dart';
import 'punch_flow.dart';
import 'sync_service.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen>
    with WidgetsBindingObserver {
  bool _busy = false;

  /// Où en est le visage de l'agent (en attente, validé, refusé…).
  FaceState _face = FaceState.unknown;
  bool _enrolling = false;

  /// Signalements pas encore partis (hors ligne).
  int _incidentsPending = 0;

  /// Rafraîchit la durée « En poste depuis… » sans action de l'agent.
  Timer? _clock;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _clock = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
      if (_incidentsPending > 0) _countIncidents();
    });
    // Démarre l'écoute réseau + la minuterie, fait le ménage et lance une
    // première sync (pointages + planning/sites).
    Future.microtask(() {
      ref.read(syncServiceProvider).start();
      _checkFace();
      _refreshRounds();
      _countIncidents();
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Retour au premier plan (l'agent rouvre l'app) : on tente l'envoi.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      ref.read(syncServiceProvider).kick();
      _refreshRounds();
      // Le bureau a peut-être validé ou refusé le visage entre-temps.
      _checkFace();
    }
  }

  Future<void> _countIncidents() async {
    final owner = ref.read(ownerProvider);
    if (owner == null) return;
    final n = await ref
        .read(incidentRepositoryProvider)
        .pendingCount(IncidentRepository.agentScope(owner));
    if (mounted && n != _incidentsPending) {
      setState(() => _incidentsPending = n);
    }
  }

  /// « Signaler » : deux touches, rien à écrire, marche sans réseau.
  Future<void> _report() async {
    final owner = ref.read(ownerProvider);
    if (owner == null) return;
    final incidents = ref.read(incidentRepositoryProvider);
    final rounds = ref.read(roundRepositoryProvider);
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ReportScreen(
          report: ReportContext(
            position: rounds.bestEffortPosition,
            alertPhone: () => incidents.alertPhone(owner.tenantSlug),
            save: ({required kind, employeeId, photo, position}) =>
                incidents.record(
              scope: IncidentRepository.agentScope(owner),
              kind: kind,
              photo: photo,
              position: position,
            ),
            send: ref.read(sendAgentIncidentsProvider),
          ),
        ),
      ),
    );
    await _countIncidents();
  }

  /// Rondes : télécharge les points de contrôle de l'entreprise et envoie
  /// les scans en attente. Silencieux : hors ligne, ou si l'entreprise n'a
  /// pas de rondes, l'accueil reste tel quel.
  Future<void> _refreshRounds() async {
    final session = await ref.read(authRepositoryProvider).currentSyncSession();
    if (session == null) return;
    final rounds = ref.read(roundRepositoryProvider);
    try {
      await rounds.refreshContext(
        scope: session.owner.tenantSlug,
        token: session.token,
      );
      await rounds.sync(actor: agentActor(session.owner), token: session.token);
    } catch (e) {
      debugPrint('rondes: actualisation impossible ($e)');
    }
    if (mounted) ref.invalidate(agentRoundsContextProvider);
  }

  Future<void> _openRounds() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => const RoundScreen()),
    );
    if (mounted) ref.invalidate(agentRoundsContextProvider);
  }

  /// Visage : demande au serveur où il en est (lancement, retour dans l'app).
  /// Jamais enregistré, ou refusé par le bureau : l'enregistrement s'ouvre.
  /// En attente : l'accueil l'affiche, l'agent peut pointer en attendant.
  /// Entreprise sans vérification du visage : rien n'est demandé.
  Future<void> _checkFace() async {
    if (_enrolling) return; // enregistrement en cours : rien à redemander
    final faces = ref.read(faceRepositoryProvider);
    final state = await faces.refresh();
    if (!mounted || _enrolling) return;
    setState(() => _face = state);
    final needsFace =
        state == FaceState.missing || state == FaceState.rejected;
    if (needsFace) await _enrollFace();
  }

  Future<void> _enrollFace() async {
    if (_enrolling || _busy) return;
    _enrolling = true;
    final messenger = ScaffoldMessenger.of(context);
    final done = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => EnrollScreen(rejected: _face == FaceState.rejected),
      ),
    );
    _enrolling = false;
    if (!mounted) return;
    if (done == true) {
      setState(() => _face = FaceState.pending);
      messenger.showSnackBar(const SnackBar(
        content: Text(
            'Visage envoyé. Il attend la validation de votre bureau.'),
      ));
    }
  }

  Future<Position> _getPosition() async {
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      throw Exception('Activez la localisation (GPS) sur le téléphone.');
    }
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.denied ||
        permission == LocationPermission.deniedForever) {
      throw Exception(
          'Autorisez l\'accès à la position dans les réglages de l\'app.');
    }
    try {
      return await Geolocator.getCurrentPosition(
        locationSettings: LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: AppConfig.gpsTimeout,
        ),
      );
    } on Exception {
      // Signal GPS faible : on retombe sur la dernière position connue.
      // Son heure de fix part avec le pointage : le serveur voit son âge.
      final last = await Geolocator.getLastKnownPosition();
      if (last != null) return last;
      rethrow;
    }
  }

  /// État de poste, d'après le dernier pointage non refusé par le serveur.
  DutyStatus _duty(List<Punch> recent, DateTime now) {
    final valid = recent.where((p) => !p.rejected);
    final last = valid.isEmpty ? null : valid.first;
    return resolveDuty(
      lastType: last?.type,
      lastAt: last?.punchedAt,
      siteName: last?.siteName,
      now: now,
    );
  }

  /// Demande confirmation quand le pointage contredit l'état affiché
  /// (arrivée alors qu'on est déjà en poste, départ sans arrivée), puis pointe.
  Future<void> _askThenPunch(String type, DutyStatus duty) async {
    final String? question;
    if (type == 'in' && duty.onDuty) {
      question = 'Vous êtes déjà en poste depuis '
          '${formatDutyTime(duty.since!, DateTime.now())}. '
          'Pointer une nouvelle arrivée ?';
    } else if (type == 'out' && duty.state == DutyState.offDuty) {
      question = 'Vous n\'êtes pas en poste : aucune arrivée n\'est en cours. '
          'Pointer un départ quand même ?';
    } else {
      question = null;
    }
    if (question != null) {
      // Copie non nulle : dans la fonction du dialogue, le compilateur ne
      // retient pas que « question » a été vérifiée juste au-dessus.
      final String message = question;
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(type == 'in' ? 'Déjà en poste' : 'Pas d\'arrivée en cours'),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Annuler'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(type == 'in' ? 'Pointer l\'arrivée' : 'Pointer le départ'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    await _punch(type);
  }

  /// Pointage : scan du visage, position cherchée EN MÊME TEMPS (quand le
  /// visage est validé elle est en général déjà là), enregistrement local,
  /// puis écran de résultat plein écran.
  Future<void> _punch(String type) async {
    if (_busy) return;
    final owner = ref.read(ownerProvider);
    if (owner == null) return;
    setState(() => _busy = true);
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final punches = ref.read(punchRepositoryProvider);

    final position = ValueNotifier<PositionStatus>(const PositionSearching());
    final positionFuture = _getPosition();
    unawaited(positionFuture.then<void>(
      (p) async {
        ZoneCheck zone;
        try {
          zone = await punches.previewZone(owner: owner, position: p);
        } catch (_) {
          zone = ZoneCheck.unknown;
        }
        position.value = PositionFound(zone);
      },
      onError: (Object e) {
        position.value = PositionFailed(_errorText(e));
      },
    ));

    // Heure : « vérifiée » si le téléphone est à l'heure du serveur.
    final offset = ref.read(syncStateProvider).value?.clockOffset;
    final String? timeNote;
    if (offset == null) {
      timeNote = null;
    } else if (offset.abs() <= AppConfig.clockSkewWarning) {
      timeNote = 'vérifiée';
    } else {
      timeNote = 'décalée de ${offset.abs().inMinutes} min';
    }

    try {
      await navigator.push<void>(MaterialPageRoute<void>(
        builder: (_) => LivenessScreen(
          punch: PunchPreview(
            title: type == 'in' ? 'Arrivée' : 'Départ',
            position: position,
            time: DateFormat('HH:mm').format(DateTime.now()),
            timeNote: timeNote,
            onVerified: (result) => _record(
              type: type,
              owner: owner,
              result: result,
              positionFuture: positionFuture,
              navigator: navigator,
              messenger: messenger,
            ),
          ),
        ),
      ));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Visage validé : enregistre le pointage sur le téléphone (jamais bloqué
  /// par le réseau), lance l'envoi, et remplace l'écran de scan par le
  /// résultat. Sans position, rien n'est enregistré : on revient à l'accueil
  /// avec la raison.
  Future<void> _record({
    required String type,
    required Owner owner,
    required LivenessResult result,
    required Future<Position> positionFuture,
    required NavigatorState navigator,
    required ScaffoldMessengerState messenger,
  }) async {
    try {
      final p = await positionFuture;
      final receipt = await ref.read(punchRepositoryProvider).punch(
            owner: owner,
            type: type,
            position: p,
            faceScore: result.faceScore,
            faceMatch: result.faceMatch,
            photoJpeg: result.photoJpeg,
          );
      ref.read(syncServiceProvider).kick();
      unawaited(navigator.pushReplacement<void, void>(PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 250),
        pageBuilder: (context, animation, secondaryAnimation) => PunchDoneScreen(
          outcome: PunchOutcome(
            clientUuid: receipt.clientUuid,
            type: type,
            at: receipt.at,
            zone: receipt.zone,
            faceMatch: result.faceMatch,
          ),
        ),
        transitionsBuilder: (context, animation, secondaryAnimation, child) =>
            FadeTransition(opacity: animation, child: child),
      )));
    } catch (e) {
      navigator.pop();
      messenger.showSnackBar(SnackBar(
        content: Text('Pointage non enregistré : ${_errorText(e)}'),
        backgroundColor: Colors.red,
        duration: const Duration(seconds: 6),
      ));
    }
  }

  /// Déconnexion : si des pointages n'ont pas pu partir, on prévient
  /// (ils restent sur le téléphone, attachés à cet agent).
  Future<void> _logout() async {
    final pending = ref.read(pendingCountProvider).value ?? 0;
    if (pending > 0) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Pointages pas encore envoyés'),
          content: Text(
            '$pending pointage${pending > 1 ? 's' : ''} n\''
            '${pending > 1 ? 'ont' : 'a'} pas encore été envoyé'
            '${pending > 1 ? 's' : ''} au serveur.\n\n'
            'Rien n\'est perdu : ils restent sur ce téléphone et partiront '
            'automatiquement à ta prochaine connexion.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Rester connecté'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Se déconnecter'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    } else {
      // Un agent connecté par QR code n'a pas de PIN : un doigt qui glisse ne
      // doit pas le mettre dehors.
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Se déconnecter ?'),
          content: const Text(
            'Pour revenir, il vous faudra votre PIN, ou le QR code de votre '
            'superviseur.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Rester connecté'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Se déconnecter'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    await ref.read(authControllerProvider.notifier).logout();
  }

  Future<void> _refreshPlanning() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(planningRepositoryProvider).refresh(force: true);
    } catch (e) {
      messenger.showSnackBar(SnackBar(
        content: Text('Planning non mis à jour ($e). '
            'Le planning enregistré reste affiché.'),
      ));
    }
  }

  Future<void> _showPunch(Punch p) async {
    if (!p.rejected) return;
    final retry = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Pointage refusé par le serveur'),
        content: Text(
          '${p.lastError ?? 'Motif inconnu.'}\n\n'
          'Préviens ton superviseur. S\'il a corrigé le problème, tu peux '
          'renvoyer ce pointage.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Fermer'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Renvoyer'),
          ),
        ],
      ),
    );
    if (retry == true) {
      await ref.read(databaseProvider).retryRejected(p.clientUuid);
      ref.read(syncServiceProvider).kick(force: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(authControllerProvider).value;
    final pending = ref.watch(pendingCountProvider).value ?? 0;
    final othersPending = ref.watch(othersPendingCountProvider).value ?? 0;
    final recent = ref.watch(recentPunchesProvider).value ?? const [];
    final today = ref.watch(todayShiftsProvider).value;
    final fetchedAt = ref.watch(planningFetchedAtProvider).value;
    final sync = ref.watch(syncStateProvider).value ?? const SyncState();
    final roundsContext = ref.watch(agentRoundsContextProvider).value;
    final hasRounds = roundsContext != null && !roundsContext.isEmpty;
    final connection = ref.watch(connectionProvider);
    final now = DateTime.now();
    final duty = _duty(recent, now);

    return Scaffold(
      appBar: AppBar(
        title: const Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              'Zonik',
              style: TextStyle(
                fontFamily: Brand.fontFamily,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.5,
              ),
            ),
            SizedBox(width: 8),
            Padding(
              padding: EdgeInsets.only(bottom: 3),
              child: AppVersionLabel(),
            ),
          ],
        ),
        actions: [
          ConnectionPill(level: connection),
          IconButton(
            tooltip: 'Se déconnecter',
            icon: const Icon(Icons.logout),
            onPressed: _logout,
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Row(
              children: [
                const CircleAvatar(
                  backgroundColor: Brand.lime,
                  foregroundColor: Brand.ink,
                  child: Icon(Icons.person),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        session?.fullName.isNotEmpty == true
                            ? session!.fullName
                            : (session?.matricule ?? ''),
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.bold),
                      ),
                      Text(
                        session?.fullName.isNotEmpty == true
                            ? '${session!.matricule} · ${session.tenantSlug}'
                            : (session?.tenantSlug ?? ''),
                        style: TextStyle(color: Colors.grey.shade600),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          DutyCard(status: duty, now: now),
          if (_face == FaceState.pending)
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: _Banner(
                color: Colors.orange,
                icon: Icons.hourglass_top,
                text: 'Visage en attente de validation par votre bureau. '
                    'Vous pouvez pointer en attendant.',
              ),
            ),
          if (_face == FaceState.rejected || _face == FaceState.missing)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: _Banner(
                color: Colors.red,
                icon: Icons.face_retouching_off,
                text: _face == FaceState.rejected
                    ? 'Votre visage a été refusé par votre bureau. '
                        'Enregistrez-le à nouveau.'
                    : 'Votre visage n\'est pas enregistré.',
                action: TextButton(
                  onPressed: _enrollFace,
                  child: Text(
                      _face == FaceState.rejected ? 'Refaire' : 'Enregistrer'),
                ),
              ),
            ),
          _SyncPanel(
            state: sync,
            connection: connection,
            pending: pending,
            othersPending: othersPending,
            onSyncNow: () => ref.read(syncServiceProvider).kick(force: true),
            onReconnect: () =>
                ref.read(authControllerProvider.notifier).logout(),
          ),
          // Vacation du jour, lue dans le cache : visible hors ligne.
          if (today != null)
            _TodayCard(
              shifts: today,
              fetchedAt: fetchedAt,
              online: connection == ConnectionLevel.online ||
                  connection == ConnectionLevel.sending,
              onRefresh: _refreshPlanning,
            ),
          if (_incidentsPending > 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: _Banner(
                color: Colors.orange,
                icon: Icons.campaign,
                text: '$_incidentsPending signalement'
                    '${_incidentsPending > 1 ? 's' : ''} pas encore '
                    '${_incidentsPending > 1 ? 'envoyés' : 'envoyé'} : envoi '
                    'automatique dès le retour du réseau.',
              ),
            ),
          // Quatre boutons au plus sur cet écran : ronde, signaler, arrivée,
          // départ. La ronde n'apparaît que si l'entreprise a des points de
          // contrôle.
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Row(
              children: [
                if (hasRounds) ...[
                  Expanded(
                    child: _ToolButton(
                      icon: Icons.qr_code_scanner,
                      label: 'Ronde',
                      onPressed: _openRounds,
                    ),
                  ),
                  const SizedBox(width: 16),
                ],
                Expanded(
                  child: _ToolButton(
                    icon: Icons.campaign,
                    label: hasRounds ? 'Signaler' : 'Signaler un problème',
                    onPressed: _report,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Expanded(
                  child: _PunchButton(
                    label: 'ARRIVÉE',
                    icon: Icons.login,
                    color: const Color(0xFF2FA64E),
                    primary: !duty.onDuty,
                    busy: _busy,
                    onPressed: () => _askThenPunch('in', duty),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: _PunchButton(
                    label: 'DÉPART',
                    icon: Icons.logout,
                    color: const Color(0xFFE5484D),
                    primary: duty.onDuty,
                    busy: _busy,
                    onPressed: () => _askThenPunch('out', duty),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          const Divider(),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Historique',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          ),
          Expanded(
            child: recent.isEmpty
                ? Center(
                    child: Text(
                      'Aucun pointage pour le moment.',
                      style: TextStyle(color: Colors.grey.shade600),
                    ),
                  )
                : ListView.builder(
                    itemCount: recent.length,
                    itemBuilder: (context, index) => _PunchTile(
                      punch: recent[index],
                      onTap: () => _showPunch(recent[index]),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

/// Message d'erreur lisible (sans le préfixe « Exception: »).
String _errorText(Object e) => e.toString().replaceFirst(RegExp(r'^Exception: '), '');

/// Bandeau d'état de la synchronisation : session à renouveler, pointages
/// en attente, heure du téléphone décalée, ou tout est à jour.
class _SyncPanel extends StatelessWidget {
  const _SyncPanel({
    required this.state,
    required this.connection,
    required this.pending,
    required this.othersPending,
    required this.onSyncNow,
    required this.onReconnect,
  });

  final SyncState state;
  final ConnectionLevel connection;
  final int pending;
  final int othersPending;
  final VoidCallback onSyncNow;
  final VoidCallback onReconnect;

  @override
  Widget build(BuildContext context) {
    final hm = DateFormat('dd/MM HH:mm');
    final banners = <Widget>[];

    if (state.needsReauth) {
      banners.add(_Banner(
        color: Colors.red,
        icon: Icons.lock_clock,
        text: pending > 0
            ? 'Session expirée : reconnecte-toi pour envoyer tes $pending '
                'pointage${pending > 1 ? 's' : ''}. Ils sont en sécurité sur '
                'le téléphone.'
            : 'Session expirée : reconnecte-toi.',
        action: TextButton(
          onPressed: onReconnect,
          child: const Text('Se reconnecter'),
        ),
      ));
    } else if (pending > 0) {
      final detail = switch (connection) {
        ConnectionLevel.offline => 'Pas de réseau : envoi automatique dès son retour.',
        ConnectionLevel.serverDown => 'Serveur injoignable : nouvel essai automatique.',
        _ => 'Envoi automatique en cours.',
      };
      banners.add(_Banner(
        color: Colors.orange,
        icon: Icons.cloud_upload,
        text: '$pending pointage${pending > 1 ? 's' : ''} en attente. $detail',
        action: state.running
            ? const Padding(
                padding: EdgeInsets.all(12),
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            : TextButton(onPressed: onSyncNow, child: const Text('Envoyer')),
      ));
    } else if (connection == ConnectionLevel.offline) {
      banners.add(_Banner(
        color: Colors.orange.shade800,
        icon: Icons.cloud_off,
        text: 'Pas de réseau : vous pouvez pointer quand même. Vos pointages '
            'partiront dès que le réseau revient.',
      ));
    } else if (state.lastSuccessAt != null) {
      banners.add(Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Row(
          children: [
            const Icon(Icons.cloud_done, size: 16, color: Colors.green),
            const SizedBox(width: 6),
            Text(
              'Tout est envoyé · dernière sync ${hm.format(state.lastSuccessAt!)}',
              style: TextStyle(color: Colors.grey.shade700, fontSize: 12),
            ),
          ],
        ),
      ));
    }

    final offset = state.clockOffset;
    if (offset != null && offset.abs() > AppConfig.clockSkewWarning) {
      final minutes = offset.abs().inMinutes;
      banners.add(_Banner(
        color: Colors.amber.shade800,
        icon: Icons.schedule,
        text: 'L\'heure du téléphone est décalée de '
            '${minutes >= 60 ? '${(minutes / 60).toStringAsFixed(1)} h' : '$minutes min'}. '
            'Active « Date et heure automatiques » dans les réglages.',
      ));
    }

    if (othersPending > 0) {
      banners.add(Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Text(
          '$othersPending pointage${othersPending > 1 ? 's' : ''} d\'autres '
          'agents de ce téléphone attend${othersPending > 1 ? 'ent' : ''} '
          'leur prochaine connexion.',
          style: TextStyle(color: Colors.grey.shade600, fontSize: 12),
        ),
      ));
    }

    if (banners.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final b in banners) ...[
            b,
            if (b != banners.last) const SizedBox(height: 6),
          ],
        ],
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({
    required this.color,
    required this.icon,
    required this.text,
    this.action,
  });

  final Color color;
  final IconData icon;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        border: Border.all(color: color.withValues(alpha: 0.45)),
        borderRadius: BorderRadius.circular(10),
      ),
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      child: Row(
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 13))),
          ?action,
        ],
      ),
    );
  }
}

/// Carte "Ma vacation" : où et quand l'agent est attendu aujourd'hui,
/// lue dans le cache local avec la date de sa dernière mise à jour.
class _TodayCard extends StatelessWidget {
  const _TodayCard({
    required this.shifts,
    required this.fetchedAt,
    required this.online,
    required this.onRefresh,
  });

  final List<MyShift> shifts;
  final DateTime? fetchedAt;
  final bool online;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    final hm = DateFormat('HH:mm');
    final stamp = DateFormat('dd/MM HH:mm');
    final theme = Theme.of(context);
    final stale = fetchedAt == null ||
        DateTime.now().difference(fetchedAt!) > const Duration(hours: 12);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Aujourd\'hui',
                      style: theme.textTheme.labelMedium
                          ?.copyWith(color: Colors.grey.shade600),
                    ),
                    const SizedBox(height: 4),
                    if (fetchedAt == null)
                      Text(
                        'Planning pas encore téléchargé — il le sera dès '
                        'que le réseau sera disponible.',
                        style: theme.textTheme.bodyMedium,
                      )
                    else if (shifts.isEmpty)
                      Text(
                        'Aucune vacation planifiée pour vous.',
                        style: theme.textTheme.bodyMedium,
                      )
                    else
                      for (final s in shifts) ...[
                        Row(
                          children: [
                            Icon(
                              s.isNow ? Icons.play_circle : Icons.schedule,
                              size: 18,
                              color: s.isNow ? Colors.green : Brand.slate,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                '${s.siteName.isNotEmpty ? s.siteName : 'Site'} · '
                                '${hm.format(s.startsAt)}–${hm.format(s.endsAt)}',
                                style: const TextStyle(
                                    fontWeight: FontWeight.w600),
                              ),
                            ),
                          ],
                        ),
                        Padding(
                          padding: const EdgeInsets.only(left: 24, top: 2),
                          child: Text(
                            [
                              if (s.postName.isNotEmpty) s.postName,
                              if (s.role == 'remplacant') 'remplacement',
                              if (s.role == 'renfort') 'renfort',
                              if (s.isNow) 'en cours',
                            ].join(' · '),
                            style: TextStyle(
                                color: Colors.grey.shade600, fontSize: 12),
                          ),
                        ),
                        if (s != shifts.last) const SizedBox(height: 8),
                      ],
                    if (fetchedAt != null && (stale || !online)) ...[
                      const SizedBox(height: 6),
                      Text(
                        'Planning du ${stamp.format(fetchedAt!)}',
                        style: TextStyle(
                          color: stale
                              ? Colors.orange.shade800
                              : Colors.grey.shade600,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Actualiser',
                icon: const Icon(Icons.refresh, size: 20),
                onPressed: onRefresh,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Ronde, Signaler : à côté du pointage, sans lui prendre la vedette.
class _ToolButton extends StatelessWidget {
  const _ToolButton({
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      onPressed: onPressed,
      icon: Icon(icon),
      label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      style: OutlinedButton.styleFrom(
        backgroundColor: Colors.white,
        minimumSize: const Size.fromHeight(50),
        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
    );
  }
}

class _PunchButton extends StatelessWidget {
  const _PunchButton({
    required this.label,
    required this.icon,
    required this.color,
    required this.primary,
    required this.busy,
    required this.onPressed,
  });

  final String label;
  final IconData icon;
  final Color color;

  /// Action attendue (plein) ou action secondaire (contour) : l'agent hors
  /// poste voit ARRIVÉE en plein, l'agent en poste voit DÉPART en plein.
  final bool primary;
  final bool busy;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    const padding = EdgeInsets.symmetric(vertical: 24);
    const textStyle = TextStyle(fontSize: 17, fontWeight: FontWeight.w700, letterSpacing: 0.6);
    final leading = busy
        ? SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: primary ? Colors.white : color,
            ),
          )
        : Icon(icon);
    if (!primary) {
      return OutlinedButton.icon(
        onPressed: busy ? null : onPressed,
        icon: leading,
        label: Text(label),
        style: OutlinedButton.styleFrom(
          foregroundColor: color,
          disabledForegroundColor: color.withValues(alpha: 0.5),
          side: BorderSide(color: color.withValues(alpha: 0.55), width: 1.5),
          padding: padding,
          textStyle: textStyle,
        ),
      );
    }
    return FilledButton.icon(
      onPressed: busy ? null : onPressed,
      icon: leading,
      label: Text(label),
      style: FilledButton.styleFrom(
        backgroundColor: color,
        foregroundColor: Colors.white,
        disabledBackgroundColor: color.withValues(alpha: 0.45),
        disabledForegroundColor: Colors.white,
        padding: padding,
        textStyle: textStyle,
      ),
    );
  }
}

class _PunchTile extends StatelessWidget {
  const _PunchTile({required this.punch, required this.onTap});

  final Punch punch;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isIn = punch.type == 'in';
    final time = DateFormat('dd/MM HH:mm').format(punch.punchedAt);

    final String where;
    if (punch.inZone != null && punch.siteName != null) {
      where = punch.inZone!
          ? punch.siteName!
          : '${punch.siteName} · hors zone (${formatDistance(punch.distanceM)})';
    } else {
      where = '${punch.lat.toStringAsFixed(5)}, ${punch.lng.toStringAsFixed(5)}'
          '${punch.accuracy != null ? ' (±${punch.accuracy!.round()} m)' : ''}';
    }

    final Widget trailing;
    if (punch.synced) {
      trailing = const Icon(Icons.cloud_done, color: Colors.green, size: 20);
    } else if (punch.rejected) {
      trailing = const Icon(Icons.error, color: Colors.red, size: 20);
    } else {
      trailing = Tooltip(
        message: punch.lastError ?? 'En attente de synchronisation',
        child: const Icon(Icons.cloud_queue, color: Colors.orange, size: 20),
      );
    }

    return ListTile(
      dense: true,
      onTap: punch.rejected ? onTap : null,
      leading: Icon(
        isIn ? Icons.login : Icons.logout,
        color: isIn ? Colors.green : Colors.redAccent,
      ),
      title: Text('${isIn ? 'Arrivée' : 'Départ'} — $time'),
      subtitle: Text(
        punch.rejected
            ? 'Refusé : ${punch.lastError ?? 'motif inconnu'} — toucher pour détails'
            : where,
        style: punch.rejected ? const TextStyle(color: Colors.red) : null,
      ),
      trailing: trailing,
    );
  }
}

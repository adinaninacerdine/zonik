import 'dart:async';
import 'dart:typed_data';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import '../../core/api_client.dart';
import '../../core/config.dart';
import '../../providers.dart';
import '../attendance/connection_status.dart';
import '../incidents/incident_models.dart';
import '../incidents/incident_repository.dart';
import '../rounds/round_providers.dart';
import '../supervisor/supervisor_controller.dart';
import 'kiosk_models.dart';
import 'kiosk_repository.dart';

final kioskRepositoryProvider = Provider<KioskRepository>((ref) {
  return KioskRepository(
    db: ref.watch(databaseProvider),
    api: ref.watch(apiClientProvider),
    storage: ref.watch(secureStorageProvider),
    rounds: ref.watch(roundRepositoryProvider),
    incidents: ref.watch(incidentRepositoryProvider),
  );
});

class KioskState {
  const KioskState({
    required this.config,
    required this.roster,
    this.pending = 0,
    this.sending = false,
    this.lastContact,
    this.problem,
    this.revoked = false,
  });

  final KioskConfig config;
  final KioskRoster roster;

  /// Pointages, visages et signalements pas encore envoyés.
  final int pending;
  final bool sending;

  /// Dernier échange réussi avec le serveur depuis l'ouverture de l'app.
  final DateTime? lastContact;

  /// Dernier échec d'envoi, effacé au succès suivant.
  final String? problem;

  /// Désactivé par le bureau : plus rien ne part d'ici.
  final bool revoked;

  KioskState copyWith({
    KioskConfig? config,
    KioskRoster? roster,
    int? pending,
    bool? sending,
    DateTime? lastContact,
    String? problem,
    bool clearProblem = false,
    bool? revoked,
  }) =>
      KioskState(
        config: config ?? this.config,
        roster: roster ?? this.roster,
        pending: pending ?? this.pending,
        sending: sending ?? this.sending,
        lastContact: lastContact ?? this.lastContact,
        problem: clearProblem ? null : problem ?? this.problem,
        revoked: revoked ?? this.revoked,
      );
}

/// Téléphone de site : null si l'appareil est un téléphone ordinaire.
///
/// Aucun besoin d'une connexion permanente : il travaille avec ce qu'il a, et
/// parle au serveur après un pointage, au retour du réseau, sinon toutes les
/// deux minutes s'il reste quelque chose à envoyer.
class KioskController extends AsyncNotifier<KioskState?> {
  Timer? _timer;
  StreamSubscription<List<ConnectivityResult>>? _network;
  DateTime? _refreshedAt;
  Future<String?>? _running;
  bool _again = false;

  /// Dernière position relevée : six agents à la suite n'attendent pas six fois
  /// le GPS.
  Position? _fix;
  DateTime? _fixAt;
  static const _fixFresh = Duration(minutes: 3);

  KioskRepository get _repo => ref.read(kioskRepositoryProvider);

  @override
  Future<KioskState?> build() async {
    ref.onDispose(_stop);
    final repo = ref.watch(kioskRepositoryProvider);
    final config = await repo.loadConfig();
    if (config == null) return null;
    final state = KioskState(
      config: config,
      roster: await repo.loadRoster(config),
      pending: await repo.pendingCount(config),
    );
    _start();
    return state;
  }

  void _start() {
    _stop();
    _timer = Timer.periodic(AppConfig.syncInterval, (_) => unawaited(kick()));
    _network = Connectivity().onConnectivityChanged.listen((results) {
      if (results.any((r) => r != ConnectivityResult.none)) unawaited(kick());
    });
    // Juste après : pendant build(), l'état n'est pas encore posé.
    Timer(const Duration(milliseconds: 300), () => unawaited(kick(force: true)));
  }

  void _stop() {
    _timer?.cancel();
    _network?.cancel();
    _timer = null;
    _network = null;
  }

  void _set(KioskState Function(KioskState) change) {
    final current = state.value;
    if (current != null) state = AsyncData(change(current));
  }

  // -------------------------------------------------------------------------
  // Mise en service, mise hors service
  // -------------------------------------------------------------------------

  /// Fait de ce téléphone celui du site [siteId], puis ferme la session du
  /// superviseur : les agents n'y ont pas accès.
  Future<void> activate(String siteId) async {
    final repo = _repo;
    var config = await ref.read(supervisorRepositoryProvider).withToken(
        (token) => repo.activate(token: token, siteId: siteId));
    var roster = KioskRoster.empty;
    // La liste des agents tout de suite, tant que le superviseur a du réseau.
    try {
      final fresh = await repo.refresh(config, '');
      config = fresh.config;
      roster = fresh.roster;
      _refreshedAt = DateTime.now();
    } on ApiException {
      // Elle arrivera au prochain contact.
    }
    state = AsyncData(KioskState(
      config: config,
      roster: roster,
      pending: await repo.pendingCount(config),
      lastContact: DateTime.now(),
    ));
    _start();
    await ref.read(supervisorAuthProvider.notifier).logout();
  }

  Future<void> deactivate(
      {required String email, required String password}) async {
    final current = state.value;
    if (current == null) return;
    await _repo.deactivate(current.config, email: email, password: password);
    _stop();
    state = const AsyncData(null);
  }

  /// Le bureau a désactivé le téléphone : retour à l'écran de connexion.
  Future<void> leave() async {
    await _repo.forget();
    _stop();
    state = const AsyncData(null);
  }

  // -------------------------------------------------------------------------
  // Pointer
  // -------------------------------------------------------------------------

  /// Position du téléphone, au mieux. Une position de moins de trois minutes
  /// est réutilisée : le téléphone ne quitte pas le poste entre deux agents.
  Future<Position?> position() async {
    final at = _fixAt;
    if (_fix != null && at != null && DateTime.now().difference(at) < _fixFresh) {
      return _fix;
    }
    final fix = await ref.read(roundRepositoryProvider).bestEffortPosition();
    if (fix != null &&
        DateTime.now().difference(fix.timestamp).abs() < _fixFresh) {
      _fix = fix;
      _fixAt = DateTime.now();
    }
    return fix;
  }

  Future<DateTime> punch({
    required KioskIdentity identity,
    required String type,
    required Position? position,
  }) async {
    final current = state.value;
    if (current == null) throw StateError('Téléphone de site inactif');
    final at = await _repo.punch(
      config: current.config,
      identity: identity,
      type: type,
      position: position,
    );
    _set((s) => s.copyWith(
          pending: s.pending + 1,
          roster: s.roster.copyWith(last: {
            ...s.roster.last,
            identity.agent.id: LastPunch(type: type, at: at),
          }),
        ));
    unawaited(kick());
    return at;
  }

  /// Retient le visage de l'agent : reconnu dès la prochaine fois, même sans
  /// réseau.
  Future<void> saveFace(KioskIdentity identity) async {
    final current = state.value;
    if (current == null || identity.samples.isEmpty || identity.photo == null) {
      return;
    }
    final Float32List face =
        await _repo.saveFace(config: current.config, identity: identity);
    final pending = await _repo.pendingCount(current.config);
    _set((s) => s.copyWith(
          pending: pending,
          roster: s.roster.copyWith(agents: [
            for (final a in s.roster.agents)
              a.id == identity.agent.id ? a.withFace(face) : a,
          ]),
        ));
    unawaited(kick());
  }

  /// Garde un signalement sur le téléphone.
  Future<void> report({
    required IncidentKind kind,
    String? employeeId,
    Uint8List? photo,
    Position? position,
  }) async {
    final current = state.value;
    if (current == null) throw StateError('Téléphone de site inactif');
    await _repo.incidents.record(
      scope: IncidentRepository.siteScope(current.config.tenantSlug),
      kind: kind,
      employeeId: employeeId,
      photo: photo,
      position: position,
    );
    _set((s) => s.copyWith(pending: s.pending + 1));
  }

  /// L'envoie tout de suite, sans attendre les pointages. Null si c'est parti.
  Future<String?> sendReports() async {
    final current = state.value;
    if (current == null) return 'Téléphone de site inactif';
    String? problem;
    try {
      problem = await _repo.sendIncidents(current.config);
    } on KioskRevoked {
      _set((s) => s.copyWith(revoked: true));
      problem = 'Ce téléphone a été désactivé par le bureau.';
    }
    final pending = await _repo.pendingCount(current.config);
    _set((s) => s.copyWith(pending: pending));
    return problem;
  }

  // -------------------------------------------------------------------------
  // Parler au serveur
  // -------------------------------------------------------------------------

  /// Envoie ce qui attend et rafraîchit la liste des agents (toutes les 30 min,
  /// ou tout de suite avec [force]). Ne lève jamais d'exception. Rend un
  /// message si quelque chose n'est pas parti.
  Future<String?> kick({bool force = false}) {
    final running = _running;
    if (running != null) {
      _again = true;
      return running;
    }
    return _running = _exchange(force).whenComplete(() {
      _running = null;
      if (_again) {
        _again = false;
        unawaited(kick());
      }
    });
  }

  Future<String?> _exchange(bool force) async {
    final current = state.value;
    if (current == null || current.revoked) return null;
    final repo = _repo;
    String? problem;
    try {
      _set((s) => s.copyWith(sending: true));
      problem = await repo.sync(current.config);

      final due = repo.facesSent ||
          _refreshedAt == null ||
          DateTime.now().difference(_refreshedAt!) >
              AppConfig.contextRefreshInterval;
      if (problem == null && (force || due)) {
        final fresh = await repo.refresh(
            current.config, state.value?.roster.version ?? '');
        _refreshedAt = DateTime.now();
        repo.facesSent = false;
        _set((s) => s.copyWith(config: fresh.config, roster: fresh.roster));
      }
    } on KioskRevoked {
      _set((s) => s.copyWith(revoked: true));
      problem = 'Ce téléphone a été désactivé par le bureau.';
    } on ApiException catch (e) {
      problem = e.message;
    } catch (e) {
      problem = 'Erreur inattendue : $e';
    }
    final pending = await repo.pendingCount(current.config);
    _set((s) => s.copyWith(
          sending: false,
          pending: pending,
          problem: problem,
          clearProblem: problem == null,
          lastContact: problem == null ? DateTime.now() : null,
        ));
    return problem;
  }
}

final kioskControllerProvider =
    AsyncNotifierProvider<KioskController, KioskState?>(KioskController.new);

/// Pastille de connexion du téléphone de site.
final kioskConnectionProvider = Provider<ConnectionLevel>((ref) {
  final s = ref.watch(kioskControllerProvider).value;
  return resolveConnection(
    hasNetwork: ref.watch(networkProvider).value ?? true,
    needsReauth: s?.revoked ?? false,
    syncRunning: s?.sending ?? false,
    hasSyncError: s?.problem != null,
    pending: s?.pending ?? 0,
  );
});

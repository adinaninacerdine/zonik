import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import '../../providers.dart';
import '../incidents/incident_models.dart';
import 'live_status.dart';
import 'supervisor_models.dart';
import 'supervisor_repository.dart';

final supervisorRepositoryProvider = Provider<SupervisorRepository>((ref) {
  return SupervisorRepository(
    api: ref.watch(apiClientProvider),
    storage: ref.watch(secureStorageProvider),
  );
});

/// Session superviseur : null hors connexion.
class SupervisorAuthController extends AsyncNotifier<SupervisorSession?> {
  @override
  Future<SupervisorSession?> build() {
    return ref.watch(supervisorRepositoryProvider).loadSession();
  }

  Future<void> login({required String email, required String password}) async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(() {
      return ref
          .read(supervisorRepositoryProvider)
          .login(email.trim().toLowerCase(), password);
    });
  }

  Future<void> logout() async {
    await ref.read(supervisorRepositoryProvider).logout();
    state = const AsyncData(null);
  }
}

final supervisorAuthProvider =
    AsyncNotifierProvider<SupervisorAuthController, SupervisorSession?>(
  SupervisorAuthController.new,
);

/// État de la carte : dernières données connues, erreur éventuelle de la
/// dernière actualisation (les données précédentes restent affichées).
class LiveState {
  const LiveState({
    this.data,
    this.error,
    this.refreshing = false,
    this.lastUpdated,
  });

  final LiveData? data;
  final String? error;
  final bool refreshing;
  final DateTime? lastUpdated;
}

/// Actualisation automatique toutes les 30 s tant que l'espace superviseur
/// est affiché.
class LiveController extends Notifier<LiveState> {
  static const refreshEvery = Duration(seconds: 30);

  Timer? _timer;
  bool _disposed = false;
  bool _inFlight = false;

  @override
  LiveState build() {
    _disposed = false;
    _timer = Timer.periodic(refreshEvery, (_) => refresh());
    ref.onDispose(() {
      _disposed = true;
      _timer?.cancel();
    });
    // Premier chargement juste après la construction de l'état.
    Future.microtask(refresh);
    return const LiveState(refreshing: true);
  }

  Future<void> refresh() async {
    if (_inFlight || _disposed) return;
    _inFlight = true;
    final previous = state;
    state = LiveState(
      data: previous.data,
      error: previous.error,
      refreshing: true,
      lastUpdated: previous.lastUpdated,
    );
    try {
      final data = await ref.read(supervisorRepositoryProvider).fetchLive();
      if (_disposed) return;
      state = LiveState(data: data, lastUpdated: DateTime.now());
    } on ApiException catch (e) {
      if (_disposed) return;
      if (e.isUnauthorized) {
        // Token expiré ou révoqué : retour à l'écran de connexion.
        await ref.read(supervisorAuthProvider.notifier).logout();
        return;
      }
      state = LiveState(
        data: previous.data,
        error: e.message,
        lastUpdated: previous.lastUpdated,
      );
    } catch (e) {
      if (_disposed) return;
      state = LiveState(
        data: previous.data,
        error: 'Erreur inattendue : $e',
        lastUpdated: previous.lastUpdated,
      );
    } finally {
      _inFlight = false;
    }
  }
}

final liveControllerProvider =
    NotifierProvider.autoDispose<LiveController, LiveState>(LiveController.new);

/// Pointages signalés des 7 derniers jours.
final supervisorAlertsProvider =
    FutureProvider.autoDispose<List<SupAlert>>((ref) {
  return ref.watch(supervisorRepositoryProvider).fetchAlerts();
});

/// Signalements des agents à traiter. Repris à chaque actualisation de la carte
/// (toutes les 30 s), pour qu'une intrusion n'attende pas un geste.
final supervisorIncidentsProvider =
    FutureProvider.autoDispose<List<Incident>>((ref) {
  ref.watch(liveControllerProvider.select((s) => s.lastUpdated));
  return ref.watch(supervisorRepositoryProvider).fetchIncidents();
});

/// Agents et sites du compte, rechargés après chaque modification.
final agentDirectoryProvider =
    FutureProvider.autoDispose<AgentDirectory>((ref) {
  return ref.watch(supervisorRepositoryProvider).fetchDirectory();
});

/// Rondes du jour d'un site (détail du site).
final siteRoundsProvider =
    FutureProvider.autoDispose.family<SiteRoundsToday?, String>((ref, siteId) {
  return ref.watch(supervisorRepositoryProvider).fetchRoundsToday(siteId);
});

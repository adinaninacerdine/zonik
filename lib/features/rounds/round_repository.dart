import 'dart:convert';

import 'package:geolocator/geolocator.dart';
import 'package:uuid/uuid.dart';

import '../../core/api_client.dart';
import '../../core/device_clock.dart';
import '../../data/database.dart';
import '../attendance/punch_repository.dart';
import 'round_models.dart';

/// Bilan d'un envoi de scans.
class RoundSyncReport {
  const RoundSyncReport({this.sent = 0, this.rejected = 0, this.pending = 0, this.error});

  final int sent;
  final int rejected;
  final int pending;

  /// Message si l'envoi n'a pas pu se faire (hors ligne, serveur…).
  final String? error;
}

/// Rondes : cache des points de contrôle, enregistrement local des scans
/// (jamais bloqué par le réseau) et envoi par lot.
///
/// [actor] identifie l'auteur des scans sur ce téléphone et [scope] le
/// compte dont on garde le contexte en cache ; le token est fourni par
/// l'appelant (agent ou superviseur).
class RoundRepository {
  RoundRepository({required this.db, required this.api});

  static const _kContextPrefix = 'roundsContext:';
  static const _batchSize = 50;
  static const _positionTimeout = Duration(seconds: 12);

  final AppDatabase db;
  final ApiClient api;
  final _uuid = const Uuid();

  /// Points de contrôle reçus par une autre voie (téléphone de site : ils
  /// arrivent avec la liste des agents).
  Future<void> storeContext(String scope, Map<String, dynamic> json) =>
      db.setMeta(
        '$_kContextPrefix$scope',
        jsonEncode({...json, '_fetchedAt': DateTime.now().toIso8601String()}),
      );

  Future<RoundsContext?> cachedContext(String scope) async {
    final raw = await db.getMeta('$_kContextPrefix$scope');
    if (raw == null) return null;
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      return RoundsContext.fromJson(
        json,
        fetchedAt: DateTime.tryParse(json['_fetchedAt']?.toString() ?? ''),
      );
    } catch (_) {
      return null;
    }
  }

  /// Télécharge les points de contrôle et remplace le cache. Lève
  /// [ApiException] si le serveur est injoignable ou refuse.
  Future<RoundsContext> refreshContext({
    required String scope,
    required String token,
  }) async {
    final res = await api.send('GET', '/api/rounds/mobile', bearer: token);
    final now = DateTime.now();
    final json = Map<String, dynamic>.from(res.json)
      ..['_fetchedAt'] = now.toIso8601String();
    await db.setMeta('$_kContextPrefix$scope', jsonEncode(json));
    return RoundsContext.fromJson(json, fetchedAt: now);
  }

  /// Position du téléphone, au mieux : null si le GPS est coupé, refusé ou
  /// sans signal. Le scan part quand même (le serveur le signalera).
  Future<Position?> bestEffortPosition() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return null;
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        return null;
      }
      try {
        return await Geolocator.getCurrentPosition(
          locationSettings: LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: _positionTimeout,
          ),
        );
      } on Exception {
        return await Geolocator.getLastKnownPosition();
      }
    } catch (_) {
      return null;
    }
  }

  /// Enregistre un scan sur le téléphone. [match] est null si ce téléphone
  /// ne connaît pas (encore) ce point : le serveur tranchera à l'envoi.
  Future<LocalScan> record({
    required String actor,
    required String code,
    RoundMatch? match,
    Position? position,
  }) async {
    final clock = await DeviceClock.sample();
    final offset =
        int.tryParse(await db.getMeta(PunchRepository.kServerOffsetMs) ?? '');
    final clientUuid = _uuid.v4();
    final row = <String, Object?>{
      'client_uuid': clientUuid,
      'actor': actor,
      'code': code,
      'checkpoint_id': match?.checkpoint.id,
      'checkpoint_name': match?.checkpoint.name,
      'site_id': match?.site.siteId,
      'site_name': match?.site.siteName,
      'scanned_at': clock.wallClock.millisecondsSinceEpoch,
      'lat': position?.latitude,
      'lng': position?.longitude,
      'accuracy': position?.accuracy,
      'fix_at': position?.timestamp.millisecondsSinceEpoch,
      'is_mocked': position == null ? null : (position.isMocked ? 1 : 0),
      'elapsed_ms': clock.elapsedMs,
      'boot_count': clock.bootCount,
      'clock_offset_ms': offset,
    };
    await db.insertRoundScan(row);
    return LocalScan.fromRow({...row, 'status': 'pending', 'flagged': 0});
  }

  /// Scans des dernières [window] heures de [actor], du plus récent au plus ancien.
  Future<List<LocalScan>> recent(
    String actor, {
    Duration window = const Duration(hours: 24),
  }) async {
    final since = DateTime.now().subtract(window).millisecondsSinceEpoch;
    final rows = await db.roundScans(actor, sinceMs: since);
    return rows.map(LocalScan.fromRow).toList();
  }

  Future<int> pendingCount(String actor) async =>
      (await db.roundScans(actor, status: 'pending')).length;

  /// Envoie les scans en attente de [actor]. Ne lève pas d'exception pour une
  /// panne réseau ou serveur : le bilan porte le message, les scans restent
  /// en attente. Une session refusée (401/403) remonte à l'appelant.
  ///
  /// Téléphone de site : [path] et [extra] désignent la route de l'appareil et
  /// l'agent qui fait la ronde.
  Future<RoundSyncReport> sync({
    required String actor,
    required String token,
    String path = '/api/rounds/scans/sync',
    Map<String, dynamic> extra = const {},
  }) async {
    var sent = 0;
    var rejected = 0;
    // Les plus anciens d'abord, par lots.
    final all = (await db.roundScans(actor, status: 'pending', limit: 500))
        .reversed
        .toList();
    for (var i = 0; i < all.length; i += _batchSize) {
      final batch = all.sublist(
          i, i + _batchSize > all.length ? all.length : i + _batchSize);
      final clock = await DeviceClock.sample();
      final Map<String, dynamic> response;
      try {
        final res = await api.send(
          'POST',
          path,
          body: {
            ...extra,
            'scans': [for (final row in batch) _toJson(row, clock)],
          },
          bearer: token,
          timeout: const Duration(seconds: 30),
        );
        response = res.json;
      } on ApiException catch (e) {
        if (e.isUnauthorized || e.isForbidden) rethrow;
        return RoundSyncReport(
          sent: sent,
          rejected: rejected,
          pending: all.length - sent - rejected,
          error: e.message,
        );
      }

      final results = response['results'];
      if (results is! List) continue;
      for (final r in results) {
        if (r is! Map) continue;
        final uuid = r['clientUuid']?.toString();
        if (uuid == null) continue;
        final status = r['status']?.toString();
        if (status == 'accepted' || status == 'duplicate') {
          sent++;
          await db.updateRoundScan(
            uuid,
            status: 'sent',
            flagged: r['flagged'] == true,
            reason: _anomalyText(r['anomalies']),
            checkpointName: r['checkpointName']?.toString(),
          );
        } else if (status == 'rejected') {
          rejected++;
          await db.updateRoundScan(
            uuid,
            status: 'rejected',
            reason: r['reason']?.toString() ?? 'Refusé par le serveur',
          );
        } else {
          await db.updateRoundScan(uuid, status: 'pending');
        }
      }
    }
    // Les scans traités depuis plus de 7 jours ne servent plus à l'écran.
    await db.pruneRoundScans(DateTime.now()
        .subtract(const Duration(days: 7))
        .millisecondsSinceEpoch);
    return RoundSyncReport(
      sent: sent,
      rejected: rejected,
      pending: all.length - sent - rejected,
    );
  }

  static const _anomalyLabels = {
    'out_of_zone': 'hors de la zone du site',
    'no_position': 'sans position GPS',
    'mock_location': 'GPS simulé',
    'stale_fix': 'position périmée',
    'clock_skew': 'horloge du téléphone décalée',
    'future_time': 'heure dans le futur',
  };

  static String? _anomalyText(Object? anomalies) {
    if (anomalies is! List) return null;
    final labels = [
      for (final a in anomalies)
        if (_anomalyLabels[a] != null) _anomalyLabels[a]!,
    ];
    return labels.isEmpty ? null : labels.join(', ');
  }

  static int? _asInt(Object? v) => v is num ? v.toInt() : null;
  static double? _asDouble(Object? v) => v is num ? v.toDouble() : null;

  Map<String, dynamic> _toJson(Map<String, Object?> row, ClockSample sent) {
    final lat = _asDouble(row['lat']);
    final lng = _asDouble(row['lng']);
    final accuracy = _asDouble(row['accuracy']);
    final elapsed = _asInt(row['elapsed_ms']);
    final boot = _asInt(row['boot_count']);
    final offset = _asInt(row['clock_offset_ms']);
    final fixAt = _asInt(row['fix_at']);
    final mocked = _asInt(row['is_mocked']);
    return {
      'clientUuid': row['client_uuid'],
      'code': '$kQrPrefix${row['code']}',
      'scannedAt': DateTime.fromMillisecondsSinceEpoch(_asInt(row['scanned_at']) ?? 0)
          .toUtc()
          .toIso8601String(),
      'payload': {
        if (lat != null && lng != null) 'lat': lat,
        if (lat != null && lng != null) 'lng': lng,
        if (accuracy != null) 'accuracy': accuracy,
        'device': {
          if (elapsed != null) 'elapsedMs': elapsed,
          if (boot != null) 'bootCount': boot,
          if (offset != null) 'clockOffsetMs': offset,
          'sentAt': sent.wallClock.toUtc().toIso8601String(),
          if (sent.elapsedMs != null) 'sentElapsedMs': sent.elapsedMs,
          if (sent.bootCount != null) 'sentBootCount': sent.bootCount,
          if (sent.autoTime != null) 'autoTime': sent.autoTime,
          'attempt': (_asInt(row['attempts']) ?? 0) + 1,
        },
        'gps': {
          if (fixAt != null)
            'fixAt': DateTime.fromMillisecondsSinceEpoch(fixAt)
                .toUtc()
                .toIso8601String(),
          if (mocked != null) 'isMocked': mocked == 1,
        },
      },
    };
  }
}

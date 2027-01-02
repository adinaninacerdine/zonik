import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:geolocator/geolocator.dart';
import 'package:uuid/uuid.dart';

import '../../core/api_client.dart';
import '../../core/config.dart';
import '../../core/device_clock.dart';
import '../../data/database.dart';
import '../attendance/punch_repository.dart';
import '../incidents/incident_repository.dart';
import '../rounds/round_repository.dart';
import 'kiosk_models.dart';

/// Le bureau a désactivé ce téléphone (perdu, volé, remplacé).
class KioskRevoked implements Exception {
  const KioskRevoked();
}

/// Téléphone de site : réglages de l'appareil, agents du site, pointages en
/// attente et envoi.
///
/// Rien ici n'attend le réseau pour pointer. Le téléphone garde la liste des
/// agents et leurs visages dans le stockage chiffré d'Android, et la file des
/// pointages dans la base locale.
class KioskRepository {
  KioskRepository({
    required this.db,
    required this.api,
    required this.storage,
    required this.rounds,
    required this.incidents,
  });

  static const _kConfig = 'kioskConfig';
  static const _kRoster = 'kioskRoster';
  static const _kLast = 'kioskLast';
  static const _actorPrefix = 'site:';
  static const _maxPhotoBytes = 200000;

  final AppDatabase db;
  final ApiClient api;
  final FlutterSecureStorage storage;
  final RoundRepository rounds;
  final IncidentRepository incidents;
  final _uuid = const Uuid();

  /// Des visages viennent d'arriver au bureau : la liste des agents est à
  /// reprendre au serveur.
  bool facesSent = false;

  // -------------------------------------------------------------------------
  // Réglages
  // -------------------------------------------------------------------------

  Future<KioskConfig?> loadConfig() async {
    final raw = await storage.read(key: _kConfig);
    if (raw == null) return null;
    try {
      return KioskConfig.fromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveConfig(KioskConfig config) =>
      storage.write(key: _kConfig, value: jsonEncode(config.toJson()));

  /// Fait de ce téléphone celui du site. [token] : superviseur connecté.
  Future<KioskConfig> activate({
    required String token,
    required String siteId,
  }) async {
    final res = await api.send('POST', '/api/site-devices',
        body: {'siteId': siteId}, bearer: token);
    final json = res.json;
    final config = KioskConfig.fromJson({
      'deviceId': json['id'],
      'deviceName': json['name'],
      'siteName': json['site_name'],
      'tenantSlug': json['tenant_slug'],
      'token': json['token'],
    });
    if (config == null) {
      throw ApiException(null, 'Réponse du serveur invalide.');
    }
    await storage.delete(key: _kRoster);
    await storage.delete(key: _kLast);
    await _saveConfig(config);
    return config;
  }

  /// Rend le téléphone à un usage normal. Les pointages en attente restent sur
  /// l'appareil : ils partiront s'il est réactivé pour la même entreprise.
  Future<void> forget() async {
    await storage.delete(key: _kConfig);
    await storage.delete(key: _kRoster);
    await storage.delete(key: _kLast);
  }

  /// Désactivation depuis le téléphone : demande le compte d'un superviseur ou
  /// de l'administrateur, sans l'ouvrir ni le garder.
  Future<void> deactivate(
    KioskConfig config, {
    required String email,
    required String password,
  }) async {
    final json = await api.post(
      '/api/auth/admin/login',
      {'email': email.trim().toLowerCase(), 'password': password},
      authenticated: false,
    );
    final token = json['token']?.toString();
    if (token == null) {
      throw ApiException(null, 'Réponse du serveur invalide.');
    }
    try {
      await api.send('DELETE', '/api/site-devices/${config.deviceId}',
          bearer: token);
    } on ApiException catch (e) {
      if (e.statusCode == 404) {
        throw ApiException(
            404, 'Ce compte n\'est pas celui de cette entreprise.');
      }
      rethrow;
    }
    await forget();
  }

  // -------------------------------------------------------------------------
  // Agents du site
  // -------------------------------------------------------------------------

  /// Liste connue du téléphone, sans réseau, complétée par ce qui s'est fait
  /// ici depuis (pointages et visages pas encore envoyés).
  Future<KioskRoster> loadRoster(KioskConfig config) async {
    var roster = KioskRoster.empty;
    try {
      final raw = await storage.read(key: _kRoster);
      if (raw != null) {
        roster = KioskRoster.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      }
      final last = await storage.read(key: _kLast);
      if (last != null) {
        roster = roster.copyWith(last: parseLast(jsonDecode(last)));
      }
    } catch (_) {
      // Copie illisible : elle sera retéléchargée.
    }
    return _withLocal(config, roster);
  }

  Future<KioskRoster> _withLocal(KioskConfig config, KioskRoster roster) async {
    final since = DateTime.now().subtract(const Duration(hours: 36));
    final local = <String, LastPunch>{};
    for (final row in await db.recentKioskPunches(
        config.tenantSlug, since.millisecondsSinceEpoch)) {
      if (row['status'] == 'rejected') continue;
      final id = row['employee_id'] as String;
      // Du plus récent au plus ancien : le premier vu est le bon.
      local.putIfAbsent(
        id,
        () => LastPunch(
          type: row['type'] as String,
          at: DateTime.fromMillisecondsSinceEpoch(
              (row['punched_at'] as num).toInt()),
        ),
      );
    }
    final faces = <String, Float32List>{};
    for (final row in await db.kioskFaces(config.tenantSlug)) {
      final face = bytesToEmbedding(row['embedding'] as Uint8List);
      if (face != null) faces[row['employee_id'] as String] = face;
    }
    return roster.copyWith(
      last: mergeLast(roster.last, local),
      agents: faces.isEmpty
          ? null
          : [
              for (final a in roster.agents)
                faces[a.id] == null ? a : a.withFace(faces[a.id]!),
            ],
    );
  }

  /// Demande au serveur ce qui a changé. Presque rien ne circule s'il n'y a
  /// rien de neuf. Lève [ApiException] hors réseau, [KioskRevoked] si le
  /// téléphone a été désactivé.
  Future<({KioskConfig config, KioskRoster roster})> refresh(
    KioskConfig config,
    String knownVersion,
  ) async {
    final ApiResponse res;
    final sentAt = DateTime.now();
    try {
      res = await api.send(
        'GET',
        '/api/device/context?v=${Uri.encodeQueryComponent(knownVersion)}',
        bearer: config.token,
        timeout: const Duration(seconds: 60),
      );
    } on ApiException catch (e) {
      if (e.isUnauthorized) throw const KioskRevoked();
      rethrow;
    }
    await _noteServerTime(res.serverDate, sentAt, DateTime.now());
    final json = res.json;
    await storage.write(key: _kLast, value: jsonEncode(json['last'] ?? const []));

    var next = config;
    if (json['unchanged'] != true) {
      final tenant = json['tenant'];
      final device = json['device'];
      final site = json['site'];
      next = config.copyWith(
        tenantSlug: tenant is Map ? tenant['slug']?.toString() : null,
        deviceName: device is Map ? device['name']?.toString() : null,
        siteName: site is Map ? site['name']?.toString() : null,
      );
      await _saveConfig(next);
      await storage.write(
          key: _kRoster, value: jsonEncode({...json}..remove('last')));
      final r = json['rounds'];
      await rounds.storeContext(
        roundScope(next),
        r is Map ? Map<String, dynamic>.from(r) : const {'sites': <Object>[]},
      );
    }
    return (config: next, roster: await loadRoster(next));
  }

  // -------------------------------------------------------------------------
  // Pointer
  // -------------------------------------------------------------------------

  /// Écrit le pointage sur le téléphone. Ne lève jamais d'erreur réseau.
  Future<DateTime> punch({
    required KioskConfig config,
    required KioskIdentity identity,
    required String type,
    Position? position,
  }) async {
    final clock = await DeviceClock.sample();
    final offset =
        int.tryParse(await db.getMeta(PunchRepository.kServerOffsetMs) ?? '');
    final match = identity.match;
    await db.insertKioskPunch({
      'client_uuid': _uuid.v4(),
      'tenant_slug': config.tenantSlug,
      'employee_id': identity.agent.id,
      'agent_name': identity.agent.name,
      'type': type,
      'identity': identity.proven ? 'face' : 'name',
      'punched_at': clock.wallClock.millisecondsSinceEpoch,
      'lat': position?.latitude,
      'lng': position?.longitude,
      'accuracy': position?.accuracy,
      'fix_at': position?.timestamp.millisecondsSinceEpoch,
      'is_mocked': position == null ? null : (position.isMocked ? 1 : 0),
      'elapsed_ms': clock.elapsedMs,
      'boot_count': clock.bootCount,
      'clock_offset_ms': offset,
      'face_score': identity.score,
      'face_match': match == null ? null : (match ? 1 : 0),
      // ~15 Ko en temps normal. Trop lourde, elle ferait refuser le pointage.
      'photo': (identity.photo?.length ?? 0) > _maxPhotoBytes
          ? null
          : identity.photo,
    });
    return clock.wallClock;
  }

  /// Visage d'un agent sans smartphone, pris au passage : le téléphone le
  /// reconnaît tout de suite, le bureau le valide ensuite.
  Future<Float32List> saveFace({
    required KioskConfig config,
    required KioskIdentity identity,
  }) async {
    final face = meanEmbedding(identity.samples);
    await db.putKioskFace({
      'employee_id': identity.agent.id,
      'tenant_slug': config.tenantSlug,
      'embedding': Uint8List.fromList(face.buffer.asUint8List()),
      'photo': identity.photo,
      'created_at': DateTime.now().millisecondsSinceEpoch,
    });
    return face;
  }

  // -------------------------------------------------------------------------
  // Envoyer
  // -------------------------------------------------------------------------

  String roundScope(KioskConfig config) => '$_actorPrefix${config.deviceId}';

  String roundActor(KioskConfig config, KioskAgent agent) =>
      '$_actorPrefix${config.tenantSlug}/${agent.id}';

  Future<int> pendingCount(KioskConfig config) async =>
      await db.pendingKioskCount(config.tenantSlug) +
      await incidents
          .pendingCount(IncidentRepository.siteScope(config.tenantSlug));

  /// Envoie les signalements, et eux seuls : ils n'attendent pas les pointages.
  Future<String?> sendIncidents(KioskConfig config) async {
    try {
      return await incidents.sync(
        scope: IncidentRepository.siteScope(config.tenantSlug),
        token: config.token,
        path: '/api/device/incidents/sync',
      );
    } on ApiException catch (e) {
      if (e.isUnauthorized) throw const KioskRevoked();
      return e.message;
    }
  }

  /// Envoie tout ce qui attend : visages, pointages, passages de ronde. Rend
  /// null si tout est parti, sinon la raison (réseau, serveur). Rien n'est
  /// perdu : ce qui reste repartira.
  Future<String?> sync(KioskConfig config) async {
    try {
      final problem = await sendIncidents(config);
      await _sendFaces(config);
      await _sendPunches(config);
      return await _sendRounds(config) ?? problem;
    } on ApiException catch (e) {
      if (e.isUnauthorized) throw const KioskRevoked();
      return e.message;
    }
  }

  Future<void> _sendFaces(KioskConfig config) async {
    for (final row in await db.kioskFaces(config.tenantSlug)) {
      final id = row['employee_id'] as String;
      final face = bytesToEmbedding(row['embedding'] as Uint8List);
      try {
        await api.send(
          'POST',
          '/api/device/face/enroll',
          body: {
            'employeeId': id,
            'embedding': face?.toList() ?? const <double>[],
            'photo': base64Encode(row['photo'] as Uint8List),
          },
          bearer: config.token,
          timeout: const Duration(seconds: 40),
        );
      } on ApiException catch (e) {
        // Refus définitif (déjà un visage validé, agent parti…) : on n'insiste
        // pas. Le reste attend le prochain envoi.
        final refused = e.fromApi &&
            const {400, 403, 404, 409}.contains(e.statusCode);
        if (!refused) rethrow;
      }
      await db.deleteKioskFace(id);
      facesSent = true;
    }
  }

  Future<void> _sendPunches(KioskConfig config) async {
    while (true) {
      final pending = await db.pendingKioskPunches(config.tenantSlug,
          limit: AppConfig.syncBatchMaxItems);
      if (pending.isEmpty) break;
      // Chaque lot doit régler au moins un pointage, sinon on tournerait en rond.
      if (!await _sendBatch(config, pending)) break;
    }
    await db.pruneKioskPunches(DateTime.now()
        .subtract(AppConfig.punchRetention)
        .millisecondsSinceEpoch);
  }

  /// Vrai si au moins un pointage du lot est réglé (accepté ou refusé).
  Future<bool> _sendBatch(
      KioskConfig config, List<Map<String, Object?>> batch) async {
    final clock = await DeviceClock.sample();
    final sentAt = DateTime.now();
    final photos = batch.where((r) => r['photo'] != null).length;
    final ApiResponse res;
    try {
      res = await api.send(
        'POST',
        '/api/device/punches/sync',
        body: {
          'punches': [for (final row in batch) kioskPunchJson(row, clock)],
        },
        bearer: config.token,
        timeout:
            AppConfig.syncBaseTimeout + AppConfig.syncTimeoutPerPhoto * photos,
      );
    } on ApiException catch (e) {
      if (!e.isPermanent) rethrow;
      // Lot refusé en bloc : un par un, pour n'écarter que le fautif.
      if (batch.length > 1) {
        var settled = false;
        for (final row in batch) {
          if (await _sendBatch(config, [row])) settled = true;
        }
        return settled;
      }
      final row = batch.single;
      final id = row['client_uuid'] as String;
      if (e.statusCode == 413 && row['photo'] != null) {
        // Mieux vaut un pointage sans photo qu'un pointage perdu.
        await db.updateKioskPunch(id, status: 'pending', dropPhoto: true);
        return _sendBatch(config, [
          {...row, 'photo': null},
        ]);
      }
      await db.updateKioskPunch(id, status: 'rejected', reason: e.message);
      return true;
    }
    await _noteServerTime(res.serverDate, sentAt, DateTime.now());

    var settled = false;
    final results = res.json['results'];
    if (results is! List) return false;
    for (final r in results) {
      if (r is! Map) continue;
      final id = r['clientUuid']?.toString();
      if (id == null) continue;
      switch (r['status']) {
        case 'accepted' || 'duplicate':
          await db.updateKioskPunch(id, status: 'sent');
          settled = true;
        case 'rejected':
          await db.updateKioskPunch(id,
              status: 'rejected', reason: r['reason']?.toString());
          settled = true;
        default:
          await db.updateKioskPunch(id,
              status: 'pending', reason: r['reason']?.toString());
      }
    }
    return settled;
  }

  Future<String?> _sendRounds(KioskConfig config) async {
    final prefix = '$_actorPrefix${config.tenantSlug}/';
    String? problem;
    for (final actor in await db.pendingRoundActors(prefix)) {
      final report = await rounds.sync(
        actor: actor,
        token: config.token,
        path: '/api/device/rounds/sync',
        extra: {'employeeId': actor.substring(prefix.length)},
      );
      problem ??= report.error;
    }
    return problem;
  }

  Future<void> _noteServerTime(
      DateTime? serverDate, DateTime sentAt, DateTime receivedAt) async {
    if (serverDate == null) return;
    final middle = sentAt.add(receivedAt.difference(sentAt) ~/ 2);
    await db.setMeta(
      PunchRepository.kServerOffsetMs,
      serverDate.difference(middle).inMilliseconds.toString(),
    );
  }
}

/// Corps d'un pointage de téléphone de site : celui d'un pointage ordinaire,
/// plus l'agent et la façon dont il a été reconnu.
Map<String, dynamic> kioskPunchJson(Map<String, Object?> row, ClockSample sent) {
  int? asInt(String k) => (row[k] as num?)?.toInt();
  double? asDouble(String k) => (row[k] as num?)?.toDouble();
  String iso(int ms) =>
      DateTime.fromMillisecondsSinceEpoch(ms).toUtc().toIso8601String();
  final lat = asDouble('lat');
  final lng = asDouble('lng');
  final fixAt = asInt('fix_at');
  final mocked = asInt('is_mocked');
  final match = asInt('face_match');
  final photo = row['photo'];
  return {
    'clientUuid': row['client_uuid'],
    'employeeId': row['employee_id'],
    'identity': row['identity'],
    'type': row['type'],
    'method': 'gps',
    'punchedAt': iso(asInt('punched_at') ?? 0),
    'payload': {
      if (lat != null && lng != null) ...{'lat': lat, 'lng': lng},
      'accuracy': ?asDouble('accuracy'),
      'faceScore': ?asDouble('face_score'),
      if (match != null) 'faceMatch': match == 1,
      if (photo is Uint8List) 'photo': base64Encode(photo),
      'device': {
        'elapsedMs': ?asInt('elapsed_ms'),
        'bootCount': ?asInt('boot_count'),
        'clockOffsetMs': ?asInt('clock_offset_ms'),
        'sentAt': sent.wallClock.toUtc().toIso8601String(),
        'sentElapsedMs': ?sent.elapsedMs,
        'sentBootCount': ?sent.bootCount,
        'autoTime': ?sent.autoTime,
        'attempt': (asInt('attempts') ?? 0) + 1,
      },
      'gps': {
        if (fixAt != null) 'fixAt': iso(fixAt),
        if (mocked != null) 'isMocked': mocked == 1,
      },
    },
  };
}

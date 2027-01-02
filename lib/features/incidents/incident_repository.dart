import 'dart:typed_data';

import 'package:geolocator/geolocator.dart';
import 'package:uuid/uuid.dart';

import '../../core/api_client.dart';
import '../../core/device_clock.dart';
import '../../data/database.dart';
import '../attendance/punch_repository.dart';
import 'incident_models.dart';

/// Signalements : gardés sur le téléphone d'abord, envoyés ensuite. Même règle
/// que les pointages : rien ne se perd, rien n'attend le réseau.
///
/// [scope] range les signalements par auteur (agent connecté, ou téléphone de
/// site) : chacun part avec le jeton de son auteur.
class IncidentRepository {
  IncidentRepository({required this.db, required this.api});

  static const _kAlertPhone = 'alertPhone:';
  static const _timeout = Duration(seconds: 45);

  final AppDatabase db;
  final ApiClient api;
  final _uuid = const Uuid();
  final _running = <String, Future<String?>>{};

  static String agentScope(Owner owner) =>
      'agent:${owner.tenantSlug}/${owner.matricule}';
  static String siteScope(String tenantSlug) => 'site:$tenantSlug';

  /// Écrit le signalement sur le téléphone. Ne lève jamais d'erreur réseau.
  Future<void> record({
    required String scope,
    required IncidentKind kind,
    String? employeeId,
    Uint8List? photo,
    Position? position,
  }) async {
    final clock = await DeviceClock.sample();
    final offset =
        int.tryParse(await db.getMeta(PunchRepository.kServerOffsetMs) ?? '');
    await db.insertIncident({
      'client_uuid': _uuid.v4(),
      'scope': scope,
      'kind': kind.code,
      'employee_id': employeeId,
      'reported_at': clock.wallClock.millisecondsSinceEpoch,
      'lat': position?.latitude,
      'lng': position?.longitude,
      'accuracy': position?.accuracy,
      'fix_at': position?.timestamp.millisecondsSinceEpoch,
      'is_mocked': position == null ? null : (position.isMocked ? 1 : 0),
      'elapsed_ms': clock.elapsedMs,
      'boot_count': clock.bootCount,
      'clock_offset_ms': offset,
      'photo': photo,
    });
  }

  Future<int> pendingCount(String scope) => db.pendingIncidentCount(scope);

  /// Envoie ce qui attend. Rend null si tout est parti, sinon la raison. Une
  /// session refusée (401) remonte à l'appelant.
  Future<String?> sync({
    required String scope,
    required String token,
    String path = '/api/incidents/sync',
  }) {
    // Un seul envoi à la fois par auteur ; celui qui arrive pendant refait un
    // tour, pour ne pas oublier ce qui vient d'être signalé.
    final running = _running[scope];
    final next = running == null
        ? _send(scope, token, path)
        : running
            .then<String?>((_) => null, onError: (_) => null)
            .then((_) => _send(scope, token, path));
    _running[scope] = next;
    return next.whenComplete(() {
      if (identical(_running[scope], next)) _running.remove(scope);
    });
  }

  Future<String?> _send(String scope, String token, String path) async {
    String? problem;
    // Un par un : un signalement urgent ne doit pas attendre la photo d'un autre.
    for (final row in await db.pendingIncidents(scope)) {
      problem = await _sendOne(row, token, path) ?? problem;
    }
    await db.pruneIncidents(DateTime.now()
        .subtract(const Duration(days: 7))
        .millisecondsSinceEpoch);
    return problem;
  }

  Future<String?> _sendOne(
      Map<String, Object?> row, String token, String path) async {
    final id = row['client_uuid'] as String;
    final clock = await DeviceClock.sample();
    final ApiResponse res;
    try {
      res = await api.send(
        'POST',
        path,
        body: {
          'incidents': [incidentJson(row, clock)],
        },
        bearer: token,
        timeout: _timeout,
      );
    } on ApiException catch (e) {
      if (e.isUnauthorized) rethrow;
      if (e.statusCode == 413 && row['photo'] != null) {
        // Mieux vaut un signalement sans photo qu'un signalement perdu.
        await db.updateIncident(id, status: 'pending', dropPhoto: true);
        return _sendOne({...row, 'photo': null}, token, path);
      }
      await db.updateIncident(id, status: 'pending', reason: e.message);
      return e.message;
    }
    final results = res.json['results'];
    final result = results is List && results.isNotEmpty && results.first is Map
        ? results.first as Map
        : const <String, Object?>{};
    final reason = result['reason']?.toString();
    switch (result['status']) {
      case 'accepted' || 'duplicate':
        await db.updateIncident(id, status: 'sent');
        return null;
      case 'rejected':
        await db.updateIncident(id, status: 'rejected', reason: reason);
        return reason ?? 'Refusé par le serveur';
      default:
        await db.updateIncident(id, status: 'pending', reason: reason);
        return reason ?? 'Réponse du serveur illisible';
    }
  }

  // -------------------------------------------------------------------------
  // Numéro à appeler (réglé au bureau, gardé sur le téléphone)
  // -------------------------------------------------------------------------

  Future<String?> alertPhone(String tenantSlug) async {
    final v = await db.getMeta('$_kAlertPhone$tenantSlug');
    return v == null || v.isEmpty ? null : v;
  }

  Future<void> storeAlertPhone(String tenantSlug, Object? value) =>
      db.setMeta('$_kAlertPhone$tenantSlug', value?.toString() ?? '');
}

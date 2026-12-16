import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Rondes côté téléphone : points de contrôle connus, règle du site et
/// scans locaux. Même logique de créneaux que le serveur
/// (pointage-saas/src/modules/rounds/slots.js).

/// Préfixe du texte encodé dans les QR codes des points de contrôle.
const kQrPrefix = 'ZONIK-CP:';

final _codePattern = RegExp(r'^[0-9a-f]{16,64}$');

/// Code d'un QR de point de contrôle (« ZONIK-CP:abc… »), ou null si le QR
/// scanné n'en est pas un.
String? parseCheckpointQr(String? text) {
  final raw = (text ?? '').trim();
  final code = (raw.startsWith(kQrPrefix) ? raw.substring(kQrPrefix.length) : raw)
      .toLowerCase();
  return _codePattern.hasMatch(code) ? code : null;
}

/// Empreinte d'un code : le serveur n'envoie que celle-ci au téléphone, qui
/// reconnaît donc un QR sans réseau mais ne peut pas en inventer un.
String codeHash(String code) => sha256.convert(utf8.encode(code)).toString();

int? _hm(Object? value) {
  if (value is! String) return null;
  final m = RegExp(r'^(\d{1,2}):(\d{2})').firstMatch(value);
  if (m == null) return null;
  return int.parse(m.group(1)!) * 60 + int.parse(m.group(2)!);
}

double? _double(Object? v) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v);
  return null;
}

int _int(Object? v, int fallback) {
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v) ?? fallback;
  return fallback;
}

String _two(int n) => n.toString().padLeft(2, '0');

String formatHm(int minutes) => '${_two(minutes ~/ 60)}:${_two(minutes % 60)}';

class RoundPlan {
  const RoundPlan({
    required this.everyMin,
    this.windowStartMin,
    this.windowEndMin,
    this.ordered = false,
  });

  final int everyMin;

  /// Plage horaire locale en minutes depuis minuit ; null = 24 h sur 24.
  final int? windowStartMin;
  final int? windowEndMin;
  final bool ordered;

  bool get allDay => windowStartMin == null || windowEndMin == null;

  String get summary {
    final every = everyMin % 60 == 0
        ? 'toutes les ${everyMin ~/ 60} h'
        : 'toutes les $everyMin min';
    final window = allDay
        ? '24 h sur 24'
        : '${formatHm(windowStartMin!)} → ${formatHm(windowEndMin!)}';
    return [every, window, if (ordered) 'ordre imposé'].join(' · ');
  }

  static RoundPlan? fromJson(Object? json) {
    if (json is! Map) return null;
    final every = _int(json['everyMin'], 0);
    if (every <= 0) return null;
    return RoundPlan(
      everyMin: every,
      windowStartMin: _hm(json['windowStart']),
      windowEndMin: _hm(json['windowEnd']),
      ordered: json['ordered'] == true,
    );
  }
}

class RoundCheckpoint {
  const RoundCheckpoint({
    required this.id,
    required this.name,
    required this.position,
    required this.codeHash,
  });

  final String id;
  final String name;
  final int position;
  final String codeHash;
}

class RoundSite {
  const RoundSite({
    required this.siteId,
    required this.siteName,
    required this.checkpoints,
    this.lat,
    this.lng,
    this.radiusM = 100,
    this.plan,
  });

  final String siteId;
  final String siteName;
  final double? lat;
  final double? lng;
  final double radiusM;

  /// null : pas de ronde programmée (les scans restent enregistrés).
  final RoundPlan? plan;

  /// Points actifs, dans l'ordre de la ronde.
  final List<RoundCheckpoint> checkpoints;
}

/// Point reconnu à partir d'un QR scanné.
class RoundMatch {
  const RoundMatch(this.site, this.checkpoint);
  final RoundSite site;
  final RoundCheckpoint checkpoint;
}

/// Réponse de GET /api/rounds/mobile, gardée en cache pour le hors-ligne.
class RoundsContext {
  const RoundsContext({required this.sites, this.fetchedAt});

  final List<RoundSite> sites;
  final DateTime? fetchedAt;

  bool get isEmpty => sites.isEmpty;

  RoundSite? site(String? siteId) {
    for (final s in sites) {
      if (s.siteId == siteId) return s;
    }
    return null;
  }

  RoundMatch? match(String code) {
    final hash = codeHash(code);
    for (final s in sites) {
      for (final c in s.checkpoints) {
        if (c.codeHash == hash) return RoundMatch(s, c);
      }
    }
    return null;
  }

  static RoundsContext fromJson(Map<String, dynamic> json, {DateTime? fetchedAt}) {
    final sites = <RoundSite>[];
    final raw = json['sites'];
    if (raw is List) {
      for (final item in raw) {
        if (item is! Map) continue;
        final id = item['siteId']?.toString();
        if (id == null) continue;
        final cps = <RoundCheckpoint>[];
        final rawCps = item['checkpoints'];
        if (rawCps is List) {
          for (final c in rawCps) {
            if (c is! Map) continue;
            final cid = c['id']?.toString();
            final hash = c['codeHash']?.toString();
            if (cid == null || hash == null) continue;
            cps.add(RoundCheckpoint(
              id: cid,
              name: c['name']?.toString() ?? 'Point',
              position: _int(c['position'], 0),
              codeHash: hash,
            ));
          }
        }
        if (cps.isEmpty) continue;
        sites.add(RoundSite(
          siteId: id,
          siteName: item['siteName']?.toString() ?? 'Site',
          lat: _double(item['lat']),
          lng: _double(item['lng']),
          radiusM: _double(item['radiusM']) ?? 100,
          plan: RoundPlan.fromJson(item['plan']),
          checkpoints: cps,
        ));
      }
    }
    return RoundsContext(sites: sites, fetchedAt: fetchedAt);
  }
}

class RoundSlot {
  const RoundSlot(this.start, this.end);
  final DateTime start;
  final DateTime end;
}

/// Créneau de ronde qui contient [now] (heure locale du téléphone), ou null
/// si aucune ronde n'est attendue à cet instant.
RoundSlot? currentSlot(RoundPlan plan, DateTime now) {
  final every = plan.everyMin;
  if (every <= 0) return null;
  final startMin = plan.allDay ? 0 : plan.windowStartMin!;
  var duration =
      plan.allDay ? 1440 : (plan.windowEndMin! - plan.windowStartMin! + 1440) % 1440;
  if (duration == 0) duration = 1440;
  final count = duration ~/ every < 1 ? 1 : duration ~/ every;
  // La veille aussi : une plage de nuit commencée hier déborde sur aujourd'hui.
  for (final offset in const [-1, 0]) {
    final day = DateTime(now.year, now.month, now.day + offset);
    for (var k = 0; k < count; k++) {
      final start = day.add(Duration(minutes: startMin + k * every));
      final end = k == count - 1
          ? day.add(Duration(minutes: startMin + duration))
          : start.add(Duration(minutes: every));
      if (!now.isBefore(start) && now.isBefore(end)) return RoundSlot(start, end);
    }
  }
  return null;
}

/// Scan enregistré sur ce téléphone.
class LocalScan {
  const LocalScan({
    required this.clientUuid,
    required this.code,
    required this.scannedAt,
    required this.status,
    this.checkpointId,
    this.checkpointName,
    this.siteId,
    this.siteName,
    this.reason,
    this.flagged = false,
    this.hasPosition = false,
  });

  final String clientUuid;
  final String code;
  final DateTime scannedAt;

  /// pending | sent | rejected
  final String status;
  final String? checkpointId;
  final String? checkpointName;
  final String? siteId;
  final String? siteName;
  final String? reason;
  final bool flagged;
  final bool hasPosition;

  bool get pending => status == 'pending';
  bool get rejected => status == 'rejected';

  static LocalScan fromRow(Map<String, Object?> row) => LocalScan(
        clientUuid: row['client_uuid'] as String,
        code: row['code'] as String,
        scannedAt: DateTime.fromMillisecondsSinceEpoch(_int(row['scanned_at'], 0)),
        status: row['status'] as String? ?? 'pending',
        checkpointId: row['checkpoint_id'] as String?,
        checkpointName: row['checkpoint_name'] as String?,
        siteId: row['site_id'] as String?,
        siteName: row['site_name'] as String?,
        reason: row['reason'] as String?,
        flagged: _int(row['flagged'], 0) == 1,
        hasPosition: row['lat'] != null && row['lng'] != null,
      );
}

import 'dart:convert';
import 'dart:typed_data';

import '../../core/device_clock.dart';

/// Ce qu'un agent peut signaler. Quatre choix, pas un de plus : on doit les
/// reconnaître d'un coup d'œil, la nuit, sans lire.
enum IncidentKind {
  intrusion('intrusion', 'Intrusion'),
  breakdown('panne', 'Panne'),
  sick('malade', 'Malade'),
  other('autre', 'Autre');

  const IncidentKind(this.code, this.label);

  /// Valeur envoyée au serveur.
  final String code;
  final String label;

  static IncidentKind of(String? code) =>
      values.firstWhere((k) => k.code == code, orElse: () => other);
}

/// Corps d'un signalement, construit depuis la ligne gardée sur le téléphone.
Map<String, dynamic> incidentJson(Map<String, Object?> row, ClockSample sent) {
  int? asInt(String k) => (row[k] as num?)?.toInt();
  double? asDouble(String k) => (row[k] as num?)?.toDouble();
  String iso(int ms) =>
      DateTime.fromMillisecondsSinceEpoch(ms).toUtc().toIso8601String();
  final lat = asDouble('lat');
  final lng = asDouble('lng');
  final fixAt = asInt('fix_at');
  final mocked = asInt('is_mocked');
  final photo = row['photo'];
  return {
    'clientUuid': row['client_uuid'],
    'kind': row['kind'],
    'reportedAt': iso(asInt('reported_at') ?? 0),
    if (row['employee_id'] != null) 'employeeId': row['employee_id'],
    'payload': {
      if (lat != null && lng != null) ...{'lat': lat, 'lng': lng},
      'accuracy': ?asDouble('accuracy'),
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

/// Un signalement vu par le superviseur.
class Incident {
  const Incident({
    required this.id,
    required this.kind,
    required this.status,
    required this.reportedAt,
    this.siteName,
    this.agentName,
    this.phone,
    this.deviceName,
    this.note,
    this.hasPhoto = false,
  });

  final String id;
  final IncidentKind kind;

  /// open | seen | closed
  final String status;
  final DateTime reportedAt;
  final String? siteName;
  final String? agentName;

  /// Numéro de l'agent, pour le rappeler.
  final String? phone;

  /// Signalé depuis le téléphone partagé d'un site.
  final String? deviceName;
  final String? note;
  final bool hasPhoto;

  bool get isNew => status == 'open';

  /// Qui a signalé, au mieux de ce qu'on sait.
  String get who => agentName ?? deviceName ?? 'Agent non précisé';

  static Incident? fromJson(Map<String, dynamic> json) {
    String? text(String k) {
      final v = json[k]?.toString().trim();
      return v == null || v.isEmpty ? null : v;
    }

    final id = text('id');
    final at = DateTime.tryParse(text('reported_at') ?? '');
    if (id == null || at == null) return null;
    return Incident(
      id: id,
      kind: IncidentKind.of(text('kind')),
      status: text('status') ?? 'open',
      reportedAt: at.toLocal(),
      siteName: text('site_name'),
      agentName: text('full_name'),
      phone: text('phone'),
      deviceName: text('device_name'),
      note: text('note'),
      hasPhoto: json['has_photo'] == true,
    );
  }
}

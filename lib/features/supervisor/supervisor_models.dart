/// Données lues par l'espace superviseur. Mêmes routes et mêmes champs que
/// le tableau de bord web (le backend renvoie certains nombres en chaîne :
/// colonnes numeric SQL).
library;

double? _toDouble(Object? v) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v);
  return null;
}

int _toInt(Object? v, int fallback) {
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v) ?? fallback;
  return fallback;
}

DateTime? _toDate(Object? v) => v is String ? DateTime.tryParse(v) : null;

String? _toStr(Object? v) => v?.toString();

/// Objets JSON d'une liste (ignore ce qui n'en est pas).
List<T> parseList<T>(
  List<dynamic> raw,
  T? Function(Map<String, dynamic> json) parse,
) {
  final out = <T>[];
  for (final item in raw) {
    if (item is Map<String, dynamic>) {
      final value = parse(item);
      if (value != null) out.add(value);
    }
  }
  return out;
}

class SupSite {
  const SupSite({
    required this.id,
    required this.name,
    this.island,
    required this.radiusM,
    this.lat,
    this.lng,
  });

  final String id;
  final String name;
  final String? island;
  final double radiusM;
  final double? lat;
  final double? lng;

  bool get located => lat != null && lng != null;

  static SupSite? fromJson(Map<String, dynamic> json) {
    final id = _toStr(json['id']);
    if (id == null) return null;
    return SupSite(
      id: id,
      name: _toStr(json['name']) ?? 'Site',
      island: _toStr(json['island']),
      radiusM: _toDouble(json['radius_m']) ?? 100,
      lat: _toDouble(json['lat']),
      lng: _toDouble(json['lng']),
    );
  }
}

class SupEmployee {
  const SupEmployee({
    required this.id,
    required this.matricule,
    required this.fullName,
    this.siteId,
    this.active = true,
    this.category = 'terrain',
  });

  final String id;
  final String matricule;
  final String fullName;

  /// Site de rattachement : c'est sa zone qui sert au contrôle du pointage.
  final String? siteId;
  final bool active;

  /// terrain | administratif. Un administratif pointe mais n'entre pas dans
  /// le planning des postes.
  final String category;

  /// Peut être affecté à une vacation.
  bool get isField => category != 'administratif';

  static SupEmployee? fromJson(Map<String, dynamic> json) {
    final id = _toStr(json['id']);
    if (id == null) return null;
    return SupEmployee(
      id: id,
      matricule: _toStr(json['matricule']) ?? '',
      fullName: _toStr(json['full_name']) ?? 'Agent',
      siteId: _toStr(json['site_id']),
      active: json['active'] != false,
      category: _toStr(json['category']) ?? 'terrain',
    );
  }
}

/// Agents et sites du compte, pour l'administration depuis le téléphone.
class AgentDirectory {
  const AgentDirectory({required this.agents, required this.sites});

  /// Agents actifs d'abord, puis par nom.
  final List<SupEmployee> agents;

  /// Sites par nom.
  final List<SupSite> sites;

  String? siteName(String? siteId) {
    if (siteId == null) return null;
    for (final s in sites) {
      if (s.id == siteId) return s.name;
    }
    return null;
  }
}

class SupPunch {
  const SupPunch({
    required this.id,
    required this.employeeId,
    this.siteId,
    required this.type,
    required this.punchedAt,
    this.flagged = false,
    this.insideFence,
    this.faceMatch,
    this.livenessOk,
    this.distanceM,
  });

  final String id;
  final String employeeId;
  final String? siteId;

  /// « in » ou « out ».
  final String type;
  final DateTime punchedAt;
  final bool flagged;
  final bool? insideFence;
  final bool? faceMatch;
  final bool? livenessOk;
  final double? distanceM;

  static SupPunch? fromJson(Map<String, dynamic> json) {
    final id = _toStr(json['id']);
    final employeeId = _toStr(json['employee_id']);
    final at = _toDate(json['punched_at']);
    if (id == null || employeeId == null || at == null) return null;
    return SupPunch(
      id: id,
      employeeId: employeeId,
      siteId: _toStr(json['site_id']),
      type: _toStr(json['type']) ?? 'in',
      punchedAt: at,
      flagged: json['flagged'] == true,
      insideFence: json['inside_fence'] is bool ? json['inside_fence'] as bool : null,
      faceMatch: json['face_match'] is bool ? json['face_match'] as bool : null,
      livenessOk: json['liveness_ok'] is bool ? json['liveness_ok'] as bool : null,
      distanceM: _toDouble(json['distance_m']),
    );
  }
}

class SupAssignment {
  const SupAssignment({
    this.id,
    required this.employeeId,
    required this.fullName,
    required this.role,
    required this.status,
  });

  /// Identifiant de l'affectation (pour la marquer absente ou la remplacer).
  final String? id;
  final String employeeId;
  final String fullName;

  /// titulaire | remplacant | renfort
  final String role;

  /// planned | confirmed | declined | absent | replaced | cancelled
  final String status;

  /// Affectation qui compte comme « attendue » sur la vacation.
  bool get expected => status == 'planned' || status == 'confirmed';

  static SupAssignment? fromJson(Map<String, dynamic> json) {
    final employeeId = _toStr(json['employee_id']);
    if (employeeId == null) return null;
    return SupAssignment(
      id: _toStr(json['id']),
      employeeId: employeeId,
      fullName: _toStr(json['full_name']) ?? 'Agent',
      role: _toStr(json['role']) ?? 'titulaire',
      status: _toStr(json['status']) ?? 'planned',
    );
  }
}

class SupShift {
  const SupShift({
    required this.id,
    required this.siteId,
    required this.postName,
    required this.startsAt,
    required this.endsAt,
    required this.agentsRequired,
    required this.status,
    this.assignments = const [],
  });

  final String id;
  final String siteId;
  final String postName;
  final DateTime startsAt;
  final DateTime endsAt;
  final int agentsRequired;

  /// open | covered | cancelled
  final String status;
  final List<SupAssignment> assignments;

  static SupShift? fromJson(Map<String, dynamic> json) {
    final id = _toStr(json['id']);
    final siteId = _toStr(json['site_id']);
    final start = _toDate(json['starts_at']);
    final end = _toDate(json['ends_at']);
    if (id == null || siteId == null || start == null || end == null) {
      return null;
    }
    final raw = json['assignments'];
    return SupShift(
      id: id,
      siteId: siteId,
      postName: _toStr(json['post_name']) ?? 'Poste',
      startsAt: start,
      endsAt: end,
      agentsRequired: _toInt(json['agents_required'], 1),
      status: _toStr(json['status']) ?? 'open',
      assignments: raw is List ? parseList(raw, SupAssignment.fromJson) : const [],
    );
  }
}

/// Règle de planning signalée par le serveur pour une affectation.
/// [hard] : l'affectation est refusée. Sinon c'est une alerte, on peut passer outre.
class RuleViolation {
  const RuleViolation({required this.message, required this.hard});

  final String message;
  final bool hard;

  static RuleViolation? fromJson(Map<String, dynamic> json) {
    final message = _toStr(json['message']);
    if (message == null || message.isEmpty) return null;
    return RuleViolation(message: message, hard: json['severity'] == 'hard');
  }
}

List<RuleViolation> _violations(Object? raw) =>
    raw is List ? parseList(raw, RuleViolation.fromJson) : const [];

/// Réponse du serveur à une affectation (réelle ou simple vérification).
class AssignCheck {
  const AssignCheck({required this.ok, required this.violations});

  final bool ok;
  final List<RuleViolation> violations;

  List<RuleViolation> get blocking =>
      violations.where((v) => v.hard).toList();
  List<RuleViolation> get warnings =>
      violations.where((v) => !v.hard).toList();

  static AssignCheck fromJson(Map<String, dynamic> json) => AssignCheck(
        ok: json['ok'] != false,
        violations: _violations(json['violations']),
      );
}

/// Remplaçant proposé par le serveur pour une vacation, déjà classé :
/// disponible, reposé, qualifié, le plus proche et le moins chargé d'abord.
class ReplacementCandidate {
  const ReplacementCandidate({
    required this.employeeId,
    required this.fullName,
    required this.matricule,
    this.isHome = false,
    this.knowsSite = false,
    this.distanceKm,
    this.weekHours = 0,
    this.warnings = const [],
  });

  final String employeeId;
  final String fullName;
  final String matricule;

  /// Le site à couvrir est son site de rattachement.
  final bool isHome;

  /// A déjà travaillé sur ce site ces 30 derniers jours.
  final bool knowsSite;
  final double? distanceKm;

  /// Heures déjà planifiées cette semaine.
  final double weekHours;
  final List<RuleViolation> warnings;

  static ReplacementCandidate? fromJson(Map<String, dynamic> json) {
    final id = _toStr(json['employee_id']);
    if (id == null) return null;
    return ReplacementCandidate(
      employeeId: id,
      fullName: _toStr(json['full_name']) ?? 'Agent',
      matricule: _toStr(json['matricule']) ?? '',
      isHome: json['is_home'] == true,
      knowsSite: json['knows_site'] == true,
      distanceKm: _toDouble(json['distance_km']),
      weekHours: _toDouble(json['week_hours']) ?? 0,
      warnings: _violations(json['warnings']),
    );
  }
}

class SupRules {
  const SupRules({
    this.timezone,
    this.lateToleranceMin,
    this.absenceAfterMin,
    this.maxShiftHours,
  });

  final String? timezone;
  final int? lateToleranceMin;
  final int? absenceAfterMin;
  final double? maxShiftHours;

  static SupRules fromJson(Map<String, dynamic> json) => SupRules(
        timezone: _toStr(json['timezone']),
        lateToleranceMin: json['late_tolerance_min'] == null
            ? null
            : _toInt(json['late_tolerance_min'], 10),
        absenceAfterMin: json['absence_after_min'] == null
            ? null
            : _toInt(json['absence_after_min'], 60),
        maxShiftHours: _toDouble(json['max_shift_hours']),
      );
}

/// Rondes du jour sur un site (GET /api/rounds/status).
class SiteRoundsToday {
  const SiteRoundsToday({
    required this.done,
    required this.partial,
    required this.missed,
    this.currentScanned,
    this.currentTotal,
    this.currentEndsAt,
  });

  final int done;
  final int partial;
  final int missed;

  /// Ronde dont le créneau est ouvert en ce moment (null s'il n'y en a pas).
  final int? currentScanned;
  final int? currentTotal;
  final DateTime? currentEndsAt;

  /// null si le site n'attend pas de ronde aujourd'hui.
  static SiteRoundsToday? fromJson(Map<String, dynamic> json) {
    final sites = json['sites'];
    if (sites is! List || sites.isEmpty || sites.first is! Map) return null;
    final rounds = (sites.first as Map)['rounds'];
    if (rounds is! List) return null;
    var done = 0;
    var partial = 0;
    var missed = 0;
    int? scanned;
    int? total;
    DateTime? endsAt;
    for (final r in rounds) {
      if (r is! Map) continue;
      switch (r['status']) {
        case 'done':
          done++;
        case 'partial':
          partial++;
        case 'missed':
          missed++;
        case 'in_progress' || 'pending':
          scanned = _toInt(r['scanned'], 0);
          total = _toInt(r['total'], 0);
          endsAt = _toDate(r['endsAt']);
      }
    }
    return SiteRoundsToday(
      done: done,
      partial: partial,
      missed: missed,
      currentScanned: scanned,
      currentTotal: total,
      currentEndsAt: endsAt,
    );
  }
}

/// Pointage signalé, avec les noms déjà résolus pour l'affichage.
class SupAlert {
  const SupAlert({
    required this.punch,
    required this.agentName,
    this.matricule,
    this.siteName,
  });

  final SupPunch punch;
  final String agentName;
  final String? matricule;
  final String? siteName;

  /// Motifs lisibles : hors zone (avec la distance), visage non reconnu,
  /// preuve de vie refusée.
  List<String> get reasons {
    final out = <String>[];
    if (punch.insideFence == false) {
      final d = punch.distanceM;
      out.add(d == null ? 'Hors zone' : 'Hors zone (${d.round()} m)');
    }
    if (punch.faceMatch == false) out.add('Visage non reconnu');
    if (punch.livenessOk == false) out.add('Preuve de vie non validée');
    // Le serveur signale aussi des cas qu'il ne détaille pas dans le pointage.
    if (out.isEmpty) out.add('Signalé par le serveur — détail sur le tableau de bord');
    return out;
  }
}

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
    this.phone,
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

  final String? phone;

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
      phone: _toStr(json['phone']),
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
    this.anomalies = const [],
  });

  final String id;
  final String employeeId;
  final String? siteId;

  /// Ce que le serveur a relevé (identity_unverified, no_position…).
  final List<String> anomalies;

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
      anomalies: json['anomalies'] is List
          ? [for (final a in json['anomalies'] as List) a.toString()]
          : const [],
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
    this.postId,
    this.slotLabel,
    required this.postName,
    required this.startsAt,
    required this.endsAt,
    required this.agentsRequired,
    required this.status,
    this.assignments = const [],
  });

  final String id;
  final String siteId;
  final String? postId;

  /// Nom du créneau (« Jour », « Nuit »…), s'il en a un.
  final String? slotLabel;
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
      postId: _toStr(json['post_id']),
      slotLabel: _toStr(json['slot_label']),
      postName: _toStr(json['post_name']) ?? 'Poste',
      startsAt: start,
      endsAt: end,
      agentsRequired: _toInt(json['agents_required'], 1),
      status: _toStr(json['status']) ?? 'open',
      assignments: raw is List ? parseList(raw, SupAssignment.fromJson) : const [],
    );
  }
}

/// Créneau à couvrir sur un poste : horaire et nombre d'agents.
class SupCoverage {
  const SupCoverage({
    required this.id,
    this.label,
    required this.startTime,
    required this.endTime,
    required this.agentsRequired,
  });

  final String id;
  final String? label;

  /// HH:mm
  final String startTime;
  final String endTime;
  final int agentsRequired;

  String get name {
    final l = label?.trim() ?? '';
    return l.isNotEmpty ? l : '$startTime – $endTime';
  }

  static SupCoverage? fromJson(Map<String, dynamic> json) {
    final id = _toStr(json['id']);
    final start = _toStr(json['start_time']);
    final end = _toStr(json['end_time']);
    if (id == null || start == null || end == null) return null;
    if (start.length < 5 || end.length < 5) return null;
    return SupCoverage(
      id: id,
      label: _toStr(json['label']),
      startTime: start.substring(0, 5),
      endTime: end.substring(0, 5),
      agentsRequired: _toInt(json['agents_required'], 1),
    );
  }
}

/// Poste d'un site, avec ses créneaux.
class SupPost {
  const SupPost({
    required this.id,
    required this.siteId,
    required this.name,
    required this.siteName,
    this.active = true,
    this.coverage = const [],
  });

  final String id;
  final String siteId;
  final String name;
  final String siteName;
  final bool active;
  final List<SupCoverage> coverage;

  static SupPost? fromJson(Map<String, dynamic> json) {
    final id = _toStr(json['id']);
    final siteId = _toStr(json['site_id']);
    if (id == null || siteId == null) return null;
    final raw = json['coverage'];
    return SupPost(
      id: id,
      siteId: siteId,
      name: _toStr(json['name']) ?? 'Poste',
      siteName: _toStr(json['site_name']) ?? 'Site',
      active: json['active'] != false,
      coverage: raw is List ? parseList(raw, SupCoverage.fromJson) : const [],
    );
  }
}

/// Équipe et rythme enregistrés sur un poste.
class SupRotation {
  const SupRotation({
    required this.id,
    required this.postId,
    required this.cycleDays,
    required this.pattern,
  });

  final String id;
  final String postId;
  final int cycleDays;

  /// Pour chaque jour du cycle : créneau -> agents.
  final List<Map<String, List<String>>> pattern;

  static SupRotation? fromJson(Map<String, dynamic> json) {
    final id = _toStr(json['id']);
    final postId = _toStr(json['post_id']);
    final raw = json['pattern'];
    if (id == null || postId == null || raw is! List) return null;
    return SupRotation(
      id: id,
      postId: postId,
      cycleDays: _toInt(json['cycle_days'], raw.length),
      pattern: [
        for (final day in raw)
          {
            if (day is Map)
              for (final e in day.entries)
                if (e.value is List)
                  '${e.key}': [for (final id in e.value as List) '$id'],
          },
      ],
    );
  }
}

/// Période de planning (semaine ou mois) : brouillon ou publiée.
class SupPeriod {
  const SupPeriod({
    required this.id,
    required this.start,
    required this.end,
    required this.published,
  });

  final String id;

  /// AAAA-MM-JJ
  final String start;
  final String end;
  final bool published;

  static SupPeriod? fromJson(Map<String, dynamic> json) {
    final id = _toStr(json['id']);
    final start = _toStr(json['period_start']);
    final end = _toStr(json['period_end']);
    if (id == null || start == null || end == null) return null;
    return SupPeriod(
      id: id,
      start: start,
      end: end,
      published: json['published_at'] != null,
    );
  }
}

/// Résultat du placement d'une équipe sur une période.
class RotationOutcome {
  const RotationOutcome({
    this.assigned = 0,
    this.full = 0,
    this.refusals = const [],
  });

  final int assigned;

  /// Places déjà prises par d'autres agents.
  final int full;

  /// Affectations refusées par les règles (repos, chevauchement…).
  final List<String> refusals;

  RotationOutcome operator +(RotationOutcome o) => RotationOutcome(
        assigned: assigned + o.assigned,
        full: full + o.full,
        refusals: [...refusals, ...o.refusals],
      );

  static RotationOutcome fromJson(Map<String, dynamic> json) {
    final blocked = json['blocked'];
    return RotationOutcome(
      assigned: _toInt(json['assigned'], 0),
      full: _toInt(json['full'], 0),
      refusals: [
        if (blocked is List)
          for (final b in blocked)
            if (b is Map<String, dynamic>) _refusal(b),
      ],
    );
  }

  static String _refusal(Map<String, dynamic> b) {
    final date = _toStr(b['date']) ?? '';
    final day = date.length >= 10
        ? '${date.substring(8, 10)}/${date.substring(5, 7)}'
        : date;
    final reasons = _violations(b['violations']).map((v) => v.message);
    return '$day · ${_toStr(b['full_name']) ?? 'Agent'} : '
        '${reasons.isEmpty ? 'refusé par les règles' : reasons.join(', ')}';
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
    if (punch.anomalies.contains('identity_unverified')) {
      out.add('Nom choisi dans la liste, visage non vérifié');
    }
    if (punch.anomalies.contains('no_position')) out.add('Sans position GPS');
    // Le serveur signale aussi des cas qu'il ne détaille pas dans le pointage.
    if (out.isEmpty) out.add('Signalé par le serveur — détail sur le tableau de bord');
    return out;
  }
}

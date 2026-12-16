import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../core/api_client.dart';
import 'live_status.dart';
import 'supervisor_models.dart';

class SupervisorSession {
  const SupervisorSession({required this.email, required this.role});

  final String email;

  /// tenant_admin | supervisor
  final String role;

  /// Réglages propres à l'administrateur du compte (publication, paie…).
  bool get isAdmin => role == 'tenant_admin';

  /// Créer et positionner les sites, créer et rattacher les agents : ouvert
  /// au superviseur, souvent le seul sur place.
  bool get canConfigure => role == 'tenant_admin' || role == 'supervisor';
}

/// Espace superviseur : connexion par e-mail et mot de passe (comptes du
/// tableau de bord), puis lecture des mêmes routes que le dashboard web.
///
/// Le token superviseur vit sous ses propres clés : il ne touche jamais à la
/// session agent ni à l'envoi des pointages en attente sur ce téléphone.
class SupervisorRepository {
  SupervisorRepository({required this.api, required this.storage});

  static const _kToken = 'supToken';
  static const _kEmail = 'supEmail';
  static const _kRole = 'supRole';

  /// Rôles autorisés dans l'app. Le compte plateforme (superadmin) n'a pas
  /// de sites à suivre : il reste sur le tableau de bord web.
  static const _allowedRoles = {'tenant_admin', 'supervisor'};

  /// Plafond de pointages lus par appel (comme le dashboard).
  static const _punchLimit = 1000;

  final ApiClient api;
  final FlutterSecureStorage storage;

  Future<SupervisorSession?> loadSession() async {
    final token = await storage.read(key: _kToken);
    if (token == null) return null;
    return SupervisorSession(
      email: await storage.read(key: _kEmail) ?? '',
      role: await storage.read(key: _kRole) ?? 'supervisor',
    );
  }

  Future<SupervisorSession> login(String email, String password) async {
    final json = await api.post(
      '/api/auth/admin/login',
      {'email': email, 'password': password},
      authenticated: false,
    );
    final token = json['token'] as String?;
    if (token == null) {
      throw ApiException(null, 'Réponse du serveur invalide (token absent).');
    }
    final role = (json['role'] ?? 'supervisor').toString();
    if (!_allowedRoles.contains(role)) {
      throw ApiException(
        403,
        'Ce compte n\'a pas d\'entreprise à suivre : utilisez le tableau de bord web.',
        fromApi: true,
      );
    }
    await storage.write(key: _kEmail, value: email);
    await storage.write(key: _kRole, value: role);
    await storage.write(key: _kToken, value: token);
    return SupervisorSession(email: email, role: role);
  }

  Future<void> logout() async {
    await storage.delete(key: _kToken);
  }

  /// Dernier e-mail utilisé, pour pré-remplir la connexion.
  Future<String?> lastEmail() => storage.read(key: _kEmail);

  Future<String> _token() async {
    final token = await storage.read(key: _kToken);
    if (token == null) {
      throw ApiException(401, 'Session expirée, reconnectez-vous.');
    }
    return token;
  }

  static String _path(String base, Map<String, String> params) =>
      Uri(path: base, queryParameters: params.isEmpty ? null : params)
          .toString();

  Future<List<dynamic>> _getList(String path, String token) async {
    final res = await api.send('GET', path, bearer: token);
    return res.body is List ? res.body as List<dynamic> : const [];
  }

  Future<Map<String, dynamic>> _getMap(String path, String token) async {
    final res = await api.send('GET', path, bearer: token);
    return res.json;
  }

  /// Module facultatif (planning désactivé, droits insuffisants…) : null
  /// plutôt qu'une erreur. Une session expirée ou un serveur injoignable
  /// remontent, eux, comme de vraies erreurs.
  Future<T?> _optional<T>(Future<T> future) async {
    try {
      return await future;
    } on ApiException catch (e) {
      if (e.isUnauthorized || e.isNetwork) rethrow;
      return null;
    }
  }

  /// Crée un site (administrateur ou superviseur).
  Future<SupSite> createSite({
    required String name,
    String? island,
    required double lat,
    required double lng,
    required double radiusM,
  }) async {
    final token = await _token();
    final res = await api.send('POST', '/api/sites',
        bearer: token,
        body: {
          'name': name,
          if (island != null && island.isNotEmpty) 'island': island,
          'lat': lat,
          'lng': lng,
          // Même format que le tableau de bord à la création.
          'radius_m': radiusM.round(),
        });
    final site = SupSite.fromJson(res.json);
    if (site == null) {
      throw ApiException(null, 'Réponse du serveur invalide (site absent).');
    }
    return site;
  }

  /// Met à jour la position, le rayon, le nom ou l'île d'un site.
  Future<void> updateSite(
    String siteId, {
    String? name,
    String? island,
    required double lat,
    required double lng,
    required double radiusM,
  }) async {
    final token = await _token();
    await api.send('PATCH', '/api/sites/$siteId',
        bearer: token,
        body: {
          if (name != null && name.isNotEmpty) 'name': name,
          if (island != null && island.isNotEmpty) 'island': island,
          'lat': lat,
          'lng': lng,
          // Même format que le tableau de bord à la modification.
          'radiusM': radiusM.round(),
        });
  }

  /// Token de la session superviseur (envoi des scans de visite), ou null.
  Future<String?> currentToken() => storage.read(key: _kToken);

  /// Rondes du jour d'un site. null si le site n'en attend pas, ou si le
  /// serveur n'a pas (encore) le module rondes.
  Future<SiteRoundsToday?> fetchRoundsToday(String siteId) async {
    final token = await _token();
    final now = DateTime.now();
    final from = DateTime(now.year, now.month, now.day);
    final to = DateTime(now.year, now.month, now.day + 1);
    final json = await _optional(_getMap(
      _path('/api/rounds/status', {
        'from': from.toUtc().toIso8601String(),
        'to': to.toUtc().toIso8601String(),
        'siteId': siteId,
      }),
      token,
    ));
    return json == null ? null : SiteRoundsToday.fromJson(json);
  }

  /// Agents et sites du compte (onglet Agents).
  Future<AgentDirectory> fetchDirectory() async {
    final token = await _token();
    final results = await Future.wait<List<dynamic>>([
      _getList('/api/employees', token),
      _getList('/api/sites', token),
    ]);
    final agents = parseList(results[0], SupEmployee.fromJson)
      ..sort((a, b) {
        if (a.active != b.active) return a.active ? -1 : 1;
        return a.fullName.toLowerCase().compareTo(b.fullName.toLowerCase());
      });
    final sites = parseList(results[1], SupSite.fromJson)
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return AgentDirectory(agents: agents, sites: sites);
  }

  /// Rattache un agent à un site ([siteId] null = aucun site). Administrateur
  /// ou superviseur. Même corps que le tableau de bord (camelCase).
  // ---------------------------------------------------------------------
  // Vacations : affecter et remplacer depuis le téléphone
  // ---------------------------------------------------------------------

  /// Vacations qui touchent la journée [day] (heure du téléphone), y compris
  /// une vacation de nuit commencée la veille. Triées par heure de début.
  Future<List<SupShift>> fetchShiftsOn(DateTime day) async {
    final token = await _token();
    final start = DateTime(day.year, day.month, day.day);
    final end = DateTime(day.year, day.month, day.day + 1);
    final raw = await _getList(
      _path('/api/scheduling/shifts', {
        'from': start.toUtc().toIso8601String(),
        'to': end.toUtc().toIso8601String(),
      }),
      token,
    );
    final shifts = parseList(raw, SupShift.fromJson)
        .where((s) => s.status != 'cancelled')
        .toList()
      ..sort((a, b) => a.startsAt.compareTo(b.startsAt));
    return shifts;
  }

  /// Remplaçants possibles pour une vacation, du meilleur au moins bon.
  Future<List<ReplacementCandidate>> fetchReplacements(String shiftId) async {
    final token = await _token();
    final json = await _getMap(
      _path('/api/scheduling/shifts/$shiftId/replacements', {'limit': '10'}),
      token,
    );
    final raw = json['candidates'];
    return raw is List
        ? parseList(raw, ReplacementCandidate.fromJson)
        : const [];
  }

  Map<String, dynamic> _assignBody(
    String employeeId,
    String role,
    String? replacesId,
    bool dryRun,
  ) =>
      {
        'employeeId': employeeId,
        'role': role,
        if (replacesId != null) 'replacesId': replacesId,
        'dryRun': dryRun,
      };

  /// Vérifie une affectation sans l'enregistrer : dit si les règles du
  /// planning la refusent, ou ce qu'elles signalent.
  Future<AssignCheck> checkAssignment({
    required String shiftId,
    required String employeeId,
    required String role,
    String? replacesId,
  }) async {
    final token = await _token();
    final res = await api.send(
      'POST',
      '/api/scheduling/shifts/$shiftId/assign',
      bearer: token,
      body: _assignBody(employeeId, role, replacesId, true),
    );
    return AssignCheck.fromJson(res.json);
  }

  /// Affecte un agent à une vacation. [role] : titulaire, remplacant ou
  /// renfort. [replacesId] : l'affectation de l'agent absent qu'il remplace.
  Future<AssignCheck> assignToShift({
    required String shiftId,
    required String employeeId,
    required String role,
    String? replacesId,
  }) async {
    final token = await _token();
    final res = await api.send(
      'POST',
      '/api/scheduling/shifts/$shiftId/assign',
      bearer: token,
      body: _assignBody(employeeId, role, replacesId, false),
    );
    return AssignCheck.fromJson(res.json);
  }

  /// Déclare absent l'agent d'une affectation : sa place se libère.
  Future<void> markAbsent(String assignmentId) async {
    final token = await _token();
    await api.send(
      'PATCH',
      '/api/scheduling/assignments/$assignmentId',
      bearer: token,
      body: {'status': 'absent'},
    );
  }

  Future<void> assignAgent(String employeeId, String? siteId) async {
    final token = await _token();
    await api.send('PATCH', '/api/employees/$employeeId',
        bearer: token, body: {'siteId': siteId});
  }

  /// Crée un agent avec son PIN provisoire (administrateur ou superviseur).
  Future<void> createAgent({
    required String matricule,
    required String fullName,
    required String pin,
    String? siteId,
  }) async {
    final token = await _token();
    await api.send('POST', '/api/employees', bearer: token, body: {
      'matricule': matricule,
      'fullName': fullName,
      'pin': pin,
      if (siteId != null) 'siteId': siteId,
    });
  }

  /// État des postes à l'instant.
  Future<LiveData> fetchLive() async {
    final token = await _token();
    final now = DateTime.now();
    final since = now.toUtc().subtract(punchWindow).toIso8601String();
    final range = shiftQueryRange(now);

    final results = await Future.wait<Object?>([
      _getList('/api/sites', token),
      _getList('/api/employees', token),
      _getList(
        _path('/api/attendance', {'from': since, 'limit': '$_punchLimit'}),
        token,
      ),
      _optional(_getList(
        _path('/api/scheduling/shifts', {'from': range.from, 'to': range.to}),
        token,
      )),
      _optional(_getMap('/api/scheduling/rules', token)),
    ]);

    final shiftsRaw = results[3] as List<dynamic>?;
    final rulesRaw = results[4] as Map<String, dynamic>?;
    return buildLiveData(
      sites: parseList(results[0] as List<dynamic>, SupSite.fromJson),
      employees: parseList(results[1] as List<dynamic>, SupEmployee.fromJson),
      punches: parseList(results[2] as List<dynamic>, SupPunch.fromJson),
      shifts: shiftsRaw == null ? null : parseList(shiftsRaw, SupShift.fromJson),
      rules: rulesRaw == null || rulesRaw.isEmpty ? null : SupRules.fromJson(rulesRaw),
      now: now,
    );
  }

  /// Pointages signalés des [days] derniers jours, du plus récent au plus
  /// ancien, avec les noms d'agent et de site.
  Future<List<SupAlert>> fetchAlerts({int days = 7}) async {
    final token = await _token();
    final since =
        DateTime.now().toUtc().subtract(Duration(days: days)).toIso8601String();
    final results = await Future.wait<List<dynamic>>([
      _getList('/api/sites', token),
      _getList('/api/employees', token),
      _getList(
        _path('/api/attendance', {'from': since, 'limit': '$_punchLimit'}),
        token,
      ),
    ]);
    final siteNames = {
      for (final s in parseList(results[0], SupSite.fromJson)) s.id: s.name,
    };
    final employees = {
      for (final e in parseList(results[1], SupEmployee.fromJson)) e.id: e,
    };
    final flagged = parseList(results[2], SupPunch.fromJson)
        .where((p) => p.flagged)
        .toList()
      ..sort((a, b) => b.punchedAt.compareTo(a.punchedAt));
    return [
      for (final p in flagged)
        SupAlert(
          punch: p,
          agentName: employees[p.employeeId]?.fullName ?? 'Agent inconnu',
          matricule: employees[p.employeeId]?.matricule,
          siteName: p.siteId == null ? null : siteNames[p.siteId],
        ),
    ];
  }
}

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../core/api_client.dart';
import '../../core/config.dart';
import '../incidents/incident_models.dart';
import 'live_status.dart';
import 'login_qr_models.dart';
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
  static const _kRefresh = 'supRefreshToken';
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
    // Un serveur plus ancien n'en envoie pas : la session dure alors le
    // temps du token.
    final refresh = json['refreshToken'] as String?;
    if (refresh == null) {
      await storage.delete(key: _kRefresh);
    } else {
      await storage.write(key: _kRefresh, value: refresh);
    }
    await storage.write(key: _kToken, value: token);
    return SupervisorSession(email: email, role: role);
  }

  Future<void> logout() async {
    await storage.delete(key: _kRefresh);
    await storage.delete(key: _kToken);
  }

  /// Renouvellement en cours : plusieurs requêtes refusées en même temps
  /// (la carte en lance cinq) n'en déclenchent qu'un.
  Future<String>? _renewing;

  Future<String> _renew() =>
      _renewing ??= _doRenew().whenComplete(() => _renewing = null);

  /// Demande un nouveau token sans mot de passe. Lève une erreur 401
  /// seulement si le serveur refuse vraiment (compte supprimé, mot de passe
  /// changé, trop longtemps sans servir). Une panne réseau remonte comme une
  /// panne réseau : elle ne déconnecte pas.
  Future<String> _doRenew() async {
    final refresh = await storage.read(key: _kRefresh);
    if (refresh == null) {
      throw ApiException(401, 'Session expirée, reconnectez-vous.');
    }
    final json = await api.post(
      '/api/auth/admin/refresh',
      {'refreshToken': refresh},
      authenticated: false,
    );
    final token = json['token'] as String?;
    if (token == null) {
      throw ApiException(null, 'Réponse du serveur invalide (token absent).');
    }
    // Déconnecté ou reconnecté pendant l'appel : ne pas rouvrir l'ancienne
    // session.
    if (await storage.read(key: _kRefresh) != refresh) {
      throw ApiException(401, 'Session expirée, reconnectez-vous.');
    }
    final next = json['refreshToken'] as String?;
    if (next != null) await storage.write(key: _kRefresh, value: next);
    final role = json['role']?.toString();
    if (role != null) await storage.write(key: _kRole, value: role);
    await storage.write(key: _kToken, value: token);
    return token;
  }

  /// Exécute [call] avec le token de la session. S'il a expiré, le renouvelle
  /// et recommence une seule fois.
  Future<T> withToken<T>(Future<T> Function(String token) call) async {
    final token = await _token();
    try {
      return await call(token);
    } on ApiException catch (e) {
      if (!e.isUnauthorized) rethrow;
    }
    // Une autre requête l'a peut-être déjà renouvelé entre-temps.
    final current = await _token();
    return call(current != token ? current : await _renew());
  }

  /// Requête au nom du superviseur. Le token est relu au moment de l'envoi.
  Future<ApiResponse> _send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    Duration timeout = ApiClient.defaultTimeout,
  }) =>
      withToken((token) => api.send(method, path,
          body: body, bearer: token, timeout: timeout));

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

  Future<List<dynamic>> _getList(String path) async {
    final res = await _send('GET', path);
    return res.body is List ? res.body as List<dynamic> : const [];
  }

  Future<Map<String, dynamic>> _getMap(String path) async {
    final res = await _send('GET', path);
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
    final res = await _send('POST', '/api/sites',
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
    await _send('PATCH', '/api/sites/$siteId',
        body: {
          if (name != null && name.isNotEmpty) 'name': name,
          if (island != null && island.isNotEmpty) 'island': island,
          'lat': lat,
          'lng': lng,
          // Même format que le tableau de bord à la modification.
          'radiusM': radiusM.round(),
        });
  }

  /// Rondes du jour d'un site. null si le site n'en attend pas, ou si le
  /// serveur n'a pas (encore) le module rondes.
  Future<SiteRoundsToday?> fetchRoundsToday(String siteId) async {
    final now = DateTime.now();
    final from = DateTime(now.year, now.month, now.day);
    final to = DateTime(now.year, now.month, now.day + 1);
    final json = await _optional(_getMap(
      _path('/api/rounds/status', {
        'from': from.toUtc().toIso8601String(),
        'to': to.toUtc().toIso8601String(),
        'siteId': siteId,
      }),
    ));
    return json == null ? null : SiteRoundsToday.fromJson(json);
  }

  /// Agents et sites du compte (onglet Agents).
  Future<AgentDirectory> fetchDirectory() async {
    final results = await Future.wait<List<dynamic>>([
      _getList('/api/employees'),
      _getList('/api/sites'),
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
    final start = DateTime(day.year, day.month, day.day);
    final end = DateTime(day.year, day.month, day.day + 1);
    final raw = await _getList(
      _path('/api/scheduling/shifts', {
        'from': start.toUtc().toIso8601String(),
        'to': end.toUtc().toIso8601String(),
      }),
    );
    final shifts = parseList(raw, SupShift.fromJson)
        .where((s) => s.status != 'cancelled')
        .toList()
      ..sort((a, b) => a.startsAt.compareTo(b.startsAt));
    return shifts;
  }

  // ---------------------------------------------------------------------
  // Planning à la semaine ou au mois
  // ---------------------------------------------------------------------

  /// Préparer un mois écrit des centaines de lignes : on laisse le temps.
  static const _longCall = Duration(seconds: 90);

  /// Vacations qui commencent du jour [from] au jour [last] compris.
  /// [siteId] : un seul site.
  Future<List<SupShift>> fetchShiftsBetween(
    DateTime from,
    DateTime last, {
    String? siteId,
  }) async {
    final start = DateTime(from.year, from.month, from.day);
    final end = DateTime(last.year, last.month, last.day + 1);
    final res = await _send(
      'GET',
      _path('/api/scheduling/shifts', {
        'from': start.toUtc().toIso8601String(),
        'to': end.toUtc().toIso8601String(),
        if (siteId != null) 'siteId': siteId,
      }),
      timeout: _longCall,
    );
    final raw = res.body;
    return parseList(raw is List ? raw : const [], SupShift.fromJson)
        .where((s) => s.status != 'cancelled' && !s.startsAt.isBefore(start))
        .toList()
      ..sort((a, b) => a.startsAt.compareTo(b.startsAt));
  }

  Future<List<SupPost>> fetchPosts() async =>
      parseList(await _getList('/api/scheduling/posts'), SupPost.fromJson)
          .where((p) => p.active)
          .toList();

  Future<List<SupRotation>> fetchRotations() async => parseList(
      await _getList('/api/scheduling/rotations'), SupRotation.fromJson);

  Future<List<SupPeriod>> fetchPeriods() async =>
      parseList(await _getList('/api/scheduling/periods'), SupPeriod.fromJson);

  /// Crée un poste sur un site.
  Future<String> createPost(String siteId, String name) async {
    final res = await _send('POST', '/api/scheduling/posts',
        body: {'siteId': siteId, 'name': name});
    final id = res.json['id']?.toString();
    if (id == null) {
      throw ApiException(null, 'Réponse du serveur invalide (poste absent).');
    }
    return id;
  }

  /// Ajoute un créneau à couvrir tous les jours, à partir de [validFrom].
  Future<void> addCoverage(
    String postId, {
    required String label,
    required String startTime,
    required String endTime,
    required int agentsRequired,
    required String validFrom,
  }) async {
    await _send('POST', '/api/scheduling/posts/$postId/coverage', body: {
      'label': label,
      'startTime': startTime,
      'endTime': endTime,
      'agentsRequired': agentsRequired,
      'validFrom': validFrom,
    });
  }

  /// Crée les vacations manquantes de la période (dates AAAA-MM-JJ). Celles
  /// qui existent ne changent pas. Rend le nombre de vacations créées.
  Future<int> generateShifts(String from, String to) async {
    final res = await _send('POST', '/api/scheduling/shifts/generate',
        body: {'from': from, 'to': to}, timeout: _longCall);
    final n = res.json['created'];
    return n is num ? n.toInt() : 0;
  }

  /// Enregistre l'équipe et le rythme d'un poste (remplace les précédents).
  /// Rend l'identifiant à passer à [applyRotation].
  Future<String> saveRotation({
    required String postId,
    required String name,
    required String anchorDate,
    required List<Map<String, List<String>>> pattern,
  }) async {
    final res = await _send('POST', '/api/scheduling/rotations', body: {
      'postId': postId,
      'name': name,
      'anchorDate': anchorDate,
      'cycleDays': pattern.length,
      'pattern': pattern,
    });
    final id = res.json['id']?.toString();
    if (id == null) {
      throw ApiException(null, 'Réponse du serveur invalide (équipe absente).');
    }
    return id;
  }

  /// Place l'équipe sur la période. Relancer ne crée pas de doublon.
  Future<RotationOutcome> applyRotation(
    String rotationId,
    String from,
    String to,
  ) async {
    final res = await _send(
        'POST', '/api/scheduling/rotations/$rotationId/apply',
        body: {'from': from, 'to': to}, timeout: _longCall);
    return RotationOutcome.fromJson(res.json);
  }

  Future<void> cancelAssignments(List<String> ids) async {
    if (ids.isEmpty) return;
    await _send('POST', '/api/scheduling/assignments/cancel',
        body: {'ids': ids}, timeout: _longCall);
  }

  static const _kPlanUnit = 'supPlanUnit';

  /// Dernier choix « semaine » ou « mois » de ce téléphone.
  Future<String?> lastPlanUnit() => storage.read(key: _kPlanUnit);
  Future<void> rememberPlanUnit(String unit) =>
      storage.write(key: _kPlanUnit, value: unit);

  /// Publie une période (administrateur). [periodId] null : elle est créée.
  Future<void> publishPeriod({
    String? periodId,
    required String from,
    required String to,
  }) async {
    var id = periodId;
    if (id == null) {
      final res = await _send('POST', '/api/scheduling/periods',
          body: {'from': from, 'to': to});
      id = res.json['id']?.toString();
    }
    if (id == null) {
      throw ApiException(null, 'Réponse du serveur invalide (période absente).');
    }
    await _send('POST', '/api/scheduling/periods/$id/publish', body: const {});
  }

  /// Remplaçants possibles pour une vacation, du meilleur au moins bon.
  Future<List<ReplacementCandidate>> fetchReplacements(String shiftId) async {
    final json = await _getMap(
      _path('/api/scheduling/shifts/$shiftId/replacements', {'limit': '10'}),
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
    final res = await _send(
      'POST',
      '/api/scheduling/shifts/$shiftId/assign',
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
    final res = await _send(
      'POST',
      '/api/scheduling/shifts/$shiftId/assign',
      body: _assignBody(employeeId, role, replacesId, false),
    );
    return AssignCheck.fromJson(res.json);
  }

  /// Déclare absent l'agent d'une affectation : sa place se libère.
  Future<void> markAbsent(String assignmentId) async {
    await _send(
      'PATCH',
      '/api/scheduling/assignments/$assignmentId',
      body: {'status': 'absent'},
    );
  }

  Future<void> assignAgent(String employeeId, String? siteId) async {
    await _send('PATCH', '/api/employees/$employeeId',
        body: {'siteId': siteId});
  }

  /// Crée un agent (administrateur ou superviseur). Le PIN est facultatif :
  /// l'agent se connecte en scannant un QR code, ou pointe sur le téléphone du
  /// site. Rend l'agent créé.
  Future<SupEmployee> createAgent({
    required String matricule,
    required String fullName,
    String? pin,
    String? siteId,
  }) async {
    final res = await _send('POST', '/api/employees', body: {
      'matricule': matricule,
      'fullName': fullName,
      if (pin != null && pin.isNotEmpty) 'pin': pin,
      if (siteId != null) 'siteId': siteId,
    });
    final agent = SupEmployee.fromJson(res.json);
    if (agent == null) {
      throw ApiException(null, 'Réponse du serveur invalide (agent absent).');
    }
    return agent;
  }

  /// QR code de connexion de l'agent. Un nouveau annule le précédent.
  Future<LoginQr> createLoginQr(String employeeId) async {
    final res = await _send('POST', '/api/auth/employee/$employeeId/login-code',
        body: const {});
    final qr = LoginQr.fromJson(res.json);
    if (qr == null) {
      throw ApiException(null, 'Réponse du serveur invalide (QR code absent).');
    }
    return qr;
  }

  /// Le QR code affiché a-t-il servi ?
  Future<bool> loginQrUsed(String employeeId) async =>
      (await _getMap('/api/employees/$employeeId/login-code'))['used'] == true;

  /// Signalements des agents pas encore réglés, les nouveaux d'abord.
  Future<List<Incident>> fetchIncidents() async => parseList(
      await _optional(_getList('/api/incidents?pending=true')) ?? const [],
      Incident.fromJson);

  /// [status] : seen | closed. La note est facultative.
  Future<void> handleIncident(String id,
      {required String status, String? note}) async {
    await _send('PATCH', '/api/incidents/$id', body: {
      'status': status,
      if (note != null && note.isNotEmpty) 'note': note,
    });
  }

  /// Photo d'un signalement (image JPEG, accès réservé au superviseur).
  Future<({String url, Map<String, String> headers})> incidentPhoto(
          String id) =>
      withToken((token) async => (
            url: '${AppConfig.apiBaseUrl}/api/incidents/$id/photo',
            headers: {'Authorization': 'Bearer $token'},
          ));

  /// État des postes à l'instant.
  Future<LiveData> fetchLive() async {
    final now = DateTime.now();
    final since = now.toUtc().subtract(punchWindow).toIso8601String();
    final range = shiftQueryRange(now);

    final results = await Future.wait<Object?>([
      _getList('/api/sites'),
      _getList('/api/employees'),
      _getList(
        _path('/api/attendance', {'from': since, 'limit': '$_punchLimit'}),
      ),
      _optional(_getList(
        _path('/api/scheduling/shifts', {'from': range.from, 'to': range.to}),
      )),
      _optional(_getMap('/api/scheduling/rules')),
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
    final since =
        DateTime.now().toUtc().subtract(Duration(days: days)).toIso8601String();
    final results = await Future.wait<List<dynamic>>([
      _getList('/api/sites'),
      _getList('/api/employees'),
      _getList(
        _path('/api/attendance', {'from': since, 'limit': '$_punchLimit'}),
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

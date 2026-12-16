import 'package:flutter_test/flutter_test.dart';
import 'package:zonik/features/supervisor/live_status.dart';
import 'package:zonik/features/supervisor/supervisor_models.dart';

// Mêmes scénarios que les tests de la carte du tableau de bord web.

final now = DateTime.utc(2026, 11, 20, 20); // 23:00 aux Comores
DateTime ago(int minutes) => now.subtract(Duration(minutes: minutes));

SupSite site(String id, {bool located = true}) => SupSite(
      id: id,
      name: 'Site $id',
      radiusM: 100,
      lat: located ? -11.7 : null,
      lng: located ? 43.25 : null,
    );

SupEmployee emp(String id) =>
    SupEmployee(id: id, matricule: 'M$id', fullName: 'Agent $id');

var _n = 0;
SupPunch punch(String employee, String? siteId, String type, int minAgo,
        {bool flagged = false}) =>
    SupPunch(
      id: '${++_n}',
      employeeId: employee,
      siteId: siteId,
      type: type,
      punchedAt: ago(minAgo),
      flagged: flagged,
    );

SupShift shift(
  String id,
  String siteId,
  int startMinAgo,
  int durationMin,
  int required, {
  List<(String, String)> assignees = const [],
  String status = 'open',
}) =>
    SupShift(
      id: id,
      siteId: siteId,
      postName: 'Poste $id',
      startsAt: ago(startMinAgo),
      endsAt: ago(startMinAgo - durationMin),
      agentsRequired: required,
      status: status,
      assignments: [
        for (final (e, st) in assignees)
          SupAssignment(
            employeeId: e,
            fullName: 'Agent $e',
            role: 'titulaire',
            status: st,
          ),
      ],
    );

const rules = SupRules(
  timezone: 'Indian/Comoro',
  lateToleranceMin: 10,
  absenceAfterMin: 60,
  maxShiftHours: 12,
);

void main() {
  final sites = [
    for (final id in ['A', 'B', 'C', 'D', 'E', 'F', 'G', 'H']) site(id),
    site('Z', located: false),
  ];
  final employees = [for (var i = 1; i <= 9; i++) emp('$i')];
  final punches = [
    punch('1', 'A', 'in', 290), // A : 1 requis, présent → couvert
    punch('2', 'B', 'in', 200), // B : 2 requis, 1 présent → sous-effectif
    punch('5', 'F', 'in', 100), // F : pas de vacation, présent → hors vacation
    punch('6', 'H', 'in', 400),
    punch('6', 'H', 'out', 30), // H : agent parti → non couvert
    punch('7', 'A', 'in', 17 * 60), // entrée trop ancienne → ignorée
    punch('8', 'E', 'in', 26 * 60, flagged: true), // signalement > 24 h
    punch('9', 'B', 'out', 50, flagged: true), // signalement récent sur B
    punch('3', 'F', 'in', 90), // attendu sur B, pointé sur F
  ];
  final shifts = [
    shift('sA', 'A', 300, 720, 1, assignees: [('1', 'planned')]),
    shift('sB', 'B', 240, 720, 2,
        assignees: [('2', 'confirmed'), ('3', 'planned')]),
    shift('sC', 'C', 5, 720, 1, assignees: [('4', 'planned')]),
    shift('sD', 'D', 30, 720, 1),
    shift('sE', 'E', 120, 720, 1, assignees: [('4', 'absent')]),
    shift('sH', 'H', 420, 720, 1, assignees: [('6', 'planned')]),
    shift('sG-annulee', 'G', 60, 720, 1, status: 'cancelled'),
    shift('sG-future', 'G', -180, 720, 1),
    shift('sG-future2', 'G', -600, 720, 1),
    shift('sA-passee', 'A', 1500, 720, 3),
  ];

  SiteLive bySite(LiveData data, String id) =>
      data.sites.firstWhere((s) => s.site.id == id);

  test('statuts par site avec planning', () {
    final data = buildLiveData(
      sites: sites,
      employees: employees,
      punches: punches,
      shifts: shifts,
      rules: rules,
      now: now,
    );

    final a = bySite(data, 'A');
    expect(a.status, SiteLiveStatus.covered);
    expect((a.present, a.required), (1, 1));

    final b = bySite(data, 'B');
    expect(b.status, SiteLiveStatus.partial);
    expect(markerText(b), '1/2');
    expect(b.flagged24h, 1);
    expect(b.agents.first.employeeId, '3');
    expect(b.agents.first.present, isFalse);
    expect(b.agents.first.elsewhere, 'Site F');

    final c = bySite(data, 'C');
    expect(c.status, SiteLiveStatus.pending);
    expect(c.elapsedMin, 5);

    expect(bySite(data, 'D').status, SiteLiveStatus.lateArrival);

    final e = bySite(data, 'E');
    expect(e.status, SiteLiveStatus.uncovered);
    expect(e.agents, isEmpty);
    expect(e.flagged24h, 0);

    final f = bySite(data, 'F');
    expect(f.status, SiteLiveStatus.occupied);
    expect(f.present, 2);
    expect(f.agents.every((x) => !x.planned), isTrue);

    final g = bySite(data, 'G');
    expect(g.status, SiteLiveStatus.idle);
    expect(g.nextShift?.postName, 'Poste sG-future');

    final h = bySite(data, 'H');
    expect(h.status, SiteLiveStatus.uncovered);
    expect(h.agents.first.present, isFalse);

    expect(bySite(data, 'Z').located, isFalse);

    // Tri par gravité, puis par nom.
    expect(data.sites.take(2).map((s) => s.site.id), ['E', 'H']);

    final k = data.kpis;
    expect(
      [
        k.plannedSites,
        k.coveredSites,
        k.toHandle,
        k.occupiedSites,
        k.totalSites,
        k.agentsPresent,
        k.flagged24h,
        k.unlocated,
      ],
      [6, 1, 4, 3, 9, 4, 1, 1],
    );
    expect(data.planning, isTrue);
  });

  test('sans planning : présence seule', () {
    final data = buildLiveData(
      sites: sites,
      employees: employees,
      punches: punches,
      shifts: null,
      rules: null,
      now: now,
    );
    expect(data.planning, isFalse);
    expect(
      data.sites.map((s) => s.status).toSet(),
      {SiteLiveStatus.occupied, SiteLiveStatus.idle},
    );
    expect(bySite(data, 'A').status, SiteLiveStatus.occupied);
    expect(statusLabel(SiteLiveStatus.occupied, planning: false),
        'Agent sur place');
  });

  test('vacations de 24 h : une entrée de 17 h compte encore', () {
    final data = buildLiveData(
      sites: sites,
      employees: employees,
      punches: punches,
      shifts: const [],
      rules: const SupRules(maxShiftHours: 24),
      now: now,
    );
    expect(bySite(data, 'A').present, 2);
  });

  test('seuil d\'absence inférieur à la tolérance : pas d\'incohérence', () {
    final data = buildLiveData(
      sites: sites,
      employees: employees,
      punches: const [],
      shifts: [shift('x', 'A', 8, 60, 1)],
      rules: const SupRules(lateToleranceMin: 15, absenceAfterMin: 5),
      now: now,
    );
    expect(bySite(data, 'A').status, SiteLiveStatus.pending);
  });

  test('plage de vacations demandée : J-2 → J+2', () {
    final r = shiftQueryRange(DateTime(2026, 11, 30, 23, 30));
    expect((r.from, r.to), ('2026-11-28', '2026-12-02'));
  });

  test('durées lisibles', () {
    expect(formatElapsed(35), '35 min');
    expect(formatElapsed(120), '2 h');
    expect(formatElapsed(135), '2 h 15');
  });

  test('champs numériques renvoyés en chaîne par l\'API', () {
    final p = SupPunch.fromJson({
      'id': 'p1',
      'employee_id': 'e1',
      'site_id': 's1',
      'type': 'in',
      'punched_at': '2026-11-20T05:02:11.000Z',
      'flagged': true,
      'inside_fence': false,
      'distance_m': '612.4',
    })!;
    expect(p.distanceM, closeTo(612.4, 0.01));
    final alert = SupAlert(punch: p, agentName: 'Ali');
    expect(alert.reasons, ['Hors zone (612 m)']);
    expect(SupSite.fromJson({'id': 's', 'name': 'X', 'radius_m': '150'})!.radiusM,
        150);
  });
}

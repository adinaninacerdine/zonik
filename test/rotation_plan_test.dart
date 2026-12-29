import 'package:flutter_test/flutter_test.dart';
import 'package:zonik/features/supervisor/rotation_plan.dart';

void main() {
  test('3 agents, une nuit à couvrir : 2 nuits, 4 repos, aucun trou', () {
    final rest = suggestedRest(agents: 3, slots: 1, agentsPerSlot: 1, run: 2);
    expect(rest, 4);
    final grid =
        rollingGrid(agents: 3, slots: const ['N'], run: 2, rest: rest);
    expect(grid[0], ['N', 'N', null, null, null, null]);
    expect(grid[1], [null, null, 'N', 'N', null, null]);
    expect(daysWithGap(grid, const {'N': 1}), 0);
  });

  test('jour et nuit à 3 agents : J N repos', () {
    final rest = suggestedRest(agents: 3, slots: 2, agentsPerSlot: 1, run: 1);
    expect(rest, 1);
    final grid =
        rollingGrid(agents: 3, slots: const ['J', 'N'], run: 1, rest: rest);
    expect(grid[0], ['J', 'N', null]);
    expect(daysWithGap(grid, const {'J': 1, 'N': 1}), 0);
    final pattern = toPattern(grid, const ['a', 'b', 'c']);
    expect(pattern.first, {
      'J': ['a'],
      'N': ['c'],
    });
    expect(patternAgents(pattern).toSet(), {'a', 'b', 'c'});
  });

  test('pas assez d\'agents : les trous sont comptés', () {
    final grid =
        rollingGrid(agents: 1, slots: const ['N'], run: 2, rest: 2);
    expect(daysWithGap(grid, const {'N': 1}), 2);
  });

  String show(PlanSpan s) => '${ymd(s.from)} ${ymd(s.last)}';

  test('semaine : du lundi au dimanche, même à cheval sur deux mois', () {
    final tuesday = DateTime(2026, 12, 29, 14);
    final week = spanOf(PlanUnit.week, tuesday);
    expect(show(week), '2026-12-28 2027-01-03');
    expect(show(moveSpan(PlanUnit.week, week, 1)), '2027-01-04 2027-01-10');
    expect(show(defaultSpan(PlanUnit.week, tuesday)), show(week));
    // Le vendredi, c'est la semaine suivante qu'on prépare.
    expect(show(defaultSpan(PlanUnit.week, DateTime(2027))),
        '2027-01-04 2027-01-10');
  });

  test('mois : le suivant en fin de mois', () {
    expect(show(defaultSpan(PlanUnit.month, DateTime(2026, 12, 29))),
        '2027-01-01 2027-01-31');
    expect(show(defaultSpan(PlanUnit.month, DateTime(2026, 12, 10))),
        '2026-12-01 2026-12-31');
  });

  test('jours planifiables : pas ceux déjà passés', () {
    final now = DateTime(2026, 12, 29, 13);
    final week = spanOf(PlanUnit.week, now);
    expect(show(plannableSpan(week, now)!), '2026-12-29 2027-01-03');
    expect(plannableSpan(moveSpan(PlanUnit.week, week, -1), now), isNull);
  });

  test('un mois dont une semaine est publiée : il reste les autres jours', () {
    final january = spanOf(PlanUnit.month, DateTime(2027));
    final first = (from: DateTime(2026, 12, 28), last: DateTime(2027, 1, 3));
    final third = (from: DateTime(2027, 1, 11), last: DateTime(2027, 1, 17));
    expect(uncovered(january, [third, first]).map(show),
        ['2027-01-04 2027-01-10', '2027-01-18 2027-01-31']);
    expect(uncovered(january, [january]), isEmpty);
    expect(uncovered(january, const []).map(show), [show(january)]);
  });
}

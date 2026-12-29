/// Calculs du planning (semaine ou mois), sans écran ni réseau (testés dans
/// test/rotation_plan_test.dart). Même modèle que le tableau de bord : un
/// cycle est une grille « agents × jours », chaque case vaut un créneau du
/// poste ou le repos.
library;

String _two(int n) => n.toString().padLeft(2, '0');

/// Date sans heure, au format attendu par le serveur.
String ymd(DateTime d) => '${d.year}-${_two(d.month)}-${_two(d.day)}';

/// Période de planning : du jour [from] au jour [last] compris.
typedef PlanSpan = ({DateTime from, DateTime last});

/// Planifier à la semaine (lundi à dimanche) ou au mois.
enum PlanUnit { week, month }

/// Semaine ou mois qui contient [day].
PlanSpan spanOf(PlanUnit unit, DateTime day) => switch (unit) {
      PlanUnit.week => (
          from: DateTime(day.year, day.month, day.day - (day.weekday - 1)),
          last: DateTime(day.year, day.month, day.day - (day.weekday - 1) + 6),
        ),
      PlanUnit.month => (
          from: DateTime(day.year, day.month),
          last: DateTime(day.year, day.month + 1, 0),
        ),
    };

/// Période suivante (delta 1) ou précédente (delta -1).
PlanSpan moveSpan(PlanUnit unit, PlanSpan span, int delta) => spanOf(
      unit,
      unit == PlanUnit.week
          ? DateTime(span.from.year, span.from.month, span.from.day + 7 * delta)
          : DateTime(span.from.year, span.from.month + delta),
    );

/// Période proposée à l'ouverture : celle en cours, ou la suivante quand on
/// arrive au bout (dès le vendredi, ou après le 24 du mois).
PlanSpan defaultSpan(PlanUnit unit, DateTime now) {
  final current = spanOf(unit, now);
  final ending = unit == PlanUnit.week ? now.weekday >= 5 : now.day > 24;
  return ending ? moveSpan(unit, current, 1) : current;
}

/// Jours encore planifiables : à partir d'aujourd'hui si la période est en
/// cours, toute la période si elle est à venir, null si elle est passée.
PlanSpan? plannableSpan(PlanSpan span, DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  if (today.isAfter(span.last)) return null;
  return (from: today.isAfter(span.from) ? today : span.from, last: span.last);
}

/// Ce qui reste de [span] une fois retirées les périodes [taken]. Sert à ne
/// pas toucher aux jours déjà publiés, et à publier le reste d'un mois dont
/// une semaine l'est déjà.
List<PlanSpan> uncovered(PlanSpan span, List<PlanSpan> taken) {
  final sorted = [...taken]..sort((a, b) => a.from.compareTo(b.from));
  final out = <PlanSpan>[];
  var cursor = span.from;
  for (final t in sorted) {
    if (t.last.isBefore(cursor) || t.from.isAfter(span.last)) continue;
    if (t.from.isAfter(cursor)) {
      out.add((
        from: cursor,
        last: DateTime(t.from.year, t.from.month, t.from.day - 1),
      ));
    }
    cursor = DateTime(t.last.year, t.last.month, t.last.day + 1);
  }
  if (!cursor.isAfter(span.last)) out.add((from: cursor, last: span.last));
  return out;
}

/// Jours de repos qui font juste tourner l'équipe : chaque créneau est tenu
/// tous les jours et personne ne travaille plus que nécessaire. 0 s'il n'y a
/// pas assez d'agents pour souffler.
int suggestedRest({
  required int agents,
  required int slots,
  required int agentsPerSlot,
  required int run,
}) {
  if (agents <= 0 || slots <= 0 || agentsPerSlot <= 0) return 0;
  final rest = run * (agents ~/ agentsPerSlot - slots);
  return rest < 0 ? 0 : rest;
}

/// Roulement : chaque agent fait [run] jours sur chaque créneau, puis [rest]
/// jours de repos ; les agents sont décalés pour se relayer. Résultat :
/// grille[agent][jour du cycle] = créneau, ou null pour le repos.
List<List<String?>> rollingGrid({
  required int agents,
  required List<String> slots,
  required int run,
  required int rest,
}) {
  final sequence = <String?>[
    for (final slot in slots)
      for (var i = 0; i < run; i++) slot,
    for (var i = 0; i < rest; i++) null,
  ];
  final length = sequence.length;
  if (length == 0 || agents <= 0) return const [];
  return [
    for (var agent = 0; agent < agents; agent++)
      [
        for (var day = 0; day < length; day++)
          sequence[(day - (agent * length) ~/ agents) % length],
      ],
  ];
}

/// Forme attendue par le serveur : pour chaque jour du cycle, les agents de
/// chaque créneau.
List<Map<String, List<String>>> toPattern(
  List<List<String?>> grid,
  List<String> agentIds,
) {
  if (grid.isEmpty) return const [];
  return [
    for (var day = 0; day < grid.first.length; day++) _day(grid, agentIds, day),
  ];
}

Map<String, List<String>> _day(
  List<List<String?>> grid,
  List<String> agentIds,
  int day,
) {
  final out = <String, List<String>>{};
  for (var a = 0; a < grid.length; a++) {
    final slot = grid[a][day];
    if (slot != null) (out[slot] ??= <String>[]).add(agentIds[a]);
  }
  return out;
}

/// Agents d'un cycle enregistré, dans l'ordre où ils apparaissent.
List<String> patternAgents(List<Map<String, List<String>>> pattern) {
  final out = <String>[];
  for (final day in pattern) {
    for (final ids in day.values) {
      for (final id in ids) {
        if (!out.contains(id)) out.add(id);
      }
    }
  }
  return out;
}

/// Nombre de jours du cycle où il manque au moins un agent.
int daysWithGap(List<List<String?>> grid, Map<String, int> required) {
  if (grid.isEmpty) return 0;
  var gaps = 0;
  for (var day = 0; day < grid.first.length; day++) {
    final short = required.entries.any(
      (need) => grid.where((row) => row[day] == need.key).length < need.value,
    );
    if (short) gaps++;
  }
  return gaps;
}

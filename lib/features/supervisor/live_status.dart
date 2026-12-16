import 'dart:math' as math;

import 'supervisor_models.dart';

/// État de chaque site à l'instant T, calculé à partir des sites, agents,
/// pointages récents et vacations. Même logique que la carte des postes du
/// tableau de bord web (src/lib/live-map.ts) : garder les deux alignées.
///
/// Avec le planning, un site est comparé à son besoin (agents requis sur les
/// vacations en cours). Sans planning, on retombe sur la présence seule.

/// Statuts, du plus urgent au plus calme : l'index sert d'ordre de tri.
enum SiteLiveStatus {
  /// Personne, seuil d'absence dépassé : poste non couvert.
  uncovered,

  /// Personne, tolérance de retard dépassée.
  lateArrival,

  /// Quelqu'un est là, mais moins que le besoin.
  partial,

  /// Personne encore, vacation tout juste commencée (dans la tolérance).
  pending,

  /// Besoin couvert.
  covered,

  /// Agent pointé sur place sans vacation en cours (ou sans planning).
  occupied,

  /// Aucune vacation en cours et personne sur place.
  idle,
}

/// Sites qui demandent une action du superviseur.
const toHandleStatuses = {
  SiteLiveStatus.uncovered,
  SiteLiveStatus.lateArrival,
  SiteLiveStatus.partial,
};

/// Fenêtre de pointages à charger : assez large pour une vacation de 24 h.
const punchWindow = Duration(hours: 36);

/// Valeurs de repli quand les règles du tenant ne sont pas disponibles.
const _defaultLateToleranceMin = 10;
const _defaultAbsenceAfterMin = 60;
const _defaultMaxShiftHours = 12.0;

/// Marge au-delà de la durée max d'une vacation avant d'ignorer une entrée
/// restée sans sortie.
const _presenceMarginHours = 4;

class AgentOnSite {
  const AgentOnSite({
    required this.employeeId,
    required this.fullName,
    this.matricule,
    required this.planned,
    this.role,
    this.postName,
    required this.present,
    this.since,
    this.flagged = false,
    this.elsewhere,
  });

  final String employeeId;
  final String fullName;
  final String? matricule;

  /// Affecté à une vacation en cours de ce site.
  final bool planned;
  final String? role;
  final String? postName;

  /// Pointé « entrée » sur ce site, sans sortie depuis.
  final bool present;
  final DateTime? since;

  /// L'entrée en cours est signalée (hors zone, visage…).
  final bool flagged;

  /// Attendu ici mais pointé sur un autre site (nom du site).
  final String? elsewhere;
}

class SiteLive {
  const SiteLive({
    required this.site,
    required this.status,
    required this.required,
    required this.present,
    required this.agents,
    required this.currentShifts,
    this.nextShift,
    this.elapsedMin,
    this.flagged24h = 0,
  });

  final SupSite site;
  final SiteLiveStatus status;

  /// Agents requis sur les vacations en cours (0 = pas de vacation).
  final int required;

  /// Agents actuellement pointés sur le site.
  final int present;
  final List<AgentOnSite> agents;
  final List<SupShift> currentShifts;
  final SupShift? nextShift;

  /// Minutes depuis le début de la plus ancienne vacation en cours, quand le
  /// besoin n'est pas couvert.
  final int? elapsedMin;

  /// Pointages signalés sur ce site depuis 24 h.
  final int flagged24h;

  bool get located => site.located;
}

class LiveKpis {
  const LiveKpis({
    required this.plannedSites,
    required this.coveredSites,
    required this.toHandle,
    required this.occupiedSites,
    required this.totalSites,
    required this.agentsPresent,
    required this.flagged24h,
    required this.unlocated,
  });

  final int plannedSites;
  final int coveredSites;
  final int toHandle;
  final int occupiedSites;
  final int totalSites;
  final int agentsPresent;
  final int flagged24h;
  final int unlocated;
}

class LiveData {
  const LiveData({
    required this.sites,
    required this.planning,
    required this.kpis,
    required this.computedAt,
  });

  final List<SiteLive> sites;

  /// false = planning indisponible : statuts basés sur la présence seule.
  final bool planning;
  final LiveKpis kpis;
  final DateTime computedAt;
}

String _ymd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Plage (YYYY-MM-DD, fin exclue) à demander pour les vacations : J-2 → J+2.
/// Couvre les vacations de nuit commencées la veille, la prochaine vacation
/// et tout écart de fuseau. Le tri en cours / à venir se fait ensuite sur les
/// instants exacts.
({String from, String to}) shiftQueryRange(DateTime now) {
  final local = now.toLocal();
  return (
    from: _ymd(local.subtract(const Duration(days: 2))),
    to: _ymd(local.add(const Duration(days: 2))),
  );
}

class _Presence {
  const _Presence(this.siteId, this.since, this.flagged);
  final String siteId;
  final DateTime since;
  final bool flagged;
}

/// Présence actuelle par agent : son dernier pointage est une entrée sur un
/// site, pas trop ancienne (une entrée sans sortie finit par ne plus compter).
Map<String, _Presence> _currentPresence(
  List<SupPunch> punches,
  DateTime now,
  Duration maxAge,
) {
  final last = <String, SupPunch>{};
  for (final p in punches) {
    final prev = last[p.employeeId];
    if (prev == null || prev.punchedAt.isBefore(p.punchedAt)) {
      last[p.employeeId] = p;
    }
  }
  final presence = <String, _Presence>{};
  last.forEach((employeeId, p) {
    if (p.type != 'in' || p.siteId == null) return;
    if (now.difference(p.punchedAt) > maxAge) return;
    presence[employeeId] = _Presence(p.siteId!, p.punchedAt, p.flagged);
  });
  return presence;
}

LiveData buildLiveData({
  required List<SupSite> sites,
  required List<SupEmployee> employees,
  required List<SupPunch> punches,

  /// null = planning indisponible.
  required List<SupShift>? shifts,
  required SupRules? rules,
  required DateTime now,
}) {
  final planning = shifts != null;
  final lateTolerance = rules?.lateToleranceMin ?? _defaultLateToleranceMin;
  final absenceAfter =
      math.max(rules?.absenceAfterMin ?? _defaultAbsenceAfterMin, lateTolerance);
  final maxShiftHours = rules?.maxShiftHours ?? _defaultMaxShiftHours;
  final maxPresence = Duration(
    minutes: (math.min(maxShiftHours + _presenceMarginHours,
                punchWindow.inHours.toDouble()) *
            60)
        .round(),
  );

  final employeeById = {for (final e in employees) e.id: e};
  final siteNames = {for (final s in sites) s.id: s.name};

  final presence = _currentPresence(punches, now, maxPresence);
  final presentBySite = <String, List<String>>{};
  presence.forEach((employeeId, p) {
    presentBySite.putIfAbsent(p.siteId, () => []).add(employeeId);
  });

  final flaggedBySite = <String, int>{};
  var flaggedTotal = 0;
  for (final p in punches) {
    if (!p.flagged) continue;
    if (now.difference(p.punchedAt) > const Duration(hours: 24)) continue;
    flaggedTotal++;
    final siteId = p.siteId;
    if (siteId != null) flaggedBySite[siteId] = (flaggedBySite[siteId] ?? 0) + 1;
  }

  final currentBySite = <String, List<SupShift>>{};
  final nextBySite = <String, SupShift>{};
  for (final shift in shifts ?? const <SupShift>[]) {
    if (shift.status == 'cancelled') continue;
    if (!shift.startsAt.isAfter(now) && now.isBefore(shift.endsAt)) {
      currentBySite.putIfAbsent(shift.siteId, () => []).add(shift);
    } else if (shift.startsAt.isAfter(now)) {
      final next = nextBySite[shift.siteId];
      if (next == null || next.startsAt.isAfter(shift.startsAt)) {
        nextBySite[shift.siteId] = shift;
      }
    }
  }

  final live = <SiteLive>[];
  for (final site in sites) {
    final current = [...?currentBySite[site.id]]
      ..sort((a, b) => a.startsAt.compareTo(b.startsAt));
    final required = current.fold<int>(0, (sum, s) => sum + s.agentsRequired);
    final hereIds = presentBySite[site.id] ?? const <String>[];
    final present = hereIds.length;

    final agents = <AgentOnSite>[];
    final seen = <String>{};
    for (final shift in current) {
      for (final a in shift.assignments) {
        if (!a.expected || !seen.add(a.employeeId)) continue;
        final p = presence[a.employeeId];
        final here = p?.siteId == site.id;
        agents.add(AgentOnSite(
          employeeId: a.employeeId,
          fullName: a.fullName,
          matricule: employeeById[a.employeeId]?.matricule,
          planned: true,
          role: a.role,
          postName: shift.postName,
          present: here,
          since: here ? p!.since : null,
          flagged: here && p!.flagged,
          elsewhere: p != null && !here
              ? (siteNames[p.siteId] ?? 'un autre site')
              : null,
        ));
      }
    }
    for (final employeeId in hereIds) {
      if (!seen.add(employeeId)) continue;
      final employee = employeeById[employeeId];
      final p = presence[employeeId]!;
      agents.add(AgentOnSite(
        employeeId: employeeId,
        fullName: employee?.fullName ?? 'Agent inconnu',
        matricule: employee?.matricule,
        planned: false,
        present: true,
        since: p.since,
        flagged: p.flagged,
      ));
    }
    // Manquants d'abord (c'est eux qu'on cherche), puis présents planifiés,
    // puis présents non planifiés.
    int rank(AgentOnSite a) => a.planned ? (a.present ? 1 : 0) : 2;
    agents.sort((a, b) {
      final r = rank(a) - rank(b);
      return r != 0 ? r : a.fullName.compareTo(b.fullName);
    });

    SiteLiveStatus status;
    int? elapsedMin;
    if (required > 0) {
      final elapsed = math.max(0, now.difference(current.first.startsAt).inMinutes);
      if (present >= required) {
        status = SiteLiveStatus.covered;
      } else {
        elapsedMin = elapsed;
        if (present > 0) {
          status = SiteLiveStatus.partial;
        } else if (elapsed <= lateTolerance) {
          status = SiteLiveStatus.pending;
        } else if (elapsed <= absenceAfter) {
          status = SiteLiveStatus.lateArrival;
        } else {
          status = SiteLiveStatus.uncovered;
        }
      }
    } else {
      status = present > 0 ? SiteLiveStatus.occupied : SiteLiveStatus.idle;
    }

    live.add(SiteLive(
      site: site,
      status: status,
      required: required,
      present: present,
      agents: agents,
      currentShifts: current,
      nextShift: nextBySite[site.id],
      elapsedMin: elapsedMin,
      flagged24h: flaggedBySite[site.id] ?? 0,
    ));
  }

  live.sort((a, b) {
    final s = a.status.index - b.status.index;
    return s != 0 ? s : a.site.name.compareTo(b.site.name);
  });

  return LiveData(
    sites: live,
    planning: planning,
    kpis: LiveKpis(
      plannedSites: live.where((s) => s.required > 0).length,
      coveredSites: live.where((s) => s.status == SiteLiveStatus.covered).length,
      toHandle: live.where((s) => toHandleStatuses.contains(s.status)).length,
      occupiedSites: live.where((s) => s.present > 0).length,
      totalSites: live.length,
      agentsPresent: presence.length,
      flagged24h: flaggedTotal,
      unlocated: live.where((s) => !s.located).length,
    ),
    computedAt: now,
  );
}

/// Libellé du statut ; sans planning, seule la présence a un sens.
String statusLabel(SiteLiveStatus status, {required bool planning}) {
  if (!planning) {
    if (status == SiteLiveStatus.occupied) return 'Agent sur place';
    if (status == SiteLiveStatus.idle) return 'Personne';
  }
  return switch (status) {
    SiteLiveStatus.covered => 'Couvert',
    SiteLiveStatus.partial => 'Sous-effectif',
    SiteLiveStatus.pending => 'Prise de poste',
    SiteLiveStatus.lateArrival => 'En retard',
    SiteLiveStatus.uncovered => 'Non couvert',
    SiteLiveStatus.occupied => 'Hors vacation',
    SiteLiveStatus.idle => 'Aucune vacation',
  };
}

/// Texte de la pastille : « 1/2 » avec un besoin, sinon l'effectif présent.
String markerText(SiteLive site) {
  if (site.required > 0) return '${site.present}/${site.required}';
  return site.present > 0 ? '${site.present}' : '–';
}

/// 35 → « 35 min » ; 135 → « 2 h 15 ».
String formatElapsed(int minutes) {
  if (minutes < 60) return '$minutes min';
  final h = minutes ~/ 60;
  final m = minutes % 60;
  return m == 0 ? '$h h' : '$h h ${m.toString().padLeft(2, '0')}';
}

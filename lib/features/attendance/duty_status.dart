import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/brand.dart';

/// L'agent est-il pointé en ce moment ?
enum DutyState {
  /// Dernier pointage = une arrivée récente : il est en poste.
  onDuty,

  /// Dernier pointage = un départ, ou aucun pointage.
  offDuty,

  /// Arrivée trop ancienne sans départ : le départ a été oublié.
  missedOut,
}

/// Au-delà de cette durée sans départ, on considère le départ oublié
/// (les vacations les plus longues font 12 h, avec de la marge).
const maxDutyDuration = Duration(hours: 16);

class DutyStatus {
  const DutyStatus({required this.state, this.since, this.siteName, this.lastOutAt});

  final DutyState state;

  /// Heure de l'arrivée (onDuty, missedOut).
  final DateTime? since;

  /// Site de l'arrivée, s'il est connu.
  final String? siteName;

  /// Heure du dernier départ (offDuty), s'il y en a un.
  final DateTime? lastOutAt;

  bool get onDuty => state == DutyState.onDuty;
}

/// Déduit l'état du dernier pointage valable. Fonction pure, testée dans
/// test/duty_status_test.dart. [lastType] vaut 'in', 'out' ou null (aucun
/// pointage) ; les pointages refusés par le serveur doivent être écartés
/// par l'appelant.
DutyStatus resolveDuty({
  required String? lastType,
  required DateTime? lastAt,
  required DateTime now,
  String? siteName,
}) {
  if (lastType == null || lastAt == null) {
    return const DutyStatus(state: DutyState.offDuty);
  }
  if (lastType != 'in') {
    return DutyStatus(state: DutyState.offDuty, lastOutAt: lastAt);
  }
  final site = (siteName == null || siteName.isEmpty) ? null : siteName;
  if (now.difference(lastAt) > maxDutyDuration) {
    return DutyStatus(state: DutyState.missedOut, since: lastAt, siteName: site);
  }
  return DutyStatus(state: DutyState.onDuty, since: lastAt, siteName: site);
}

/// 12 min, 1 h 05, 11 h 40.
String formatDuty(Duration d) {
  final minutes = d.inMinutes < 0 ? 0 : d.inMinutes;
  if (minutes < 60) return '$minutes min';
  return '${minutes ~/ 60} h ${(minutes % 60).toString().padLeft(2, '0')}';
}

/// « 11:35 » pour aujourd'hui, « hier 22:04 », sinon « 29/11 22:04 ».
String formatDutyTime(DateTime at, DateTime now) {
  final hm = DateFormat('HH:mm').format(at);
  final day = DateTime(at.year, at.month, at.day);
  final today = DateTime(now.year, now.month, now.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return hm;
  if (diff == 1) return 'hier $hm';
  return '${DateFormat('dd/MM').format(at)} $hm';
}

/// Grande carte d'état en haut de l'accueil : « En poste » ou « Hors poste ».
class DutyCard extends StatelessWidget {
  const DutyCard({super.key, required this.status, required this.now});

  final DutyStatus status;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final offDuty = status.state == DutyState.offDuty;
    final _Look look = switch (status.state) {
      DutyState.onDuty => _Look(
          title: 'En poste',
          detail: [
            'Depuis ${formatDutyTime(status.since!, now)}',
            formatDuty(now.difference(status.since!)),
            ?status.siteName,
          ].join(' · '),
          background: Brand.ink,
          titleColor: Colors.white,
          detailColor: const Color(0xFFB0BBD4),
          dot: Brand.lime,
          icon: Icons.check_rounded,
        ),
      DutyState.missedOut => _Look(
          title: 'Départ non pointé',
          detail: 'Arrivée du ${formatDutyTime(status.since!, now)} sans départ. '
              'Pointez votre départ, ou une nouvelle arrivée.',
          background: const Color(0xFFFDE8C2),
          titleColor: const Color(0xFF6B3F00),
          detailColor: const Color(0xFF6B3F00),
          dot: const Color(0xFFC77700),
          icon: Icons.priority_high_rounded,
        ),
      DutyState.offDuty => _Look(
          title: 'Hors poste',
          detail: status.lastOutAt == null
              ? 'Pointez votre arrivée en prenant votre poste.'
              : 'Dernier départ : ${formatDutyTime(status.lastOutAt!, now)}.',
          background: Colors.white,
          titleColor: Brand.ink,
          detailColor: const Color(0xFF4F5870),
          dot: const Color(0xFFC3C9D8),
          icon: Icons.remove_rounded,
        ),
    };

    return Semantics(
      label: '${look.title}. ${look.detail}',
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 300),
        margin: const EdgeInsets.fromLTRB(16, 4, 16, 12),
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
        decoration: BoxDecoration(
          color: look.background,
          borderRadius: BorderRadius.circular(20),
          border: offDuty
              ? Border.all(color: const Color(0x1F0A0F1F))
              : null,
        ),
        child: Row(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(color: look.dot, shape: BoxShape.circle),
              child: Icon(
                look.icon,
                size: 28,
                color: offDuty ? Colors.white : Brand.ink,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    look.title,
                    style: TextStyle(
                      color: look.titleColor,
                      fontFamily: Brand.fontFamily,
                      fontWeight: FontWeight.w800,
                      fontSize: 22,
                      letterSpacing: -0.4,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    look.detail,
                    style: TextStyle(color: look.detailColor, fontSize: 14, height: 1.35),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Habillage de la carte pour un état donné.
class _Look {
  const _Look({
    required this.title,
    required this.detail,
    required this.background,
    required this.titleColor,
    required this.detailColor,
    required this.dot,
    required this.icon,
  });

  final String title;
  final String detail;
  final Color background;
  final Color titleColor;
  final Color detailColor;
  final Color dot;
  final IconData icon;
}

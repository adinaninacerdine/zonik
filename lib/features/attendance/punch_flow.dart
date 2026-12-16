import 'package:flutter/foundation.dart';

import '../liveness/liveness_screen.dart';
import 'geofence.dart';

/// Où en est la recherche de position pendant le scan du visage.
sealed class PositionStatus {
  const PositionStatus();
}

/// GPS en cours.
class PositionSearching extends PositionStatus {
  const PositionSearching();
}

/// Position obtenue et contrôle de zone fait sur le téléphone.
class PositionFound extends PositionStatus {
  const PositionFound(this.zone);

  final ZoneCheck zone;
}

/// Pas de position (GPS coupé, autorisation refusée, aucun signal).
class PositionFailed extends PositionStatus {
  const PositionFailed(this.message);

  final String message;
}

/// Texte de la ligne « Position » de l'écran de scan.
String positionLine(PositionStatus status) => switch (status) {
      PositionSearching() => 'recherche…',
      PositionFailed() => 'introuvable',
      PositionFound(:final zone) when zone.inZone == true =>
        'dans la zone, à ${formatDistance(zone.distanceM)}',
      PositionFound(:final zone) when zone.inZone == false =>
        'hors zone, à ${formatDistance(zone.distanceM)}',
      PositionFound() => 'relevée',
    };

/// 412 m, 1.2 km.
String formatDistance(double? meters) {
  if (meters == null) return '?';
  if (meters >= 1000) return '${(meters / 1000).toStringAsFixed(1)} km';
  return '${meters.round()} m';
}

/// Ce que l'écran de scan affiche en plus du visage pendant un pointage,
/// et ce qu'il fait une fois le visage validé.
class PunchPreview {
  const PunchPreview({
    required this.title,
    required this.position,
    required this.time,
    required this.onVerified,
    this.timeNote,
  });

  /// « Arrivée » ou « Départ ».
  final String title;

  /// Recherche de position lancée en même temps que la caméra.
  final ValueListenable<PositionStatus> position;

  /// Heure du pointage (HH:mm).
  final String time;

  /// « vérifiée », « décalée de 12 min », ou null si jamais synchronisé.
  final String? timeNote;

  /// Appelé quand le visage est validé et la position trouvée : enregistre
  /// le pointage puis remplace l'écran de scan par l'écran de résultat.
  final Future<void> Function(LivenessResult result) onVerified;
}

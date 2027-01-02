import 'package:flutter/material.dart';

import 'incident_models.dart';

/// Image et couleur de chaque signalement, les mêmes chez l'agent et chez le
/// superviseur.
extension IncidentStyle on IncidentKind {
  IconData get icon => switch (this) {
        IncidentKind.intrusion => Icons.directions_run,
        IncidentKind.breakdown => Icons.build,
        IncidentKind.sick => Icons.medical_services,
        IncidentKind.other => Icons.campaign,
      };

  Color get color => switch (this) {
        IncidentKind.intrusion => const Color(0xFFC62828),
        IncidentKind.breakdown => const Color(0xFFB45309),
        IncidentKind.sick => const Color(0xFF0369A1),
        IncidentKind.other => const Color(0xFF4F5870),
      };
}

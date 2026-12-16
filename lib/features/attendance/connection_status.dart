import 'package:flutter/material.dart';

/// Ce que l'agent doit savoir de sa connexion, d'un coup d'œil.
enum ConnectionLevel {
  /// Réseau présent et dernier échange avec le serveur réussi.
  online,

  /// Des pointages sont en train de partir.
  sending,

  /// Pas de réseau : on peut pointer, l'envoi se fera au retour du réseau.
  offline,

  /// Réseau présent mais le serveur ne répond pas (ou a répondu une erreur).
  serverDown,

  /// Le serveur a refusé la session : l'agent doit se reconnecter.
  sessionExpired,
}

/// Choisit l'état à afficher. Fonction pure : testée dans
/// test/connection_status_test.dart.
ConnectionLevel resolveConnection({
  required bool hasNetwork,
  required bool needsReauth,
  required bool syncRunning,
  required bool hasSyncError,
  required int pending,
}) {
  if (needsReauth) return ConnectionLevel.sessionExpired;
  if (!hasNetwork) return ConnectionLevel.offline;
  if (syncRunning && pending > 0) return ConnectionLevel.sending;
  if (hasSyncError) return ConnectionLevel.serverDown;
  return ConnectionLevel.online;
}

extension ConnectionLevelText on ConnectionLevel {
  String get label => switch (this) {
        ConnectionLevel.online => 'En ligne',
        ConnectionLevel.sending => 'Envoi…',
        ConnectionLevel.offline => 'Hors ligne',
        ConnectionLevel.serverDown => 'Serveur injoignable',
        ConnectionLevel.sessionExpired => 'Session expirée',
      };

  /// Couleur du point et du texte.
  Color get color => switch (this) {
        ConnectionLevel.online => const Color(0xFF1C8A5C),
        ConnectionLevel.sending => const Color(0xFF2F6FDB),
        ConnectionLevel.offline => const Color(0xFF9A5B00),
        ConnectionLevel.serverDown => const Color(0xFF9A5B00),
        ConnectionLevel.sessionExpired => const Color(0xFFC2333A),
      };

  /// Fond de la pastille.
  Color get background => switch (this) {
        ConnectionLevel.online => const Color(0xFFDDF5E8),
        ConnectionLevel.sending => const Color(0xFFE1EBFC),
        ConnectionLevel.offline => const Color(0xFFFDE8C2),
        ConnectionLevel.serverDown => const Color(0xFFFDE8C2),
        ConnectionLevel.sessionExpired => const Color(0xFFFBE0E1),
      };
}

/// Pastille d'état affichée dans la barre du haut de l'accueil.
class ConnectionPill extends StatelessWidget {
  const ConnectionPill({super.key, required this.level});

  final ConnectionLevel level;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Connexion : ${level.label}',
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 250),
        padding: const EdgeInsets.fromLTRB(10, 5, 12, 5),
        decoration: BoxDecoration(
          color: level.background,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (level == ConnectionLevel.sending)
              SizedBox(
                width: 10,
                height: 10,
                child: CircularProgressIndicator(strokeWidth: 2, color: level.color),
              )
            else
              Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(color: level.color, shape: BoxShape.circle),
              ),
            const SizedBox(width: 7),
            Text(
              level.label,
              style: TextStyle(
                color: level.color,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

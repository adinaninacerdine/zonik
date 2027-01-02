/// QR code de connexion reçu du serveur, prêt à dessiner.
class LoginQr {
  const LoginQr({required this.rows, required this.expiresAt});

  /// Une chaîne par ligne : « 1 » = carré noir.
  final List<String> rows;
  final DateTime expiresAt;

  static LoginQr? fromJson(Map<String, dynamic> json) {
    final raw = json['matrix'];
    final expires = DateTime.tryParse(json['expiresAt']?.toString() ?? '');
    if (raw is! List || raw.isEmpty || expires == null) return null;
    final rows = [for (final r in raw) r.toString()];
    // Un QR est carré : une ligne trop courte donnerait un code illisible.
    if (rows.any((r) => r.length != rows.length)) return null;
    return LoginQr(rows: rows, expiresAt: expires.toLocal());
  }
}

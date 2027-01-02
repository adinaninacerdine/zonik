/// QR code de connexion, affiché par le superviseur depuis la fiche de
/// l'agent : « zonik:connexion:… ». Il sert une fois et dure 15 minutes.
const kLoginQrPrefix = 'zonik:connexion:';

final _codePattern = RegExp(r'^[A-Za-z0-9_-]{20,120}$');

/// Code contenu dans le QR, ou null si ce n'en est pas un.
String? parseLoginQr(String? text) {
  final raw = (text ?? '').trim();
  if (!raw.startsWith(kLoginQrPrefix)) return null;
  final code = raw.substring(kLoginQrPrefix.length);
  return _codePattern.hasMatch(code) ? code : null;
}

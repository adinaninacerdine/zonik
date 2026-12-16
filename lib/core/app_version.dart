import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// Version installée, lue une fois au démarrage (main) dans l'APK : versionName
/// et versionCode, tirés de `version:` dans pubspec.yaml. Sert à l'afficher
/// dans l'app et à l'annoncer au serveur, qui la montre sur le tableau de bord.
abstract final class AppVersion {
  static String? _name;
  static String? _build;

  /// À appeler avant runApp. Ne lève jamais : sans version, l'app tourne quand même.
  static Future<void> load() async {
    try {
      final info = await PackageInfo.fromPlatform();
      _name = info.version;
      _build = info.buildNumber;
    } catch (_) {
      // Version inconnue : rien n'est affiché ni envoyé.
    }
  }

  /// « 1.8.1 », ou null si elle n'a pas pu être lue.
  static String? get name => _name;

  /// « 1.8.1+11 » : ce que l'app annonce au serveur (en-tête X-App-Version).
  static String? get header {
    final name = _name;
    final build = _build;
    if (name == null || name.isEmpty) return null;
    return build == null || build.isEmpty ? name : '$name+$build';
  }
}

/// « v1.8.1 », discret, à côté d'un titre. Rien si la version est inconnue.
class AppVersionLabel extends StatelessWidget {
  const AppVersionLabel({super.key});

  @override
  Widget build(BuildContext context) {
    final name = AppVersion.name;
    if (name == null) return const SizedBox.shrink();
    return Text(
      'v$name',
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w500,
        color: Colors.grey.shade600,
      ),
    );
  }
}

/// « Zonik 1.3.0 (4) » : la version installée, sur l'écran de connexion.
class AppVersionText extends StatelessWidget {
  const AppVersionText({super.key});

  static final Future<PackageInfo> _info = PackageInfo.fromPlatform();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<PackageInfo>(
      future: _info,
      builder: (context, snapshot) {
        final info = snapshot.data;
        if (info == null) return const SizedBox(height: 16);
        return Text(
          'Zonik ${info.version} (${info.buildNumber})',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
        );
      },
    );
  }
}

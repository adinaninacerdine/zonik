import 'package:flutter/material.dart';

/// Identité Zonik (piste « Balise ») : encre profonde + un seul accent, le
/// lime. Le lime ne sert qu'en aplat ou sur fond sombre, jamais en texte sur
/// fond clair (illisible). Mêmes valeurs que le tableau de bord web.
abstract final class Brand {
  static const ink = Color(0xFF0A0F1F);
  static const lime = Color(0xFFC6F432);
  static const limeSoft = Color(0xFFE4F9A0);
  static const night = Color(0xFF1B2340);
  static const mist = Color(0xFFF1F3F8);
  static const slate = Color(0xFF4F5870);

  /// Police de la marque (assets/fonts), réservée aux titres et au logo.
  static const fontFamily = 'Sora';
}

/// Thème de l'app : boutons encre à texte lime, fond brume, titres en Sora.
ThemeData zonikTheme() {
  final scheme = ColorScheme.fromSeed(seedColor: Brand.ink).copyWith(
    primary: Brand.ink,
    onPrimary: Brand.lime,
    primaryContainer: Brand.lime,
    onPrimaryContainer: Brand.ink,
    secondary: Brand.night,
    onSecondary: Colors.white,
    secondaryContainer: Brand.limeSoft,
    onSecondaryContainer: Brand.ink,
    surface: Colors.white,
    onSurface: Brand.ink,
  );
  final base = ThemeData(useMaterial3: true, colorScheme: scheme);
  TextStyle? title(TextStyle? style) => style?.copyWith(
        fontFamily: Brand.fontFamily,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.2,
      );
  return base.copyWith(
    scaffoldBackgroundColor: Brand.mist,
    textTheme: base.textTheme.copyWith(
      headlineLarge: title(base.textTheme.headlineLarge),
      headlineMedium: title(base.textTheme.headlineMedium),
      headlineSmall: title(base.textTheme.headlineSmall),
      titleLarge: title(base.textTheme.titleLarge),
    ),
  );
}

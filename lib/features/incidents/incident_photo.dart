import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Réduit une photo pour qu'elle passe sur un réseau faible : 800 points de
/// côté au plus, environ 60 à 90 Ko. Null si elle est illisible.
Uint8List? shrinkPhoto(Uint8List bytes) {
  try {
    // La caméra rend toujours du JPEG : inutile d'essayer les autres formats.
    final decoded = img.decodeJpg(bytes);
    if (decoded == null) return null;
    final upright = img.bakeOrientation(decoded);
    final landscape = upright.width >= upright.height;
    final side = landscape ? upright.width : upright.height;
    final small = side <= 800
        ? upright
        : img.copyResize(upright,
            width: landscape ? 800 : null, height: landscape ? null : 800);
    return Uint8List.fromList(img.encodeJpg(small, quality: 65));
  } catch (_) {
    // Fichier vide ou abîmé : selon le cas, la bibliothèque lève une exception
    // ou une erreur de lecture. Le signalement part sans photo.
    return null;
  }
}

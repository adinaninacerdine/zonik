import 'package:flutter/services.dart';

/// Ouvre le clavier d'appel du téléphone avec le numéro déjà composé. L'agent
/// appuie lui-même sur « Appeler » : aucune autorisation à demander.
class PhoneDialer {
  PhoneDialer._();

  static const _channel = MethodChannel('com.zonik.pointage/phone');

  /// Faux si l'appareil ne sait pas appeler (tablette sans carte SIM).
  static Future<bool> dial(String number) async {
    final clean = number.replaceAll(RegExp(r'[^0-9+]'), '');
    if (clean.isEmpty) return false;
    try {
      return await _channel.invokeMethod<bool>('dial', {'number': clean}) ??
          false;
    } catch (_) {
      return false;
    }
  }
}

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../core/api_client.dart';
import '../../data/database.dart';

/// Où en est le visage de l'agent connecté.
enum FaceState {
  /// Pas encore su (hors ligne au premier lancement) : on ne demande rien.
  unknown,

  /// L'entreprise n'utilise pas la vérification du visage.
  disabled,

  /// Aucun visage enregistré : l'enregistrement est demandé.
  missing,

  /// Enregistré, en attente de la décision du bureau. L'agent peut pointer,
  /// ses pointages portent la mention « visage pas encore validé ».
  pending,

  /// Validé par le bureau.
  validated,

  /// Refusé par le bureau : l'agent doit recommencer.
  rejected,
}

/// Visage de référence de l'agent : la vérité est sur le serveur (c'est le
/// bureau qui valide ou refuse), le téléphone en garde une copie pour vérifier
/// hors ligne. La copie appartient à UN agent : si un autre se connecte sur le
/// même téléphone, elle est effacée — on ne compare jamais le visage de l'un
/// au compte de l'autre.
class FaceRepository {
  FaceRepository({required this.api, required this.storage, this.owner});

  static const _kEmbedding = 'faceEmbedding';
  static const _kStatus = 'faceStatus';
  static const _kOwner = 'faceOwner';

  final ApiClient api;
  final FlutterSecureStorage storage;

  /// Agent connecté (null hors session).
  final Owner? owner;

  /// Avance à chaque enregistrement : une réponse du serveur demandée AVANT
  /// ne doit pas effacer le visage que l'agent vient d'envoyer.
  int _epoch = 0;

  String? get _ownerKey =>
      owner == null ? null : '${owner!.tenantSlug}/${owner!.matricule}';

  /// Vrai si la copie locale est bien celle de l'agent connecté. Une copie
  /// d'un autre agent est effacée. Une copie sans propriétaire (versions
  /// d'avant la 1.8.3) est attribuée à l'agent connecté, le temps que
  /// [refresh] la remplace par ce que dit le serveur.
  Future<bool> _ownsLocal() async {
    final me = _ownerKey;
    if (me == null) return false;
    final stored = await storage.read(key: _kOwner);
    if (stored == me) return true;
    if (stored == null) {
      await storage.write(key: _kOwner, value: me);
      return true;
    }
    await _clearLocal();
    return false;
  }

  Future<Float32List?> localEmbedding() async {
    if (!await _ownsLocal()) return null;
    final b64 = await storage.read(key: _kEmbedding);
    if (b64 == null) return null;
    final bytes = base64Decode(b64);
    return bytes.buffer.asFloat32List();
  }

  /// État connu du téléphone, sans réseau.
  Future<FaceState> localState() async {
    if (!await _ownsLocal()) return FaceState.unknown;
    return _parse(await storage.read(key: _kStatus));
  }

  /// Demande au serveur où en est le visage et aligne la copie locale.
  /// Sans réseau, rend l'état déjà connu du téléphone.
  Future<FaceState> refresh() async {
    if (_ownerKey == null) return FaceState.unknown;
    await _ownsLocal();
    final epoch = _epoch;
    final Map<String, dynamic> json;
    try {
      json = await api.get('/api/face/profile');
    } catch (_) {
      return localState();
    }
    if (epoch != _epoch) return localState();
    if (json['enabled'] == false) {
      await _clearLocal();
      await _setStatus('disabled');
      return FaceState.disabled;
    }
    final status = json['status']?.toString();
    if (status == 'rejected') {
      await _clearLocal();
      await _setStatus('rejected');
      return FaceState.rejected;
    }
    final list = json['embedding'];
    if (list is List && list.isNotEmpty) {
      final embedding = Float32List.fromList(
          list.map((e) => (e as num).toDouble()).toList());
      final known = status == 'validated' ? 'validated' : 'pending';
      await _storeLocal(embedding, known);
      return _parse(known);
    }
    // Rien sur le serveur : la copie locale, s'il y en a une, ne vaut rien.
    await _clearLocal();
    await _setStatus('missing');
    return FaceState.missing;
  }

  /// Envoie le visage au bureau (en attente jusqu'à sa décision) et le garde
  /// sur le téléphone.
  Future<void> enroll({
    required Float32List embedding,
    required Uint8List photoJpeg,
  }) async {
    await api.post('/api/face/enroll', {
      'embedding': embedding.toList(),
      'photo': base64Encode(photoJpeg),
    });
    _epoch++;
    await _storeLocal(embedding, 'pending');
  }

  FaceState _parse(String? status) {
    switch (status) {
      case 'disabled':
        return FaceState.disabled;
      case 'missing':
        return FaceState.missing;
      case 'pending':
        return FaceState.pending;
      case 'validated':
        return FaceState.validated;
      case 'rejected':
        return FaceState.rejected;
      default:
        return FaceState.unknown;
    }
  }

  Future<void> _setStatus(String status) async {
    final me = _ownerKey;
    if (me != null) await storage.write(key: _kOwner, value: me);
    await storage.write(key: _kStatus, value: status);
  }

  Future<void> _storeLocal(Float32List embedding, String status) async {
    await storage.write(
      key: _kEmbedding,
      value: base64Encode(embedding.buffer.asUint8List()),
    );
    await _setStatus(status);
  }

  Future<void> _clearLocal() async {
    await storage.delete(key: _kEmbedding);
    await storage.delete(key: _kStatus);
    await storage.delete(key: _kOwner);
  }
}

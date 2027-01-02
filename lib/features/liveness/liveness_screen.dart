import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';

import '../../core/brand.dart';
import '../../core/config.dart';
import '../../providers.dart';
import '../attendance/punch_flow.dart';
import '../face/face_service.dart';

enum LivenessMode {
  /// Pointage : clignement + comparaison avec l'empreinte enrôlée.
  verify,

  /// Enrôlement : clignement + capture de l'empreinte de référence.
  enroll,

  /// Téléphone de site : clignement + capture. C'est l'appelant qui cherche à
  /// qui est ce visage, parmi les agents du site.
  identify,
}

/// Résultat de la vérification de présence.
class LivenessResult {
  const LivenessResult({
    required this.alive,
    this.embedding,
    this.faceScore,
    this.faceMatch,
    this.photoJpeg,
    this.samples = const [],
  });

  /// Empreintes capturées (mode identify uniquement).
  final List<Float32List> samples;

  /// Clignement validé par un visage vivant.
  final bool alive;

  /// Empreinte capturée (mode enroll uniquement).
  final Float32List? embedding;

  /// Similarité cosinus avec l'empreinte enrôlée (mode verify,
  /// null si pas d'empreinte de référence ou si le modèle n'a pas chargé).
  final double? faceScore;

  /// true si [faceScore] ≥ seuil. Null si non évaluable.
  final bool? faceMatch;

  /// Photo témoin (frame validée, jointe au pointage pour audit).
  final Uint8List? photoJpeg;
}

/// Vérification de présence : détecte un visage, exige un clignement
/// (anti-photo), puis capture l'empreinte faciale pour vérifier l'identité
/// (mode verify) ou enrôler l'agent (mode enroll).
///
/// Sans [punch] : retourne un [LivenessResult] via Navigator.pop, null si
/// abandon. Avec [punch] (pointage) : affiche aussi la position et l'heure,
/// attend la position, puis passe la main à [PunchPreview.onVerified], qui
/// enregistre le pointage et remplace cet écran par le résultat.
class LivenessScreen extends ConsumerStatefulWidget {
  const LivenessScreen({
    super.key,
    this.mode = LivenessMode.verify,
    this.punch,
    this.enough,
  });

  /// Mode identify : vrai dès que les images prises suffisent (visage reconnu
  /// sans aucun doute). Évite d'attendre les trois captures.
  final bool Function(List<Float32List> samples)? enough;

  final LivenessMode mode;
  final PunchPreview? punch;

  @override
  ConsumerState<LivenessScreen> createState() => _LivenessScreenState();
}

enum _Step { initializing, noFace, waitBlink, eyesClosed, capturing, done, error }

class _LivenessScreenState extends ConsumerState<LivenessScreen>
    with SingleTickerProviderStateMixin {
  CameraController? _controller;

  /// Ligne lime qui balaie le visage pendant l'analyse.
  late final AnimationController _scan = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1500),
  )..repeat(reverse: true);

  /// Résultat de la comparaison d'empreinte (null : pas de référence).
  bool? _faceMatch;

  /// Visage validé, pointage en cours d'enregistrement.
  bool _recording = false;

  /// Délai max d'attente de la position une fois le visage validé (au-delà
  /// du délai GPS, la recherche a forcément abouti ou échoué).
  static const _positionWait = Duration(seconds: 25);
  late final FaceDetector _detector;
  bool _processing = false;
  _Step _step = _Step.initializing;
  String _errorMessage = '';
  int _consecutiveFailures = 0;
  Timer? _timeoutTimer;
  bool _diagLogged = false;
  bool _pathLogged = false;

  FaceService? _faceService;
  Float32List? _reference; // empreinte enrôlée (mode verify)
  final List<Float32List> _samples = [];
  Uint8List? _witness;

  // Dernière frame exploitable, gardée pour l'étape de capture.
  Uint8List? _lastNv21;
  int _lastWidth = 0;
  int _lastHeight = 0;
  int _lastRotationDeg = 0;

  /// Au-delà de N frames consécutives rejetées par ML Kit, on abandonne :
  /// le format caméra de l'appareil est réellement incompatible.
  static const _maxConsecutiveFailures = 10;
  static const _timeout = Duration(seconds: 15);

  /// La capture d'empreinte fait de l'inférence TFLite sur CPU : chaque
  /// échantillon peut prendre plusieurs secondes sur un petit appareil.
  static const _captureTimeout = Duration(seconds: 40);

  /// Frames d'empreinte à capturer après le clignement (moyennées à
  /// l'enrôlement ; meilleur score retenu à la vérification).
  int get _targetSamples => widget.mode == LivenessMode.verify ? 2 : 3;

  static const _orientations = {
    DeviceOrientation.portraitUp: 0,
    DeviceOrientation.landscapeLeft: 90,
    DeviceOrientation.portraitDown: 180,
    DeviceOrientation.landscapeRight: 270,
  };

  @override
  void initState() {
    super.initState();
    _detector = FaceDetector(
      options: FaceDetectorOptions(
        enableClassification: true, // probabilités yeux ouverts/fermés
        performanceMode: FaceDetectorMode.fast,
      ),
    );
    _loadFaceTools();
    _init();
  }

  /// Charge le modèle d'empreinte et la référence. Un échec ne bloque pas
  /// le pointage : on retombe sur le liveness seul (score null, à défaut).
  Future<void> _loadFaceTools() async {
    try {
      _faceService = await ref.read(faceServiceProvider.future);
      if (widget.mode == LivenessMode.verify) {
        _reference = await ref.read(faceRepositoryProvider).localEmbedding();
      }
    } catch (e) {
      debugPrint('face: modèle indisponible ($e)');
    }
  }

  Future<void> _init() async {
    try {
      final cameras = await availableCameras();
      final front = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.front,
        orElse: () => cameras.first,
      );
      final controller = CameraController(
        front,
        ResolutionPreset.low, // suffisant pour la détection, économe
        enableAudio: false,
        imageFormatGroup: Platform.isAndroid
            ? ImageFormatGroup.nv21
            : ImageFormatGroup.bgra8888,
      );
      await controller.initialize();
      if (!mounted) {
        await controller.dispose();
        return;
      }
      _controller = controller;
      setState(() => _step = _Step.noFace);
      await controller.startImageStream(_onImage);
      _timeoutTimer = Timer(_timeout, _onTimeout);
    } on CameraException catch (e) {
      setState(() {
        _step = _Step.error;
        _errorMessage = e.description ?? 'Caméra indisponible.';
      });
    } catch (e) {
      setState(() {
        _step = _Step.error;
        _errorMessage = e.toString();
      });
    }
  }

  void _onTimeout() {
    if (!mounted || _step == _Step.done || _step == _Step.error) return;
    debugPrint('liveness: timeout à l\'étape $_step '
        '(${_samples.length}/$_targetSamples échantillons)');
    _stopStream();
    setState(() {
      _step = _Step.error;
      _errorMessage =
          'Délai dépassé. Placez votre visage bien en face de la caméra, '
          'dans un endroit éclairé, puis réessayez.';
    });
  }

  Future<void> _stopStream() async {
    final controller = _controller;
    if (controller != null && controller.value.isStreamingImages) {
      try {
        await controller.stopImageStream();
      } on CameraException {
        // Déjà arrêté ou caméra perdue : rien à faire.
      }
    }
  }

  Future<void> _retry() async {
    _timeoutTimer?.cancel();
    final old = _controller;
    _controller = null;
    _processing = false;
    _consecutiveFailures = 0;
    _diagLogged = false;
    _pathLogged = false;
    _samples.clear();
    _witness = null;
    setState(() {
      _step = _Step.initializing;
      _errorMessage = '';
    });
    await old?.dispose();
    await _init();
  }

  /// Trace une seule fois ce que la caméra livre réellement (diagnostic
  /// MediaTek : format, plans, strides). Visible via `adb logcat -s flutter`.
  void _logFrameDiagnostics(CameraImage image) {
    if (_diagLogged) return;
    _diagLogged = true;
    final planes = image.planes
        .asMap()
        .entries
        .map((e) =>
            'plane${e.key}{bytesPerRow=${e.value.bytesPerRow}, '
            'bytesPerPixel=${e.value.bytesPerPixel}, '
            'len=${e.value.bytes.length}}')
        .join(' ');
    debugPrint('liveness/diag: group=${image.format.group} '
        'raw=${image.format.raw} planes=${image.planes.length} '
        'size=${image.width}x${image.height} $planes');
  }

  /// Compte une frame inexploitable ; au bout de [_maxConsecutiveFailures]
  /// d'affilée, on abandonne avec un message propre.
  Future<void> _onFrameFailure(String reason) async {
    debugPrint('liveness: frame ignorée ($reason)');
    _consecutiveFailures++;
    if (_consecutiveFailures >= _maxConsecutiveFailures && mounted) {
      _timeoutTimer?.cancel();
      await _stopStream();
      if (mounted) {
        setState(() {
          _step = _Step.error;
          _errorMessage =
              "Impossible d'analyser l'image de la caméra sur cet "
              'appareil. Réessayez ou signalez le problème.';
        });
      }
    }
  }

  Future<void> _onImage(CameraImage image) async {
    if (_processing || _step == _Step.done || _step == _Step.error) return;
    _processing = true;
    try {
      _logFrameDiagnostics(image);
      final inputImage = _toInputImage(image);
      if (inputImage == null) {
        // Format non reconnu : sans compteur, l'écran tournerait en silence
        // jusqu'au timeout sans jamais signaler le vrai problème.
        await _onFrameFailure(
            'format inexploitable: group=${image.format.group} '
            'raw=${image.format.raw} planes=${image.planes.length}');
        return;
      }
      final List<Face> faces;
      try {
        faces = await _detector.processImage(inputImage);
        _consecutiveFailures = 0;
      } on Exception catch (e) {
        // Une frame ratée (format exotique MediaTek, buffer recyclé…) ne
        // doit pas casser le flux : on la saute et on ne s'arrête que si
        // aucune frame ne passe.
        await _onFrameFailure('processImage: $e');
        return;
      }
      if (!mounted || _step == _Step.done) return;

      if (faces.isEmpty) {
        // Pendant la capture on tolère les frames sans visage (l'agent
        // bouge un peu) : on attend la suivante sans régresser.
        if (_step != _Step.noFace && _step != _Step.capturing) {
          setState(() => _step = _Step.noFace);
        }
        return;
      }

      final face = faces.first;

      if (_step == _Step.capturing) {
        await _captureSample(face);
        return;
      }

      final left = face.leftEyeOpenProbability;
      final right = face.rightEyeOpenProbability;
      if (left == null || right == null) {
        if (_step == _Step.noFace) setState(() => _step = _Step.waitBlink);
        return;
      }

      final eyesOpen = left > 0.8 && right > 0.8;
      final eyesClosed = left < 0.2 && right < 0.2;

      switch (_step) {
        case _Step.noFace:
          setState(() => _step = _Step.waitBlink);
        case _Step.waitBlink:
          if (eyesClosed) setState(() => _step = _Step.eyesClosed);
        case _Step.eyesClosed:
          if (eyesOpen) {
            if (_faceService != null) {
              // Clignement validé : on capture l'empreinte sur les frames
              // suivantes (yeux ouverts). Délai dédié, large : chaque
              // échantillon coûte plusieurs secondes d'inférence CPU.
              _timeoutTimer?.cancel();
              _timeoutTimer = Timer(_captureTimeout, _onTimeout);
              setState(() => _step = _Step.capturing);
              await _captureSample(face);
            } else {
              // Modèle indisponible : liveness seul, comme avant.
              setState(() => _step = _Step.done);
              await _finish(const LivenessResult(alive: true));
            }
          }
        default:
          break;
      }
    } finally {
      _processing = false;
    }
  }

  /// Calcule l'empreinte du visage sur la frame courante ; au bout de
  /// [_targetSamples], conclut selon le mode.
  Future<void> _captureSample(Face face) async {
    final service = _faceService;
    final nv21 = _lastNv21;
    if (service == null || nv21 == null) return;

    try {
      final frame = FaceService.upright(
        FaceService.nv21ToImage(nv21, _lastWidth, _lastHeight),
        _lastRotationDeg,
      );
      _witness ??= FaceService.witnessJpeg(frame);
      _samples.add(service.embed(frame, face));
    } catch (e) {
      debugPrint('face: échantillon raté ($e)');
      return; // on retentera sur la frame suivante
    }
    final enough = widget.mode == LivenessMode.identify &&
        (widget.enough?.call(List.unmodifiable(_samples)) ?? false);
    if (!enough && _samples.length < _targetSamples) return;
    if (!mounted) return;

    setState(() => _step = _Step.done);
    if (widget.mode == LivenessMode.identify) {
      await _finish(LivenessResult(
        alive: true,
        samples: List.of(_samples),
        photoJpeg: _witness,
      ));
      return;
    }
    if (widget.mode == LivenessMode.enroll) {
      await _finish(LivenessResult(
        alive: true,
        embedding: FaceService.average(_samples),
        photoJpeg: _witness,
      ));
      return;
    }

    final reference = _reference;
    double? best;
    if (reference != null) {
      for (final sample in _samples) {
        final score = FaceService.cosine(sample, reference);
        if (best == null || score > best) best = score;
      }
      debugPrint(
          'face/diag: score=${best!.toStringAsFixed(3)} seuil=${AppConfig.faceMatchThreshold}');
    }
    final match = best == null ? null : best >= AppConfig.faceMatchThreshold;
    if (mounted) setState(() => _faceMatch = match);
    await _finish(LivenessResult(
      alive: true,
      faceScore: best,
      faceMatch: match,
      photoJpeg: _witness,
    ));
  }

  Future<void> _finish(LivenessResult result) async {
    _timeoutTimer?.cancel();
    await _stopStream();
    if (!mounted) return;
    final punch = widget.punch;
    if (punch == null) {
      // Petit délai pour que l'utilisateur voie la validation.
      await Future<void>.delayed(const Duration(milliseconds: 400));
      if (mounted) Navigator.of(context).pop(result);
      return;
    }
    // Pointage : la position a été cherchée pendant le scan ; on l'attend si
    // elle n'est pas encore là, on laisse voir les trois coches, puis on
    // enregistre.
    await _waitForPosition(punch.position);
    if (!mounted) return;
    await Future<void>.delayed(const Duration(milliseconds: 700));
    if (!mounted) return;
    setState(() => _recording = true);
    await punch.onVerified(result);
  }

  Future<void> _waitForPosition(ValueListenable<PositionStatus> position) async {
    if (position.value is! PositionSearching) return;
    final settled = Completer<void>();
    void listener() {
      if (position.value is! PositionSearching && !settled.isCompleted) {
        settled.complete();
      }
    }

    position.addListener(listener);
    try {
      await settled.future.timeout(_positionWait, onTimeout: () {});
    } finally {
      position.removeListener(listener);
    }
  }

  /// Conversion CameraImage -> InputImage (NV21 Android / BGRA iOS),
  /// selon l'exemple officiel google_mlkit.
  InputImage? _toInputImage(CameraImage image) {
    final controller = _controller;
    if (controller == null) return null;
    final camera = controller.description;

    InputImageRotation? rotation;
    var rotationDeg = 0;
    if (Platform.isIOS) {
      rotationDeg = camera.sensorOrientation;
      rotation = InputImageRotationValue.fromRawValue(rotationDeg);
    } else {
      var compensation = _orientations[controller.value.deviceOrientation];
      if (compensation == null) return null;
      if (camera.lensDirection == CameraLensDirection.front) {
        compensation = (camera.sensorOrientation + compensation) % 360;
      } else {
        compensation = (camera.sensorOrientation - compensation + 360) % 360;
      }
      rotationDeg = compensation;
      rotation = InputImageRotationValue.fromRawValue(compensation);
    }
    if (rotation == null) return null;

    final format = InputImageFormatValue.fromRawValue(image.format.raw);
    if (format == null) return null;

    if (Platform.isIOS) {
      if (format != InputImageFormat.bgra8888 || image.planes.length != 1) {
        return null;
      }
      final plane = image.planes.first;
      return InputImage.fromBytes(
        bytes: plane.bytes,
        metadata: InputImageMetadata(
          size: Size(image.width.toDouble(), image.height.toDouble()),
          rotation: rotation,
          format: format,
          bytesPerRow: plane.bytesPerRow,
        ),
      );
    }

    // Android : le converter natif de ML Kit ne consomme que du NV21 sans
    // padding de fin de ligne. Certains capteurs (MediaTek notamment)
    // renvoient un stride > largeur, voire du YUV_420_888 trois plans
    // malgré le nv21 demandé au CameraController → NullPointerException
    // côté natif si on passe le buffer tel quel.
    final Uint8List nv21;
    final String path;
    if (format == InputImageFormat.nv21 && image.planes.length == 1) {
      nv21 = _stripRowPadding(image.planes.first, image.width, image.height);
      path = 'nv21-strip';
    } else if (format == InputImageFormat.yuv_420_888 &&
        image.planes.length == 3) {
      nv21 = _yuv420ToNv21(image);
      path = 'yuv420->nv21';
    } else {
      return null;
    }
    if (!_pathLogged) {
      _pathLogged = true;
      debugPrint('liveness/diag: conversion=$path rotation=$rotation '
          'out=${nv21.length} octets');
    }

    // Frame gardée pour l'empreinte faciale (capture post-clignement).
    _lastNv21 = nv21;
    _lastWidth = image.width;
    _lastHeight = image.height;
    _lastRotationDeg = rotationDeg;

    return InputImage.fromBytes(
      bytes: nv21,
      metadata: InputImageMetadata(
        size: Size(image.width.toDouble(), image.height.toDouble()),
        rotation: rotation,
        format: InputImageFormat.nv21,
        bytesPerRow: image.width,
      ),
    );
  }

  /// Supprime le padding de fin de ligne d'un buffer NV21 (stride > largeur).
  Uint8List _stripRowPadding(Plane plane, int width, int height) {
    final stride = plane.bytesPerRow;
    if (stride <= width) return plane.bytes;
    final rows = height * 3 ~/ 2; // lignes Y puis lignes VU entrelacées
    final out = Uint8List(width * rows);
    for (var row = 0; row < rows; row++) {
      final start = row * stride;
      if (start + width > plane.bytes.length) break;
      out.setRange(row * width, (row + 1) * width, plane.bytes, start);
    }
    return out;
  }

  /// Reconstruit un buffer NV21 (Y puis VU entrelacé) depuis les trois plans
  /// YUV_420_888, en respectant les strides ligne et pixel de chaque plan.
  Uint8List _yuv420ToNv21(CameraImage image) {
    final width = image.width;
    final height = image.height;
    final yPlane = image.planes[0];
    final uPlane = image.planes[1];
    final vPlane = image.planes[2];
    final out = Uint8List(width * height * 3 ~/ 2);

    var offset = 0;
    for (var row = 0; row < height; row++) {
      final start = row * yPlane.bytesPerRow;
      out.setRange(offset, offset + width, yPlane.bytes, start);
      offset += width;
    }

    final uvHeight = height ~/ 2;
    final uvWidth = width ~/ 2;
    final uPixelStride = uPlane.bytesPerPixel ?? 1;
    final vPixelStride = vPlane.bytesPerPixel ?? 1;
    for (var row = 0; row < uvHeight; row++) {
      for (var col = 0; col < uvWidth; col++) {
        out[offset++] = vPlane.bytes[row * vPlane.bytesPerRow + col * vPixelStride];
        out[offset++] = uPlane.bytes[row * uPlane.bytesPerRow + col * uPixelStride];
      }
    }
    return out;
  }

  @override
  void dispose() {
    _scan.dispose();
    _timeoutTimer?.cancel();
    _controller?.dispose();
    _detector.close();
    super.dispose();
  }


  String get _instruction => switch (_step) {
        _ when _recording => 'Enregistrement…',
        _Step.initializing => 'Ouverture de la caméra…',
        _Step.noFace => 'Placez votre visage dans l\'ovale',
        _Step.waitBlink => 'Clignez des yeux',
        _Step.eyesClosed => 'Rouvrez les yeux…',
        _Step.capturing => 'Ne bougez pas…',
        _Step.done => widget.mode == LivenessMode.enroll
            ? 'Visage enregistré'
            : widget.punch == null
                ? 'Vérification réussie'
                : 'Visage vérifié',
        _Step.error => _errorMessage,
      };

  /// Ligne « Visage » de la liste de vérifications.
  ({String text, _CheckState state}) get _faceCheck {
    if (_step != _Step.done) {
      return (text: 'en cours…', state: _CheckState.pending);
    }
    return switch (_faceMatch) {
      true => (text: 'reconnu', state: _CheckState.ok),
      false => (text: 'à vérifier', state: _CheckState.warning),
      null => (text: 'présent', state: _CheckState.ok),
    };
  }

  @override
  Widget build(BuildContext context) {
    final punch = widget.punch;
    final title = punch?.title ??
        (widget.mode == LivenessMode.enroll
            ? 'Enregistrement du visage'
            : widget.mode == LivenessMode.identify
                ? 'Montrez votre visage'
                : 'Vérification de présence');
    return Scaffold(
      backgroundColor: Brand.ink,
      appBar: AppBar(
        backgroundColor: Brand.ink,
        foregroundColor: Colors.white,
        elevation: 0,
        leading: IconButton(
          tooltip: 'Annuler',
          icon: const Icon(Icons.close),
          onPressed: _recording ? null : () => Navigator.of(context).maybePop(),
        ),
        title: Text(
          title,
          style: const TextStyle(
            fontFamily: Brand.fontFamily,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      body: SafeArea(
        top: false,
        child: _step == _Step.error ? _buildError() : _buildScan(punch),
      ),
    );
  }

  Widget _buildError() {
    return Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Icon(Icons.face_retouching_off, color: Color(0xFFF2C36B), size: 56),
          const SizedBox(height: 20),
          Text(
            _errorMessage,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white, fontSize: 16, height: 1.45),
          ),
          const SizedBox(height: 28),
          SizedBox(
            height: 54,
            child: FilledButton.icon(
              onPressed: _retry,
              style: FilledButton.styleFrom(
                backgroundColor: Brand.lime,
                foregroundColor: Brand.ink,
              ),
              icon: const Icon(Icons.refresh),
              label: const Text('Réessayer'),
            ),
          ),
          const SizedBox(height: 8),
          // Caméra en panne, nuit noire : l'agent doit quand même pouvoir
          // pointer. Son nom suffit, le pointage sera signalé.
          if (widget.mode == LivenessMode.identify)
            TextButton(
              onPressed: () => Navigator.of(context)
                  .pop(const LivenessResult(alive: false)),
              style: TextButton.styleFrom(foregroundColor: Brand.lime),
              child: const Text('Choisir mon nom'),
            ),
          TextButton(
            onPressed: () => Navigator.of(context).maybePop(),
            style: TextButton.styleFrom(foregroundColor: const Color(0xFFB0BBD4)),
            child: const Text('Annuler'),
          ),
        ],
      ),
    );
  }

  Widget _buildScan(PunchPreview? punch) {
    final controller = _controller;
    final done = _step == _Step.done;
    final scanning = !done && _step != _Step.initializing;
    final face = _faceCheck;

    return Column(
      children: [
        if (punch != null)
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 0, 24, 4),
            child: Text(
              'Vérification du visage et de la position',
              textAlign: TextAlign.center,
              style: TextStyle(color: Color(0xFF8792AE), fontSize: 14),
            ),
          ),
        Expanded(
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 300),
              width: 248,
              height: 312,
              padding: const EdgeInsets.all(4),
              decoration: ShapeDecoration(
                shape: OvalBorder(
                  side: BorderSide(
                    color: done ? Brand.lime : Colors.white.withValues(alpha: 0.28),
                    width: done ? 4 : 2,
                  ),
                ),
              ),
              child: ClipOval(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    const ColoredBox(color: Color(0xFF141B33)),
                    if (controller != null && controller.value.isInitialized)
                      FittedBox(
                        fit: BoxFit.cover,
                        child: SizedBox(
                          width: controller.value.previewSize?.height ?? 240,
                          height: controller.value.previewSize?.width ?? 304,
                          child: CameraPreview(controller),
                        ),
                      )
                    else
                      const Center(
                        child: CircularProgressIndicator(color: Brand.lime),
                      ),
                    if (scanning)
                      AnimatedBuilder(
                        animation: _scan,
                        builder: (context, _) => Align(
                          alignment: Alignment(0, _scan.value * 1.8 - 0.9),
                          child: Container(
                            height: 3,
                            margin: const EdgeInsets.symmetric(horizontal: 14),
                            decoration: BoxDecoration(
                              color: Brand.lime,
                              borderRadius: BorderRadius.circular(2),
                              boxShadow: [
                                BoxShadow(
                                  color: Brand.lime.withValues(alpha: 0.65),
                                  blurRadius: 18,
                                  spreadRadius: 3,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    if (done)
                      ColoredBox(
                        color: Brand.ink.withValues(alpha: 0.35),
                        child: Center(
                          child: TweenAnimationBuilder<double>(
                            tween: Tween(begin: 0.3, end: 1),
                            duration: const Duration(milliseconds: 450),
                            curve: Curves.elasticOut,
                            builder: (context, scale, child) =>
                                Transform.scale(scale: scale, child: child),
                            child: Container(
                              width: 76,
                              height: 76,
                              decoration: const BoxDecoration(
                                color: Brand.lime,
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(Icons.check_rounded, size: 46, color: Brand.ink),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 4, 24, 16),
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            child: Text(
              _instruction,
              key: ValueKey(_instruction),
              textAlign: TextAlign.center,
              style: TextStyle(
                color: done ? Brand.lime : Colors.white,
                fontFamily: Brand.fontFamily,
                fontSize: 20,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
        if (punch != null)
          Container(
            margin: const EdgeInsets.fromLTRB(16, 0, 16, 20),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Column(
              children: [
                _CheckRow(
                  icon: Icons.face_retouching_natural,
                  label: 'Visage',
                  value: face.text,
                  state: face.state,
                ),
                ValueListenableBuilder<PositionStatus>(
                  valueListenable: punch.position,
                  builder: (context, status, _) => _CheckRow(
                    icon: Icons.location_on_outlined,
                    label: 'Position',
                    value: positionLine(status),
                    state: switch (status) {
                      PositionSearching() => _CheckState.pending,
                      PositionFailed() => _CheckState.error,
                      PositionFound(:final zone) when zone.inZone == false => _CheckState.error,
                      PositionFound() => _CheckState.ok,
                    },
                  ),
                ),
                _CheckRow(
                  icon: Icons.schedule,
                  label: 'Heure',
                  value: [punch.time, ?punch.timeNote].join(', '),
                  state: punch.timeNote == null || punch.timeNote == 'vérifiée'
                      ? _CheckState.ok
                      : _CheckState.warning,
                  last: true,
                ),
              ],
            ),
          ),
      ],
    );
  }
}

enum _CheckState { pending, ok, warning, error }

/// Une ligne de la liste « Visage / Position / Heure ».
class _CheckRow extends StatelessWidget {
  const _CheckRow({
    required this.icon,
    required this.label,
    required this.value,
    required this.state,
    this.last = false,
  });

  final IconData icon;
  final String label;
  final String value;
  final _CheckState state;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final color = switch (state) {
      _CheckState.pending => const Color(0xFFB0BBD4),
      _CheckState.ok => Brand.lime,
      _CheckState.warning => const Color(0xFFF2C36B),
      _CheckState.error => const Color(0xFFFF8A8E),
    };
    final Widget status = switch (state) {
      _CheckState.pending => const SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFFB0BBD4)),
        ),
      _CheckState.ok => const Icon(Icons.check_circle, color: Brand.lime, size: 18),
      _CheckState.warning => const Icon(Icons.error, color: Color(0xFFF2C36B), size: 18),
      _CheckState.error => const Icon(Icons.error, color: Color(0xFFFF8A8E), size: 18),
    };
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 11),
      decoration: BoxDecoration(
        border: last
            ? null
            : Border(bottom: BorderSide(color: Colors.white.withValues(alpha: 0.08))),
      ),
      child: Row(
        children: [
          Icon(icon, color: const Color(0xFFB0BBD4), size: 20),
          const SizedBox(width: 10),
          Text(label, style: const TextStyle(color: Color(0xFFB0BBD4), fontSize: 14)),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: color, fontSize: 14, fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(width: 8),
          status,
        ],
      ),
    );
  }
}

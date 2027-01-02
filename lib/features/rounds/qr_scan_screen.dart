import 'dart:io';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_barcode_scanning/google_mlkit_barcode_scanning.dart';

import '../../core/brand.dart';
import 'round_models.dart';

/// Lecteur de QR code (point de contrôle, connexion). Rend le texte du QR dès qu'un
/// code Zonik est lu (Navigator.pop), ou null si l'utilisateur revient.
///
/// Même chaîne caméra → ML Kit que l'écran de vérification du visage
/// (conversion NV21 éprouvée sur les capteurs MediaTek), caméra arrière.
class QrScanScreen extends StatefulWidget {
  const QrScanScreen({
    super.key,
    this.title = 'Scanner un point',
    this.accepts = _isCheckpoint,
    this.help = 'Placez le QR code du point de contrôle dans le cadre.',
    this.wrong = 'Ce QR code n\'est pas un point de contrôle Zonik.',
  });

  final String title;

  /// Le texte lu est-il celui qu'on attend ? (point de contrôle par défaut,
  /// connexion de l'agent sur l'écran d'accueil)
  final bool Function(String text) accepts;

  /// Consigne sous le cadre, et message quand on scanne autre chose.
  final String help;
  final String wrong;

  static bool _isCheckpoint(String text) => parseCheckpointQr(text) != null;

  @override
  State<QrScanScreen> createState() => _QrScanScreenState();
}

class _QrScanScreenState extends State<QrScanScreen> {
  static const _orientations = {
    DeviceOrientation.portraitUp: 0,
    DeviceOrientation.landscapeLeft: 90,
    DeviceOrientation.portraitDown: 180,
    DeviceOrientation.landscapeRight: 270,
  };

  final _scanner = BarcodeScanner(formats: [BarcodeFormat.qrCode]);
  CameraController? _controller;
  bool _busy = false;
  bool _done = false;
  bool _torch = false;
  String? _error;
  String? _hint;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        if (mounted) setState(() => _error = 'Aucune caméra sur ce téléphone.');
        return;
      }
      final back = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );
      final controller = CameraController(
        back,
        // Assez de détail pour lire un QR à un mètre, sans saturer le téléphone.
        ResolutionPreset.medium,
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
      setState(() => _controller = controller);
      await controller.startImageStream(_onImage);
    } on CameraException catch (e) {
      if (mounted) {
        setState(() => _error = e.code == 'CameraAccessDenied'
            ? 'Autorisez l\'accès à la caméra dans les réglages de l\'app.'
            : (e.description ?? 'Caméra indisponible.'));
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'Caméra indisponible : $e');
    }
  }

  Future<void> _onImage(CameraImage image) async {
    if (_busy || _done) return;
    _busy = true;
    try {
      final input = _toInputImage(image);
      if (input == null) return;
      final barcodes = await _scanner.processImage(input);
      for (final barcode in barcodes) {
        final raw = barcode.rawValue;
        if (raw == null || raw.isEmpty) continue;
        if (widget.accepts(raw)) {
          _done = true;
          await _stopStream();
          if (mounted) Navigator.of(context).pop(raw);
          return;
        }
        // Un QR, mais pas un des nôtres (menu, affiche, lien…).
        if (mounted && _hint == null) {
          setState(() => _hint = widget.wrong);
        }
      }
    } catch (e) {
      debugPrint('qr: lecture impossible ($e)');
    } finally {
      _busy = false;
    }
  }

  Future<void> _stopStream() async {
    final controller = _controller;
    if (controller == null) return;
    try {
      if (controller.value.isStreamingImages) await controller.stopImageStream();
    } catch (_) {
      // Caméra déjà arrêtée : rien à faire.
    }
  }

  Future<void> _toggleTorch() async {
    final controller = _controller;
    if (controller == null) return;
    try {
      await controller.setFlashMode(_torch ? FlashMode.off : FlashMode.torch);
      if (mounted) setState(() => _torch = !_torch);
    } catch (_) {
      // Pas de lampe sur ce téléphone.
    }
  }

  /// Conversion CameraImage -> InputImage (NV21 Android / BGRA iOS).
  InputImage? _toInputImage(CameraImage image) {
    final controller = _controller;
    if (controller == null) return null;
    final camera = controller.description;

    InputImageRotation? rotation;
    if (Platform.isIOS) {
      rotation = InputImageRotationValue.fromRawValue(camera.sensorOrientation);
    } else {
      var compensation = _orientations[controller.value.deviceOrientation];
      if (compensation == null) return null;
      if (camera.lensDirection == CameraLensDirection.front) {
        compensation = (camera.sensorOrientation + compensation) % 360;
      } else {
        compensation = (camera.sensorOrientation - compensation + 360) % 360;
      }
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

    // Android : ML Kit ne consomme que du NV21 sans padding de fin de ligne.
    final Uint8List nv21;
    if (format == InputImageFormat.nv21 && image.planes.length == 1) {
      nv21 = _stripRowPadding(image.planes.first, image.width, image.height);
    } else if (format == InputImageFormat.yuv_420_888 &&
        image.planes.length == 3) {
      nv21 = _yuv420ToNv21(image);
    } else {
      return null;
    }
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

  /// Reconstruit un buffer NV21 depuis les trois plans YUV_420_888.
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
    _done = true;
    _controller?.dispose();
    _scanner.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          if (controller != null)
            IconButton(
              tooltip: _torch ? 'Éteindre la lampe' : 'Allumer la lampe',
              icon: Icon(_torch ? Icons.flash_on : Icons.flash_off),
              onPressed: _toggleTorch,
            ),
        ],
      ),
      body: _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 16),
                ),
              ),
            )
          : controller == null
              ? const Center(child: CircularProgressIndicator())
              : Stack(
                  fit: StackFit.expand,
                  children: [
                    Center(child: CameraPreview(controller)),
                    // Cadre de visée.
                    Center(
                      child: Container(
                        width: 240,
                        height: 240,
                        decoration: BoxDecoration(
                          border: Border.all(color: Brand.lime, width: 4),
                          borderRadius: BorderRadius.circular(24),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 24,
                      right: 24,
                      bottom: 32,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 12),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.65),
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Text(
                          _hint ?? widget.help,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white, fontSize: 15),
                        ),
                      ),
                    ),
                  ],
                ),
    );
  }
}

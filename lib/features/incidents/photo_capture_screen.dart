import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/brand.dart';
import 'incident_photo.dart';

/// Une photo avec la caméra arrière. Un seul bouton. Rend l'image réduite, ou
/// null si l'agent revient en arrière.
class PhotoCaptureScreen extends StatefulWidget {
  const PhotoCaptureScreen({super.key});

  @override
  State<PhotoCaptureScreen> createState() => _PhotoCaptureScreenState();
}

class _PhotoCaptureScreenState extends State<PhotoCaptureScreen> {
  CameraController? _controller;
  bool _busy = false;
  bool _torch = false;
  String? _error;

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
      final controller = CameraController(
        cameras.firstWhere(
          (c) => c.lensDirection == CameraLensDirection.back,
          orElse: () => cameras.first,
        ),
        ResolutionPreset.medium,
        enableAudio: false,
      );
      await controller.initialize();
      if (!mounted) {
        await controller.dispose();
        return;
      }
      setState(() => _controller = controller);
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

  Future<void> _take() async {
    final controller = _controller;
    if (controller == null || _busy) return;
    setState(() => _busy = true);
    Uint8List? photo;
    try {
      final file = await controller.takePicture();
      photo = await compute(shrinkPhoto, await file.readAsBytes());
      // La photo d'origine ne reste pas sur le téléphone.
      try {
        await File(file.path).delete();
      } catch (_) {
        // Déjà effacée par le système.
      }
    } catch (e) {
      debugPrint('signalement : photo impossible ($e)');
    }
    if (!mounted) return;
    if (photo == null) {
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Photo ratée, réessayez.')),
      );
      return;
    }
    Navigator.of(context).pop(photo);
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

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: const Text('Photo'),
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
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 28,
                      child: Center(
                        child: Semantics(
                          button: true,
                          label: 'Prendre la photo',
                          child: Material(
                            color: Brand.lime,
                            shape: const CircleBorder(
                              side: BorderSide(color: Colors.white, width: 5),
                            ),
                            child: InkWell(
                              onTap: _busy ? null : _take,
                              customBorder: const CircleBorder(),
                              child: SizedBox(
                                width: 88,
                                height: 88,
                                child: _busy
                                    ? const Padding(
                                        padding: EdgeInsets.all(28),
                                        child: CircularProgressIndicator(
                                            color: Brand.ink),
                                      )
                                    : const Icon(Icons.photo_camera,
                                        size: 38, color: Brand.ink),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
    );
  }
}

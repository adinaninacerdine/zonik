import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import '../../core/brand.dart';
import 'login_qr_models.dart';
import 'supervisor_controller.dart';

/// QR code de connexion d'un agent. Le superviseur tend son téléphone, l'agent
/// scanne avec le sien : connecté, sans rien taper.
class LoginQrScreen extends ConsumerStatefulWidget {
  const LoginQrScreen({
    super.key,
    required this.employeeId,
    required this.name,
    this.justCreated = false,
  });

  final String employeeId;
  final String name;

  /// L'agent vient d'être créé : on propose de passer, pour ceux qui n'ont pas
  /// de téléphone ou qui pointent sur celui du site.
  final bool justCreated;

  @override
  ConsumerState<LoginQrScreen> createState() => _LoginQrScreenState();
}

class _LoginQrScreenState extends ConsumerState<LoginQrScreen> {
  LoginQr? _qr;
  String? _error;
  bool _used = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _create();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) => _check());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  bool get _expired =>
      _qr != null && DateTime.now().isAfter(_qr!.expiresAt);

  Future<void> _create() async {
    setState(() {
      _qr = null;
      _error = null;
    });
    try {
      final qr = await ref
          .read(supervisorRepositoryProvider)
          .createLoginQr(widget.employeeId);
      if (mounted) setState(() => _qr = qr);
    } on ApiException catch (e) {
      if (mounted) {
        setState(() => _error = e.isNetwork
            ? 'Il faut du réseau pour créer le QR code.'
            : e.message);
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'Erreur inattendue : $e');
    }
  }

  Future<void> _check() async {
    if (_qr == null || _used) return;
    if (_expired) {
      if (mounted) setState(() {});
      return;
    }
    try {
      final used = await ref
          .read(supervisorRepositoryProvider)
          .loginQrUsed(widget.employeeId);
      if (!used || !mounted || _used) return;
      setState(() => _used = true);
      unawaited(HapticFeedback.mediumImpact());
    } catch (_) {
      // Réseau coupé : le prochain essai dira si le code a servi.
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Connecter son téléphone')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
              children: [
                Text(
                  widget.name,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontFamily: Brand.fontFamily,
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 16),
                _body(),
                const SizedBox(height: 20),
                if (_used)
                  FilledButton(
                    onPressed: () => Navigator.of(context).pop(),
                    style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(52)),
                    child: const Text('Terminé'),
                  )
                else if (widget.justCreated)
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text(
                        'Pas maintenant, ou il pointe sur le téléphone du site'),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _body() {
    if (_used) {
      return const Column(
        children: [
          SizedBox(height: 24),
          Icon(Icons.check_circle, size: 96, color: Color(0xFF047857)),
          SizedBox(height: 16),
          Text(
            'Connecté',
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
          ),
          SizedBox(height: 8),
          Text(
            'L\'application lui demande maintenant d\'enregistrer son visage. '
            'Aidez-le à le faire à la lumière, puis le bureau le valide.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Brand.slate, height: 1.4),
          ),
        ],
      );
    }
    final qr = _qr;
    if (_error != null || _expired) {
      return Column(
        children: [
          const SizedBox(height: 24),
          Icon(_expired ? Icons.timer_off : Icons.cloud_off,
              size: 64, color: Colors.grey),
          const SizedBox(height: 12),
          Text(
            _error ?? 'Ce QR code a expiré.',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 16),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _create,
            icon: const Icon(Icons.refresh),
            label: const Text('Nouveau QR code'),
          ),
        ],
      );
    }
    if (qr == null) {
      return const Padding(
        padding: EdgeInsets.all(64),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          image: true,
          label: 'QR code de connexion de ${widget.name}',
          child: Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(20),
            ),
            child: AspectRatio(
              aspectRatio: 1,
              child: CustomPaint(painter: _QrPainter(qr.rows)),
            ),
          ),
        ),
        const SizedBox(height: 20),
        const _Step(1, 'Sur le téléphone de l\'agent, ouvrez Zonik.'),
        const _Step(2, 'Touchez « Scanner mon QR code ».'),
        const _Step(3, 'Visez ce code : il est connecté, sans rien taper.'),
        const SizedBox(height: 8),
        Text(
          'Ce code sert une seule fois, jusqu\'à '
          '${TimeOfDay.fromDateTime(qr.expiresAt).format(context)}. '
          'Ne l\'envoyez pas en photo.',
          style: const TextStyle(color: Brand.slate, fontSize: 13, height: 1.4),
        ),
      ],
    );
  }
}

class _Step extends StatelessWidget {
  const _Step(this.number, this.text);

  final int number;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          CircleAvatar(
            radius: 14,
            backgroundColor: Brand.ink,
            child: Text('$number',
                style: const TextStyle(
                    color: Brand.lime,
                    fontSize: 14,
                    fontWeight: FontWeight.w700)),
          ),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 16))),
        ],
      ),
    );
  }
}

/// Dessine les carrés du QR, avec la marge blanche de 4 carrés que la norme
/// demande autour.
class _QrPainter extends CustomPainter {
  const _QrPainter(this.rows);

  final List<String> rows;
  static const _margin = 4;

  @override
  void paint(Canvas canvas, Size size) {
    final n = rows.length;
    // Carrés d'un nombre entier de points : sans lignes claires entre eux.
    final cell = (size.shortestSide / (n + 2 * _margin)).floorToDouble();
    final left = (size.width - cell * n) / 2;
    final top = (size.height - cell * n) / 2;
    final paint = Paint()
      ..color = Colors.black
      ..isAntiAlias = false;
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        if (rows[y][x] != '1') continue;
        canvas.drawRect(
          Rect.fromLTWH(left + x * cell, top + y * cell, cell, cell),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) => old.rows != rows;
}

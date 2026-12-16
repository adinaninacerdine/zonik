import 'package:flutter/material.dart';

import 'brand.dart';

/// Symbole Zonik : un Z qui relie deux points, l'arrivée et le départ.
/// Pavé encre et tracé lime par défaut (fond clair) ; inverser sur fond sombre.
class ZonikMark extends StatelessWidget {
  const ZonikMark({
    super.key,
    this.size = 64,
    this.tile = Brand.ink,
    this.glyph = Brand.lime,
  });

  final double size;
  final Color tile;
  final Color glyph;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(painter: _MarkPainter(tile, glyph)),
    );
  }
}

class _MarkPainter extends CustomPainter {
  const _MarkPainter(this.tile, this.glyph);

  final Color tile;
  final Color glyph;

  @override
  void paint(Canvas canvas, Size size) {
    // Dessiné sur une grille de 64, comme le logo vectoriel du site.
    canvas.scale(size.width / 64);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(0, 0, 64, 64),
        const Radius.circular(18),
      ),
      Paint()..color = tile,
    );
    final z = Path()
      ..moveTo(30, 21)
      ..lineTo(43, 21)
      ..lineTo(21, 43)
      ..lineTo(43, 43);
    canvas.drawPath(
      z,
      Paint()
        ..color = glyph
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6.5
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawCircle(const Offset(19.5, 21), 3.4, Paint()..color = glyph);
  }

  @override
  bool shouldRepaint(_MarkPainter oldDelegate) =>
      oldDelegate.tile != tile || oldDelegate.glyph != glyph;
}

/// Logo complet, centré : symbole, mot « zonik » et signature.
class ZonikLogo extends StatelessWidget {
  const ZonikLogo({super.key, this.tagline = 'Pointage par géolocalisation'});

  final String? tagline;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const ZonikMark(size: 72),
        const SizedBox(height: 10),
        const Text(
          'zonik',
          semanticsLabel: 'Zonik',
          style: TextStyle(
            fontFamily: Brand.fontFamily,
            fontWeight: FontWeight.w800,
            fontSize: 40,
            height: 1,
            letterSpacing: -1.8,
            color: Brand.ink,
          ),
        ),
        if (tagline != null) ...[
          const SizedBox(height: 8),
          Text(
            tagline!,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 14, color: Brand.slate),
          ),
        ],
      ],
    );
  }
}

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/nudge_theme_engine.dart';
import '../core/theme.dart';

/// Indicador de estado: color y forma a la vez, para que se distinga también
/// en blanco y negro (E-Ink) o sin ver colores.
class PresenceGlyph extends StatelessWidget {
  const PresenceGlyph({super.key, required this.status, this.size = 12});

  final NudgeStatus status;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: status.label,
      child: CustomPaint(
        size: Size.square(size),
        painter: PresencePainter(status.shape, status.colorOf(context)),
      ),
    );
  }
}

class PresencePainter extends CustomPainter {
  PresencePainter(this.shape, this.color);

  final PresenceShape shape;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final r = size.shortestSide / 2;
    final c = size.center(Offset.zero);
    final stroke = math.max(1.5, size.shortestSide / 7);
    final fill = Paint()..color = color;
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke;

    switch (shape) {
      case PresenceShape.circleFilled:
        canvas.drawCircle(c, r, fill);
      case PresenceShape.clockHalf:
        // Anillo con la mitad izquierda llena: "ocupado, en lo mío".
        canvas.drawCircle(c, r - stroke / 2, line);
        canvas.drawArc(Rect.fromCircle(center: c, radius: r - stroke / 2), math.pi / 2, math.pi, true, fill);
      case PresenceShape.squareBar:
        // Cuadrado redondeado con barra horizontal vacía: "solo urgencias".
        final rect = RRect.fromRectAndRadius(Rect.fromCircle(center: c, radius: r * 0.92), Radius.circular(r * 0.25));
        final bar = Paint()..blendMode = BlendMode.clear;
        canvas.saveLayer(Offset.zero & size, Paint());
        canvas.drawRRect(rect, fill);
        canvas.drawRect(Rect.fromCenter(center: c, width: r * 1.2, height: stroke), bar);
        canvas.restore();
      case PresenceShape.ringDashed:
        // Anillo punteado: "invisible".
        const dashes = 8;
        final rect = Rect.fromCircle(center: c, radius: r - stroke / 2);
        const sweep = 2 * math.pi / dashes;
        for (var i = 0; i < dashes; i++) {
          canvas.drawArc(rect, i * sweep, sweep * 0.55, false, line);
        }
    }
  }

  @override
  bool shouldRepaint(PresencePainter old) => old.shape != shape || old.color != color;
}

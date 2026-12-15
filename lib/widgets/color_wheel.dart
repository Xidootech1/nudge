import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Rueda de color (tono alrededor, saturación hacia el borde) con un control
/// de brillo debajo. Modo "Normal" del Estudio S26.
class ColorWheel extends StatelessWidget {
  const ColorWheel({super.key, required this.color, required this.onChanged, this.size = 220});

  final Color color;
  final ValueChanged<Color> onChanged;
  final double size;

  void _pick(Offset local, HSVColor hsv) {
    final c = Offset(size / 2, size / 2);
    final d = local - c;
    final r = size / 2;
    final hue = (math.atan2(d.dy, d.dx) * 180 / math.pi + 360) % 360;
    final sat = (d.distance / r).clamp(0.0, 1.0);
    onChanged(hsv.withHue(hue).withSaturation(sat).toColor());
  }

  @override
  Widget build(BuildContext context) {
    final hsv = HSVColor.fromColor(color);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          label: 'Rueda de color',
          value: '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}',
          child: GestureDetector(
            onPanDown: (e) => _pick(e.localPosition, hsv),
            onPanUpdate: (e) => _pick(e.localPosition, hsv),
            child: CustomPaint(size: Size.square(size), painter: _WheelPainter(hsv)),
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          width: size,
          child: Slider(
            label: 'Brillo',
            value: hsv.value,
            onChanged: (v) => onChanged(hsv.withValue(v).toColor()),
          ),
        ),
      ],
    );
  }
}

class _WheelPainter extends CustomPainter {
  _WheelPainter(this.hsv);
  final HSVColor hsv;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2;
    final rect = Rect.fromCircle(center: c, radius: r);
    final sweep = SweepGradient(colors: [
      for (var h = 0; h <= 360; h += 60) HSVColor.fromAHSV(1, h % 360 * 1.0, 1, hsv.value).toColor(),
    ]);
    canvas.drawCircle(c, r, Paint()..shader = sweep.createShader(rect));
    final white = HSVColor.fromAHSV(1, 0, 0, hsv.value).toColor();
    canvas.drawCircle(
      c,
      r,
      Paint()..shader = RadialGradient(colors: [white, white.withValues(alpha: 0)]).createShader(rect),
    );
    final angle = hsv.hue * math.pi / 180;
    final p = c + Offset(math.cos(angle), math.sin(angle)) * hsv.saturation * r;
    canvas.drawCircle(p, 10, Paint()..color = hsv.toColor());
    canvas.drawCircle(p, 10, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..color = Colors.white);
    canvas.drawCircle(p, 12, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = Colors.black);
  }

  @override
  bool shouldRepaint(_WheelPainter old) => old.hsv != hsv;
}

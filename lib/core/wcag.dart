import 'dart:math' as math;
import 'dart:ui' show Color;

/// Contraste WCAG 2.x. Lo usan el motor de temas, sus pruebas y (Fase 3) el
/// Estudio de Temas para medir y auto-corregir colores.
class Wcag {
  Wcag._();

  /// Texto normal: AA.
  static const double textMin = 4.5;

  /// Bordes, iconos y glifos: AA (1.4.11).
  static const double uiMin = 3.0;

  static double _channel(double c) =>
      c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();

  /// Luminancia relativa de un color opaco (el alfa se ignora: mezclar antes).
  static double luminance(Color c) =>
      0.2126 * _channel(c.r) + 0.7152 * _channel(c.g) + 0.0722 * _channel(c.b);

  static double contrast(Color a, Color b) {
    final la = luminance(a);
    final lb = luminance(b);
    final hi = math.max(la, lb);
    final lo = math.min(la, lb);
    return (hi + 0.05) / (lo + 0.05);
  }

  /// Color opaco que se ve al poner [top] (con alfa) sobre [bottom].
  static Color over(Color top, Color bottom) {
    final a = top.a;
    double mix(double t, double b) => t * a + b * (1 - a);
    return Color.from(
      alpha: 1,
      red: mix(top.r, bottom.r),
      green: mix(top.g, bottom.g),
      blue: mix(top.b, bottom.b),
    );
  }

  /// Acerca [fg] a blanco o a negro (lo que dé más contraste con [bg]) hasta
  /// llegar a [min]. Si ya cumple, lo devuelve igual.
  static Color ensure(Color fg, Color bg, {double min = textMin}) {
    if (contrast(fg, bg) >= min) return fg;
    final white = const Color(0xFFFFFFFF);
    final black = const Color(0xFF000000);
    final target = contrast(white, bg) >= contrast(black, bg) ? white : black;
    // Búsqueda binaria del menor cambio que cumple.
    var lo = 0.0;
    var hi = 1.0;
    for (var i = 0; i < 20; i++) {
      final mid = (lo + hi) / 2;
      if (contrast(Color.lerp(fg, target, mid)!, bg) >= min) {
        hi = mid;
      } else {
        lo = mid;
      }
    }
    return Color.lerp(fg, target, hi)!.withValues(alpha: fg.a);
  }
}

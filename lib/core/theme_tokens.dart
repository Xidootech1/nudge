import 'dart:convert';
import 'dart:ui' show Color;

/// Lector de `assets/themes/theme.tokens.json`, el contrato de los temas.
///
/// Solo entiende colores locales (`#RRGGBB`, `#RRGGBBAA` y `rgba(r, g, b, a)`)
/// y nunca sigue referencias: el archivo no puede apuntar a nada fuera de él.
/// Las paletas que usa la app viven como constantes en
/// `nudge_theme_engine.dart`; `test/theme_engine_test.dart` exige que sean
/// iguales a las de este archivo.
class ThemeTokens {
  ThemeTokens._(this.json);

  final Map<String, dynamic> json;

  static ThemeTokens parse(String source) {
    final decoded = jsonDecode(source);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('theme.tokens.json debe ser un objeto');
    }
    return ThemeTokens._(decoded);
  }

  Map<String, dynamic> get meta => json['meta'] as Map<String, dynamic>;

  List<String> get builtInThemes => (meta['builtInThemes'] as List).cast<String>();

  Map<String, dynamic> get themes => json['themes'] as Map<String, dynamic>;

  Map<String, dynamic> get securityShield => json['securityShield'] as Map<String, dynamic>;

  Map<String, dynamic> get limits =>
      (json['customThemeSchema'] as Map<String, dynamic>)['limits'] as Map<String, dynamic>;

  /// Estados de presencia sin las claves `$...` (notas).
  Map<String, Map<String, dynamic>> get presence => {
        for (final e in (json['presenceStatuses'] as Map<String, dynamic>).entries)
          if (!e.key.startsWith(r'$')) e.key: e.value as Map<String, dynamic>,
      };

  /// Colores de un grupo de tokens (`{ "bg": {"$value": "#..."}, ... }`).
  static Map<String, Color> colorsOf(Map<String, dynamic> group) => {
        for (final e in group.entries)
          if (e.value is Map && (e.value as Map)[r'$type'] == 'color')
            e.key: parseColor((e.value as Map)[r'$value'] as String),
      };

  /// Aero '09: `dark` o `light`.
  Map<String, Color> aeroColors(String mode) =>
      colorsOf(((themes['aero_09'] as Map)['color'] as Map)[mode] as Map<String, dynamic>);

  /// E-Ink Paper: `ink_bw`, `color_paper` o `night_ink`.
  Map<String, Color> eInkColors(String mode) =>
      colorsOf(((themes['e_ink_paper'] as Map)['modes'] as Map)[mode] as Map<String, dynamic>);

  static final _hex = RegExp(r'^#([0-9a-fA-F]{6}|[0-9a-fA-F]{8})$');
  static final _rgba = RegExp(
    r'^rgba\(\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(0|1|0?\.\d+|1\.0+)\s*\)$',
  );

  /// `#RRGGBB`, `#RRGGBBAA` (alfa al final, como CSS) o `rgba(r, g, b, a)`.
  static Color parseColor(String value) {
    final v = value.trim();
    if (_hex.hasMatch(v)) {
      final hex = v.substring(1);
      final rgb = int.parse(hex.substring(0, 6), radix: 16);
      final a = hex.length == 8 ? int.parse(hex.substring(6), radix: 16) : 0xFF;
      return Color((a << 24) | rgb);
    }
    final m = _rgba.firstMatch(v);
    if (m != null) {
      final r = int.parse(m.group(1)!);
      final g = int.parse(m.group(2)!);
      final b = int.parse(m.group(3)!);
      if (r > 255 || g > 255 || b > 255) throw FormatException('Color fuera de rango: $value');
      final a = (double.parse(m.group(4)!) * 255).round();
      return Color.fromARGB(a, r, g, b);
    }
    throw FormatException('Color no admitido: $value');
  }
}

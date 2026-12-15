import 'package:flutter/material.dart';

import 'nudge_theme_engine.dart';

/// Los 4 estados fijos. `dbValue` es lo que guarda Supabase y no cambia.
/// Color y forma vienen de `presenceStatuses` en `theme.tokens.json`: el
/// estado se distingue siempre por las dos cosas (también en blanco y negro).
enum NudgeStatus {
  available('available', 'disponible', 'Disponible', Color(0xFF27D16B), Color(0xFF127A3C), PresenceShape.circleFilled),
  busy('busy', 'en_lo_mio', 'En lo mío', Color(0xFFF4B400), Color(0xFF9A6B00), PresenceShape.clockHalf),
  urgent('urgent', 'solo_urgencias', 'Solo urgencias', Color(0xFFF04848), Color(0xFFC62828), PresenceShape.squareBar),
  invisible('invisible', 'invisible', 'Invisible', Color(0xFF8E9BAA), Color(0xFF6B7785), PresenceShape.ringDashed);

  final String dbValue;

  /// Clave en `presenceStatuses` de los tokens.
  final String tokenKey;
  final String label;

  /// Sobre superficies oscuras.
  final Color color;

  /// Sobre superficies claras (contraste ≥ 3:1).
  final Color colorOnLight;
  final PresenceShape shape;

  const NudgeStatus(this.dbValue, this.tokenKey, this.label, this.color, this.colorOnLight, this.shape);

  /// Color legible con el tema activo. En E-Ink es el color del texto: la
  /// forma lleva el significado y se apagan los colores saturados.
  Color colorOf(BuildContext context) {
    final ext = NudgeThemeExt.of(context);
    if (ext.monochromePresence) return ext.palette.text;
    return Theme.of(context).brightness == Brightness.dark ? color : colorOnLight;
  }

  static NudgeStatus fromDb(String? value) {
    return NudgeStatus.values.firstWhere(
      (s) => s.dbValue == value,
      orElse: () => NudgeStatus.available,
    );
  }
}

/// Inicial para el círculo del avatar. Toma la primera letra completa (un
/// emoji cuenta como una) y "?" si el nombre está vacío.
String initialOf(String name) {
  final chars = name.trim().characters;
  return chars.isEmpty ? '?' : chars.first.toUpperCase();
}

/// Entrada corta a los temas integrados. Solo existen Aero '09 (oscuro y
/// claro) y E-Ink Paper; el detalle está en `nudge_theme_engine.dart`.
class NudgeTheme {
  NudgeTheme._();

  /// Acento de marca para piezas fijas (candado, arranque de Tor). Dentro de
  /// pantallas normales usar `Theme.of(context).colorScheme.primary`.
  static const accent = Color(0xFF39B8FF);

  /// Tipografía de seguridad (códigos, llaves, números): siempre IBM Plex Mono.
  static const mono = 'IBMPlexMono';

  static ThemeData get light => NudgeThemeEngine.build(NudgePalettes.aeroLight);
  static ThemeData get dark => NudgeThemeEngine.build(NudgePalettes.aeroDark);
}

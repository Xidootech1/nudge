import 'package:flutter/material.dart';

enum NudgeStatus {
  available('available', 'Disponible', Color(0xFF2EE66B)),
  busy('busy', 'En lo mío', Color(0xFFFFB020)),
  urgent('urgent', 'Solo urgencias', Color(0xFFFF3B5C)),
  invisible('invisible', 'Invisible', Color(0xFF8A8D96));

  final String dbValue;
  final String label;
  final Color color;
  const NudgeStatus(this.dbValue, this.label, this.color);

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

class NudgeTheme {
  static const accent = Color(0xFF00D4FF);

  /// Tipografía incluida en la app (assets/fonts): no se descarga de Google.
  static const mono = 'IBMPlexMono';

  static ThemeData get light => ThemeData(
        useMaterial3: true,
        brightness: Brightness.light,
        scaffoldBackgroundColor: const Color(0xFFF4F3EF),
        colorScheme: const ColorScheme.light(
          primary: Color(0xFF121214),
          secondary: accent,
          surface: Color(0xFFFFFFFF),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: const Color(0xFFFFFFFF),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: Color(0xFFE2E2E6)),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: Color(0xFFE2E2E6)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: Color(0xFF121214), width: 1.5),
          ),
        ),
      );

  static ThemeData get dark => ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF0C0D10),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFFF4F4F4),
          secondary: accent,
          surface: Color(0xFF16181D),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: const Color(0xFF16181D),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: Color(0xFF26262A)),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: Color(0xFF26262A)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: accent, width: 1.5),
          ),
        ),
      );
}
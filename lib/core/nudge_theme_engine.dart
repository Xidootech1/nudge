import 'package:flutter/material.dart';

import 'font_registry.dart';

/// Los dos únicos temas integrados (`meta.builtInThemes` de los tokens).
enum NudgeBaseTheme {
  aero09('aero_09', "Aero '09"),
  eInkPaper('e_ink_paper', 'E-Ink Paper');

  const NudgeBaseTheme(this.id, this.label);
  final String id;
  final String label;

  static NudgeBaseTheme fromId(String? id) =>
      values.firstWhere((t) => t.id == id, orElse: () => NudgeBaseTheme.aero09);
}

/// Submodos de E-Ink Paper.
enum EInkMode {
  inkBw('ink_bw', 'Tinta B/N'),
  colorPaper('color_paper', 'Papel a color'),
  nightInk('night_ink', 'Tinta nocturna');

  const EInkMode(this.id, this.label);
  final String id;
  final String label;

  static EInkMode fromId(String? id) =>
      values.firstWhere((m) => m.id == id, orElse: () => EInkMode.inkBw);
}

/// Formas de los estados de presencia: se distinguen sin color (E-Ink, B/N).
enum PresenceShape { circleFilled, clockHalf, squareBar, ringDashed }

/// Una paleta completa. Mismos nombres que `theme.tokens.json`.
@immutable
class NudgePalette {
  const NudgePalette({
    required this.brightness,
    required this.bg,
    required this.surface,
    required this.surfaceGlass,
    required this.borderSpecular,
    required this.primary,
    required this.onPrimary,
    required this.accent,
    required this.onAccent,
    required this.text,
    required this.textMuted,
    required this.danger,
    required this.onDanger,
  });

  final Brightness brightness;
  final Color bg;
  final Color surface;
  final Color surfaceGlass;
  final Color borderSpecular;
  final Color primary;
  final Color onPrimary;
  final Color accent;
  final Color onAccent;
  final Color text;
  final Color textMuted;
  final Color danger;
  final Color onDanger;

  /// Por nombre de token (para las pruebas contra el JSON).
  Map<String, Color> toTokenMap() => {
        'bg': bg,
        'surface': surface,
        'surfaceGlass': surfaceGlass,
        'borderSpecular': borderSpecular,
        'primary': primary,
        'onPrimary': onPrimary,
        'accent': accent,
        'onAccent': onAccent,
        'text': text,
        'textMuted': textMuted,
        'danger': danger,
        'onDanger': onDanger,
      };
}

/// Paletas integradas. Copia exacta de `assets/themes/theme.tokens.json`
/// (lo comprueba `test/theme_engine_test.dart`). En E-Ink, `surfaceGlass` y
/// `accent` repiten `surface` y `primary`: el papel es mate y sin acento.
class NudgePalettes {
  NudgePalettes._();

  static const aeroDark = NudgePalette(
    brightness: Brightness.dark,
    bg: Color(0xFF07131E),
    surface: Color(0xFF0F2436),
    surfaceGlass: Color(0x8F163650),
    borderSpecular: Color(0x57B6E8FF),
    primary: Color(0xFF39B8FF),
    onPrimary: Color(0xFF041624),
    accent: Color(0xFF5CE6A0),
    onAccent: Color(0xFF042014),
    text: Color(0xFFF0F8FF),
    textMuted: Color(0xFFA9C4D9),
    danger: Color(0xFFFF5A65),
    onDanger: Color(0xFF2A0306),
  );

  static const aeroLight = NudgePalette(
    brightness: Brightness.light,
    bg: Color(0xFFEAF5FC),
    surface: Color(0xFFFFFFFF),
    surfaceGlass: Color(0xB8FFFFFF),
    borderSpecular: Color(0xEBFFFFFF),
    primary: Color(0xFF0069B4),
    onPrimary: Color(0xFFFFFFFF),
    accent: Color(0xFF0D7A4B),
    onAccent: Color(0xFFFFFFFF),
    text: Color(0xFF0B2235),
    textMuted: Color(0xFF45627A),
    danger: Color(0xFFC62828),
    onDanger: Color(0xFFFFFFFF),
  );

  static const inkBw = NudgePalette(
    brightness: Brightness.light,
    bg: Color(0xFFF2F0EA),
    surface: Color(0xFFEAE7DF),
    surfaceGlass: Color(0xFFEAE7DF),
    borderSpecular: Color(0xFF1A1A1A),
    primary: Color(0xFF111111),
    onPrimary: Color(0xFFF2F0EA),
    accent: Color(0xFF111111),
    onAccent: Color(0xFFF2F0EA),
    text: Color(0xFF111111),
    textMuted: Color(0xFF4A4A46),
    danger: Color(0xFF9E1B1B),
    onDanger: Color(0xFFFFFFFF),
  );

  static const colorPaper = NudgePalette(
    brightness: Brightness.light,
    bg: Color(0xFFF3EFE6),
    surface: Color(0xFFE9E4D8),
    surfaceGlass: Color(0xFFE9E4D8),
    borderSpecular: Color(0xFF6B7278),
    primary: Color(0xFF2F5D73),
    onPrimary: Color(0xFFF7F5EE),
    accent: Color(0xFF2F5D73),
    onAccent: Color(0xFFF7F5EE),
    text: Color(0xFF1A1D1F),
    textMuted: Color(0xFF4E5459),
    danger: Color(0xFF9E1B1B),
    onDanger: Color(0xFFFFFFFF),
  );

  static const nightInk = NudgePalette(
    brightness: Brightness.dark,
    bg: Color(0xFF161614),
    surface: Color(0xFF20201D),
    surfaceGlass: Color(0xFF20201D),
    borderSpecular: Color(0xFF8A877F),
    primary: Color(0xFFDFDBD0),
    onPrimary: Color(0xFF161614),
    accent: Color(0xFFDFDBD0),
    onAccent: Color(0xFF161614),
    text: Color(0xFFE8E5DC),
    textMuted: Color(0xFFA9A59A),
    danger: Color(0xFFFF8A80),
    onDanger: Color(0xFF161614),
  );

  static NudgePalette eInk(EInkMode mode) => switch (mode) {
        EInkMode.inkBw => inkBw,
        EInkMode.colorPaper => colorPaper,
        EInkMode.nightInk => nightInk,
      };
}

/// Medidas de `layout` en los tokens (dp).
class NudgeLayout {
  NudgeLayout._();
  static const double grid = 8;
  static const double icon = 24;
  static const double iconStroke = 1.75;
  static const double touchTarget = 48;
  static const double listDividerIndent = 56;
  static const Size dragHandle = Size(32, 4);
  static const double radiusCardOuter = 20;
  static const double radiusCardPadding = 8;
  static const double radiusCardInner = 12; // exterior = interior + padding
  static const double radiusBubble = 18;
  static const double radiusPill = 999;
}

/// Lo que el `ThemeData` de Material no sabe guardar: vidrio, presencia con
/// forma, fuentes del tema y si hay que apagar fondos y GIFs (E-Ink).
@immutable
class NudgeThemeExt extends ThemeExtension<NudgeThemeExt> {
  const NudgeThemeExt({
    required this.base,
    required this.palette,
    required this.displayFont,
    required this.bodyFont,
    required this.uiFont,
    required this.glass,
    required this.suppressRichMedia,
    required this.monochromePresence,
  });

  final NudgeBaseTheme base;
  final NudgePalette palette;
  final String displayFont;
  final String bodyFont;
  final String uiFont;

  /// Superficies de vidrio con borde especular (Aero '09).
  final bool glass;

  /// E-Ink: sin fondos fotográficos, GIFs ni colores saturados. No borra nada:
  /// solo deja de dibujarlo.
  final bool suppressRichMedia;

  /// E-Ink: el glifo de presencia va en el color del texto; la forma da el
  /// significado.
  final bool monochromePresence;

  static NudgeThemeExt of(BuildContext context) =>
      Theme.of(context).extension<NudgeThemeExt>() ?? NudgeThemeEngine.extFor(NudgePalettes.aeroDark);

  @override
  NudgeThemeExt copyWith({bool? suppressRichMedia}) => NudgeThemeExt(
        base: base,
        palette: palette,
        displayFont: displayFont,
        bodyFont: bodyFont,
        uiFont: uiFont,
        glass: glass,
        suppressRichMedia: suppressRichMedia ?? this.suppressRichMedia,
        monochromePresence: monochromePresence,
      );

  @override
  NudgeThemeExt lerp(covariant ThemeExtension<NudgeThemeExt>? other, double t) =>
      t < 0.5 || other is! NudgeThemeExt ? this : other;
}

/// Construye los `ThemeData` (Material 3) de los temas integrados.
class NudgeThemeEngine {
  NudgeThemeEngine._();

  /// [displayFont] y [bodyFont] (de un Nudge Space) solo se respetan si son
  /// fuentes incluidas o una `CustomTheme_` cargada; si no, la del tema.
  static NudgeThemeExt extFor(NudgePalette p, {bool readingMode = false, String? displayFont, String? bodyFont}) {
    final eInk = p == NudgePalettes.inkBw || p == NudgePalettes.colorPaper || p == NudgePalettes.nightInk;
    final fonts = NudgeFontRegistry.instance;
    String pick(String family, {bool body = false}) => fonts.resolveSafeFontFamily(
          family,
          isEInkMode: eInk,
          isReadingMode: readingMode,
          forBodyText: body,
        );
    return NudgeThemeExt(
      base: eInk ? NudgeBaseTheme.eInkPaper : NudgeBaseTheme.aero09,
      palette: p,
      displayFont: pick(displayFont ?? (eInk ? 'Literata' : 'Exo2')),
      bodyFont: pick(bodyFont ?? (eInk ? 'Literata' : 'Nunito'), body: true),
      uiFont: pick(eInk ? 'AtkinsonHyperlegible' : 'Inter', body: true),
      glass: !eInk,
      suppressRichMedia: eInk || readingMode,
      monochromePresence: eInk,
    );
  }

  static ThemeData build(NudgePalette p, {bool readingMode = false, String? displayFont, String? bodyFont}) {
    final ext = extFor(p, readingMode: readingMode, displayFont: displayFont, bodyFont: bodyFont);
    final scheme = ColorScheme(
      brightness: p.brightness,
      primary: p.primary,
      onPrimary: p.onPrimary,
      secondary: p.accent,
      onSecondary: p.onAccent,
      error: p.danger,
      onError: p.onDanger,
      surface: p.surface,
      onSurface: p.text,
      onSurfaceVariant: p.textMuted,
      outline: Color.alphaBlend(p.textMuted.withValues(alpha: 0.6), p.surface),
      outlineVariant: Color.alphaBlend(p.textMuted.withValues(alpha: 0.25), p.surface),
      surfaceContainerLowest: p.bg,
      surfaceContainerLow: Color.alphaBlend(p.surface.withValues(alpha: 0.5), p.bg),
      surfaceContainer: p.surface,
      surfaceContainerHigh: Color.alphaBlend(p.text.withValues(alpha: 0.04), p.surface),
      surfaceContainerHighest: Color.alphaBlend(p.text.withValues(alpha: 0.08), p.surface),
    );
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      fontFamily: ext.uiFont,
      materialTapTargetSize: MaterialTapTargetSize.padded,
    );
    final text = base.textTheme.apply(bodyColor: p.text, displayColor: p.text);
    TextStyle? display(TextStyle? s) => s?.copyWith(fontFamily: ext.displayFont);
    TextStyle? body(TextStyle? s) => s?.copyWith(fontFamily: ext.bodyFont);
    const fieldRadius = BorderRadius.all(Radius.circular(NudgeLayout.radiusCardInner + 2));
    final fieldBorder = Color.alphaBlend(p.textMuted.withValues(alpha: 0.35), p.surface);

    return base.copyWith(
      scaffoldBackgroundColor: p.bg,
      canvasColor: p.bg,
      extensions: [ext],
      textTheme: text.copyWith(
        displayLarge: display(text.displayLarge),
        displayMedium: display(text.displayMedium),
        displaySmall: display(text.displaySmall),
        headlineLarge: display(text.headlineLarge),
        headlineMedium: display(text.headlineMedium),
        headlineSmall: display(text.headlineSmall),
        bodyLarge: body(text.bodyLarge),
        bodyMedium: body(text.bodyMedium),
      ),
      iconTheme: IconThemeData(size: NudgeLayout.icon, color: p.text),
      appBarTheme: AppBarTheme(
        backgroundColor: p.bg,
        foregroundColor: p.text,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      cardTheme: CardThemeData(
        color: ext.glass ? p.surfaceGlass : p.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(NudgeLayout.radiusCardOuter),
          side: BorderSide(color: p.borderSpecular),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: p.surface,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        dragHandleSize: NudgeLayout.dragHandle,
        dragHandleColor: p.textMuted,
      ),
      dialogTheme: DialogThemeData(backgroundColor: p.surface, surfaceTintColor: Colors.transparent),
      dividerTheme: DividerThemeData(color: fieldBorder, space: 1, thickness: 1),
      listTileTheme: ListTileThemeData(iconColor: p.text, textColor: p.text, minTileHeight: 56),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: p.surface,
        border: OutlineInputBorder(borderRadius: fieldRadius, borderSide: BorderSide(color: fieldBorder)),
        enabledBorder: OutlineInputBorder(borderRadius: fieldRadius, borderSide: BorderSide(color: fieldBorder)),
        focusedBorder: OutlineInputBorder(borderRadius: fieldRadius, borderSide: BorderSide(color: p.primary, width: 1.5)),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: p.text,
        contentTextStyle: TextStyle(color: p.bg, fontFamily: ext.uiFont),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
}

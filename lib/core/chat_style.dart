import 'package:flutter/material.dart';

import 'theme.dart';

/// Colores y formas del área del chat, en un solo lugar.
///
/// Hoy solo existe el estilo base ([ChatStyle.base]), con los mismos valores
/// que antes estaban sueltos en `chat_screen.dart`. Más adelante, Nudge Space
/// podrá derivar otro estilo para la parte cosmética (fondo y burbujas de
/// texto) con [copyWith].
///
/// No es un `ThemeData` a propósito: `showDialog` copia los `Theme` de la
/// pantalla que lo abre, y el tema de un contacto no debe llegar nunca a los
/// diálogos de seguridad. Los avisos del sistema, el compositor, el lienzo de
/// dibujo y las fotos usan siempre [ChatStyle.base].
@immutable
class ChatStyle {
  const ChatStyle({
    required this.background,
    required this.bubbleMine,
    required this.bubbleMineText,
    required this.bubbleMineBorder,
    required this.bubbleMineMeta,
    required this.bubblePeer,
    required this.bubblePeerText,
    required this.bubblePeerBorder,
    required this.meta,
    required this.nudgePill,
    required this.nudgePillBorder,
    required this.nudgePillText,
    required this.composer,
    required this.composerBorder,
    required this.drawingSheet,
    required this.drawingCanvas,
    required this.drawingCanvasBorder,
    this.bubbleRadius = 16,
    this.bubbleTailRadius = 4,
  });

  /// Fondo del chat (el del Scaffold).
  final Color background;

  final Color bubbleMine;
  final Color bubbleMineText;
  final Color bubbleMineBorder;

  /// Hora dentro de la burbuja propia.
  final Color bubbleMineMeta;

  final Color bubblePeer;
  final Color bubblePeerText;
  final Color bubblePeerBorder;

  /// Texto secundario: horas fuera de burbuja, avisos del sistema, chat vacío.
  final Color meta;

  final Color nudgePill;
  final Color nudgePillBorder;
  final Color nudgePillText;

  final Color composer;
  final Color composerBorder;

  final Color drawingSheet;
  final Color drawingCanvas;
  final Color drawingCanvasBorder;

  final double bubbleRadius;

  /// Esquina de la "cola", del lado de quien envía.
  final double bubbleTailRadius;

  static const _muted = Color(0xFF8A8D96);

  static final dark = ChatStyle(
    background: Color(0xFF0C0D10),
    bubbleMine: Color(0xFF1F242D),
    bubbleMineText: Colors.white,
    bubbleMineBorder: NudgeTheme.accent.withValues(alpha: 0.35),
    bubbleMineMeta: Colors.white60,
    bubblePeer: Color(0xFF16181D),
    bubblePeerText: Color(0xFFF4F4F4),
    bubblePeerBorder: Color(0xFF26262A),
    meta: _muted,
    nudgePill: NudgeTheme.accent.withValues(alpha: 0.14),
    nudgePillBorder: NudgeTheme.accent.withValues(alpha: 0.4),
    nudgePillText: NudgeTheme.accent,
    composer: Color(0xFF0C0D10),
    composerBorder: Color(0xFF26262A),
    drawingSheet: Color(0xFF16181D),
    drawingCanvas: Color(0xFF0C0D10),
    drawingCanvasBorder: Color(0xFF26262A),
  );

  static final light = ChatStyle(
    background: Color(0xFFF4F3EF),
    bubbleMine: Color(0xFF121214),
    bubbleMineText: Colors.white,
    bubbleMineBorder: NudgeTheme.accent.withValues(alpha: 0.35),
    bubbleMineMeta: Colors.white60,
    bubblePeer: Colors.white,
    bubblePeerText: Color(0xFF121214),
    bubblePeerBorder: Color(0xFFE2E2E6),
    meta: _muted,
    nudgePill: NudgeTheme.accent.withValues(alpha: 0.14),
    nudgePillBorder: NudgeTheme.accent.withValues(alpha: 0.4),
    nudgePillText: NudgeTheme.accent,
    composer: Color(0xFFF4F3EF),
    composerBorder: Color(0xFFE2E2E6),
    drawingSheet: Color(0xFFF4F3EF),
    drawingCanvas: Colors.white,
    drawingCanvasBorder: Color(0xFFE2E2E6),
  );

  /// El estilo de la app según el brillo del tema actual.
  static ChatStyle base(Brightness brightness) => brightness == Brightness.dark ? dark : light;

  static ChatStyle of(BuildContext context) => base(Theme.of(context).brightness);

  /// Bordes de una burbuja de texto, con la cola del lado de quien envía.
  BorderRadius bubbleBorderRadius({required bool mine}) => BorderRadius.only(
        topLeft: Radius.circular(bubbleRadius),
        topRight: Radius.circular(bubbleRadius),
        bottomLeft: Radius.circular(mine ? bubbleRadius : bubbleTailRadius),
        bottomRight: Radius.circular(mine ? bubbleTailRadius : bubbleRadius),
      );

  ChatStyle copyWith({
    Color? background,
    Color? bubbleMine,
    Color? bubbleMineText,
    Color? bubbleMineBorder,
    Color? bubbleMineMeta,
    Color? bubblePeer,
    Color? bubblePeerText,
    Color? bubblePeerBorder,
    Color? meta,
    Color? nudgePill,
    Color? nudgePillBorder,
    Color? nudgePillText,
    Color? composer,
    Color? composerBorder,
    Color? drawingSheet,
    Color? drawingCanvas,
    Color? drawingCanvasBorder,
    double? bubbleRadius,
    double? bubbleTailRadius,
  }) =>
      ChatStyle(
        background: background ?? this.background,
        bubbleMine: bubbleMine ?? this.bubbleMine,
        bubbleMineText: bubbleMineText ?? this.bubbleMineText,
        bubbleMineBorder: bubbleMineBorder ?? this.bubbleMineBorder,
        bubbleMineMeta: bubbleMineMeta ?? this.bubbleMineMeta,
        bubblePeer: bubblePeer ?? this.bubblePeer,
        bubblePeerText: bubblePeerText ?? this.bubblePeerText,
        bubblePeerBorder: bubblePeerBorder ?? this.bubblePeerBorder,
        meta: meta ?? this.meta,
        nudgePill: nudgePill ?? this.nudgePill,
        nudgePillBorder: nudgePillBorder ?? this.nudgePillBorder,
        nudgePillText: nudgePillText ?? this.nudgePillText,
        composer: composer ?? this.composer,
        composerBorder: composerBorder ?? this.composerBorder,
        drawingSheet: drawingSheet ?? this.drawingSheet,
        drawingCanvas: drawingCanvas ?? this.drawingCanvas,
        drawingCanvasBorder: drawingCanvasBorder ?? this.drawingCanvasBorder,
        bubbleRadius: bubbleRadius ?? this.bubbleRadius,
        bubbleTailRadius: bubbleTailRadius ?? this.bubbleTailRadius,
      );
}

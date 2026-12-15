import 'package:flutter/material.dart';

import '../features/nudge_space/secure_theme.dart';
import '../features/nudge_space/space_theme_scope.dart';
import 'nudge_theme_engine.dart';

/// Colores y formas del área del chat, en un solo lugar.
///
/// El estilo base sale de la paleta del tema integrado activo
/// ([ChatStyle.fromPalette]). Más adelante, Nudge Space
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
    this.bubbleRadius = NudgeLayout.radiusBubble,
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

  /// Estilo del chat derivado de una paleta integrada (Aero '09 o E-Ink).
  factory ChatStyle.fromPalette(NudgePalette p) {
    final glass = p.surfaceGlass != p.surface;
    final line = Color.alphaBlend(p.textMuted.withValues(alpha: 0.35), p.surface);
    return ChatStyle(
      background: p.bg,
      bubbleMine: p.primary,
      bubbleMineText: p.onPrimary,
      bubbleMineBorder: glass ? p.borderSpecular : p.primary,
      bubbleMineMeta: p.onPrimary.withValues(alpha: 0.78),
      bubblePeer: glass ? p.surfaceGlass : p.surface,
      bubblePeerText: p.text,
      bubblePeerBorder: glass ? p.borderSpecular : line,
      meta: p.textMuted,
      nudgePill: p.accent.withValues(alpha: 0.14),
      nudgePillBorder: p.accent.withValues(alpha: 0.4),
      nudgePillText: p.brightness == Brightness.dark ? p.accent : p.text,
      composer: p.surface,
      composerBorder: line,
      drawingSheet: p.surface,
      drawingCanvas: p.bg,
      drawingCanvasBorder: line,
      bubbleRadius: NudgeLayout.radiusBubble,
    );
  }

  static final dark = ChatStyle.fromPalette(NudgePalettes.aeroDark);
  static final light = ChatStyle.fromPalette(NudgePalettes.aeroLight);
  static final Map<NudgePalette, ChatStyle> _cache = {};

  /// El estilo de Aero '09 según el brillo.
  static ChatStyle base(Brightness brightness) => brightness == Brightness.dark ? dark : light;

  /// El estilo del tema integrado activo. Lee el tema base de la app
  /// ([SecureTheme.baseOf]), nunca el `Theme` de un contacto que haya arriba;
  /// solo un [SpaceThemeScope] puede darle otro.
  static ChatStyle of(BuildContext context) {
    // Dentro de un SpaceThemeScope (lista de mensajes con el diseño del
    // contacto), su estilo; en cualquier otro lugar, el del tema base.
    final space = SpaceThemeScope.chatStyleOf(context);
    if (space != null) return space;
    final palette = SecureTheme.baseOf(context).extension<NudgeThemeExt>()?.palette;
    if (palette == null) return base(Theme.of(context).brightness);
    return _cache.putIfAbsent(palette, () => ChatStyle.fromPalette(palette));
  }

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

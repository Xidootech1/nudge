import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nudge/core/chat_style.dart';
import 'package:nudge/core/theme.dart';

/// Fase 0 de Nudge Space: los colores del chat se movieron a ChatStyle sin
/// cambiar nada visible. Estos valores son los que antes estaban escritos a
/// mano en chat_screen.dart.
void main() {
  test('el estilo oscuro conserva los colores de antes', () {
    final s = ChatStyle.dark;
    expect(s.background, NudgeTheme.dark.scaffoldBackgroundColor);
    expect(s.bubbleMine, const Color(0xFF1F242D));
    expect(s.bubbleMineText, Colors.white);
    expect(s.bubbleMineBorder, NudgeTheme.accent.withValues(alpha: 0.35));
    expect(s.bubbleMineMeta, Colors.white60);
    expect(s.bubblePeer, const Color(0xFF16181D));
    expect(s.bubblePeerText, const Color(0xFFF4F4F4));
    expect(s.bubblePeerBorder, const Color(0xFF26262A));
    expect(s.meta, const Color(0xFF8A8D96));
    expect(s.nudgePill, NudgeTheme.accent.withValues(alpha: 0.14));
    expect(s.nudgePillBorder, NudgeTheme.accent.withValues(alpha: 0.4));
    expect(s.nudgePillText, NudgeTheme.accent);
    expect(s.composer, const Color(0xFF0C0D10));
    expect(s.composerBorder, const Color(0xFF26262A));
    expect(s.drawingSheet, const Color(0xFF16181D));
    expect(s.drawingCanvas, const Color(0xFF0C0D10));
    expect(s.drawingCanvasBorder, const Color(0xFF26262A));
  });

  test('el estilo claro conserva los colores de antes', () {
    final s = ChatStyle.light;
    expect(s.background, NudgeTheme.light.scaffoldBackgroundColor);
    expect(s.bubbleMine, const Color(0xFF121214));
    expect(s.bubbleMineText, Colors.white);
    expect(s.bubblePeer, Colors.white);
    expect(s.bubblePeerText, const Color(0xFF121214));
    expect(s.bubblePeerBorder, const Color(0xFFE2E2E6));
    expect(s.meta, const Color(0xFF8A8D96));
    expect(s.composer, const Color(0xFFF4F3EF));
    expect(s.composerBorder, const Color(0xFFE2E2E6));
    expect(s.drawingSheet, const Color(0xFFF4F3EF));
    expect(s.drawingCanvas, Colors.white);
    expect(s.drawingCanvasBorder, const Color(0xFFE2E2E6));
  });

  test('la cola de la burbuja va del lado de quien envía', () {
    final mine = ChatStyle.dark.bubbleBorderRadius(mine: true);
    final peer = ChatStyle.dark.bubbleBorderRadius(mine: false);
    expect(mine.bottomRight, const Radius.circular(4));
    expect(mine.bottomLeft, const Radius.circular(16));
    expect(peer.bottomLeft, const Radius.circular(4));
    expect(peer.bottomRight, const Radius.circular(16));
  });

  test('base() sigue el brillo del tema', () {
    expect(ChatStyle.base(Brightness.dark), same(ChatStyle.dark));
    expect(ChatStyle.base(Brightness.light), same(ChatStyle.light));
  });

  test('copyWith cambia solo lo pedido', () {
    final s = ChatStyle.dark.copyWith(bubblePeer: const Color(0xFFFF00FF), bubbleRadius: 0);
    expect(s.bubblePeer, const Color(0xFFFF00FF));
    expect(s.bubbleRadius, 0);
    expect(s.bubbleMine, ChatStyle.dark.bubbleMine);
    expect(s.composer, ChatStyle.dark.composer);
  });
}

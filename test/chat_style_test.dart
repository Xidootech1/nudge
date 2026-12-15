import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nudge/core/chat_style.dart';
import 'package:nudge/core/nudge_theme_engine.dart';
import 'package:nudge/core/theme.dart';
import 'package:nudge/core/wcag.dart';

/// Los colores del chat salen de la paleta del tema integrado (Fase 1).
void main() {
  test('el estilo sale de la paleta del tema integrado', () {
    for (final p in [NudgePalettes.aeroDark, NudgePalettes.aeroLight, NudgePalettes.inkBw, NudgePalettes.nightInk]) {
      final s = ChatStyle.fromPalette(p);
      expect(s.background, p.bg);
      expect(s.bubbleMine, p.primary);
      expect(s.bubbleMineText, p.onPrimary);
      expect(s.bubblePeerText, p.text);
      expect(s.meta, p.textMuted);
      expect(s.composer, p.surface);
      expect(s.bubbleRadius, NudgeLayout.radiusBubble);
    }
    expect(ChatStyle.dark.background, NudgeTheme.dark.scaffoldBackgroundColor);
    expect(ChatStyle.light.background, NudgeTheme.light.scaffoldBackgroundColor);
  });

  test('texto de las burbujas legible (WCAG AA) en todos los temas', () {
    for (final p in [NudgePalettes.aeroDark, NudgePalettes.aeroLight, NudgePalettes.inkBw, NudgePalettes.colorPaper, NudgePalettes.nightInk]) {
      final s = ChatStyle.fromPalette(p);
      final peer = Wcag.over(s.bubblePeer, s.background);
      expect(Wcag.contrast(s.bubblePeerText, peer), greaterThanOrEqualTo(Wcag.textMin));
      expect(Wcag.contrast(s.bubbleMineText, s.bubbleMine), greaterThanOrEqualTo(Wcag.textMin));
      expect(Wcag.contrast(s.meta, s.background), greaterThanOrEqualTo(Wcag.textMin));
    }
  });

  test('la cola de la burbuja va del lado de quien envía', () {
    final mine = ChatStyle.dark.bubbleBorderRadius(mine: true);
    final peer = ChatStyle.dark.bubbleBorderRadius(mine: false);
    expect(mine.bottomRight, const Radius.circular(4));
    expect(mine.bottomLeft, const Radius.circular(NudgeLayout.radiusBubble));
    expect(peer.bottomLeft, const Radius.circular(4));
    expect(peer.bottomRight, const Radius.circular(NudgeLayout.radiusBubble));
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

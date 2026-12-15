// Estudio S26: la auto-corrección siempre deja texto ≥ 4.5:1 y bordes y
// botones ≥ 3:1, y lo que arma el Estudio es un paquete que el validador acepta.
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nudge/core/nudge_theme_engine.dart';
import 'package:nudge/core/wcag.dart';
import 'package:nudge/features/nudge_space/nudge_space.dart';
import 'package:nudge/widgets/contrast_meter.dart';
import 'package:nudge/widgets/hex_token_field.dart';

Color _random(Random r, {bool alpha = false}) =>
    Color(((alpha ? r.nextInt(256) : 0xFF) << 24) | r.nextInt(0x1000000));

/// Comprueba cada pareja que la app pinta, con transparencias ya compuestas.
void _expectLegible(Map<String, Color> c, String why) {
  final bg = c['bg']!;
  expect((bg.a * 255).round(), 255, reason: '$why: el fondo debe quedar opaco');
  final surface = Wcag.over(c['surface']!, bg);
  final glass = Wcag.over(c['surfaceGlass']!, bg);
  double on(String fg, Color back) => Wcag.contrast(Wcag.over(c[fg]!, back), back);

  for (final t in ['text', 'textMuted']) {
    for (final (name, back) in [('bg', bg), ('surface', surface), ('glass', glass)]) {
      expect(on(t, back), greaterThanOrEqualTo(Wcag.textMin - 0.01), reason: '$why: $t sobre $name');
    }
  }
  for (final k in ['primary', 'borderSpecular']) {
    for (final (name, back) in [('bg', bg), ('surface', surface)]) {
      expect(on(k, back), greaterThanOrEqualTo(Wcag.uiMin - 0.01), reason: '$why: $k sobre $name');
    }
  }
  expect(on('accent', bg), greaterThanOrEqualTo(Wcag.uiMin - 0.01), reason: '$why: accent sobre bg');
  expect(on('onPrimary', Wcag.over(c['primary']!, bg)), greaterThanOrEqualTo(Wcag.textMin - 0.01),
      reason: '$why: onPrimary');
  expect(on('onAccent', Wcag.over(c['accent']!, bg)), greaterThanOrEqualTo(Wcag.textMin - 0.01),
      reason: '$why: onAccent');
}

void main() {
  group('Auto-corregir contraste', () {
    test('con 500 juegos de colores al azar (también transparentes) siempre pasa WCAG AA', () {
      final r = Random(26);
      for (var i = 0; i < 500; i++) {
        final draft = StudioDraft();
        for (final b in Brightness.values) {
          for (final k in spaceColorKeys) {
            draft.setColor(b, k, _random(r, alpha: k != 'bg' && r.nextBool()));
          }
        }
        draft.autoCorrect();
        for (final b in Brightness.values) {
          _expectLegible(draft.colors(b), 'caso $i ${b.name} ${draft.colors(b)}');
        }
      }
    });

    test('el tema hostil (#FFFF00 sobre #FFFF00, bordes magenta) queda legible', () {
      final draft = StudioDraft();
      for (final b in Brightness.values) {
        for (final k in spaceColorKeys) {
          draft.setColor(b, k, k == 'primary' || k == 'accent' || k == 'borderSpecular'
              ? const Color(0xFFFF00FF)
              : const Color(0xFFFFFF00));
        }
      }
      draft.autoCorrect();
      for (final b in Brightness.values) {
        _expectLegible(draft.colors(b), 'hostil ${b.name}');
        expect(draft.colors(b)['bg'], const Color(0xFFFFFF00), reason: 'el fondo elegido se respeta');
      }
    });

    test('la rueda (modo Normal) con 300 colores al azar deja todo legible', () {
      final r = Random(9);
      final draft = StudioDraft();
      for (var i = 0; i < 300; i++) {
        final b = Brightness.values[i % 2];
        draft.applyWheel(b, _random(r));
        _expectLegible(draft.colors(b), 'rueda $i ${b.name}');
      }
    });

    test('lo que se ve en la vista previa es la paleta corregida', () {
      final draft = StudioDraft()..setColor(Brightness.light, 'text', const Color(0xFFFEFEFE));
      final p = draft.palette(Brightness.light);
      expect(Wcag.contrast(p.text, p.bg), greaterThanOrEqualTo(Wcag.textMin - 0.01));
    });
  });

  group('Campos y medidores', () {
    test('HexTokenField.parse acepta #RRGGBB y #RRGGBBAA y rechaza lo demás', () {
      expect(HexTokenField.parse('#FFFF00'), const Color(0xFFFFFF00));
      expect(HexTokenField.parse('ff00ff'), const Color(0xFFFF00FF));
      expect(HexTokenField.parse('#11223380'), const Color(0x80112233));
      for (final bad in ['', '#FFF', '#GGGGGG', '#1234567', 'url(x)', 'rgb(1,2,3)', '#FFFF00 ; x']) {
        expect(HexTokenField.parse(bad), isNull, reason: bad);
      }
      for (final c in [const Color(0xFF0A0B0C), const Color(0x800A0B0C)]) {
        expect(HexTokenField.parse(HexTokenField.toHex(c)), c);
      }
    });

    test('ContrastMeter aprueba y reprueba según el mínimo', () {
      const yellow = Color(0xFFFFFF00);
      expect(const ContrastMeter(label: 'x', foreground: yellow, background: yellow).passes, isFalse);
      expect(const ContrastMeter(label: 'x', foreground: Color(0xFF000000), background: yellow).passes, isTrue);
      const gray = ContrastMeter(
          label: 'x', foreground: Color(0xFF949494), background: Color(0xFFFFFFFF), minimum: Wcag.uiMin);
      expect(gray.passes, isTrue);
      expect(const ContrastMeter(label: 'x', foreground: Color(0xFF949494), background: Color(0xFFFFFFFF)).passes,
          isFalse);
    });

    testWidgets('el medidor dice si pasa con icono y texto, no solo con color', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: Column(children: [
            ContrastMeter(label: 'malo', foreground: Color(0xFFFFFF00), background: Color(0xFFFFFF00)),
            ContrastMeter(label: 'bueno', foreground: Color(0xFF000000), background: Color(0xFFFFFFFF)),
          ]),
        ),
      ));
      expect(find.byType(Icon), findsNWidgets(2));
      final icons = tester.widgetList<Icon>(find.byType(Icon)).map((i) => i.icon).toSet();
      expect(icons.length, 2, reason: 'aprobado y reprobado usan iconos distintos');
    });
  });

  group('Publicar', () {
    test('el Estudio arma un paquete que el validador acepta, con la rev pedida', () {
      final draft = StudioDraft()
        ..name = 'Mi espacio'
        ..headline = 'Hola'
        ..bio = 'Dibujo y escucho música.';
      draft.setColor(Brightness.dark, 'text', const Color(0xFF101010));
      draft.autoCorrect();
      final space = NudgeSpacePackage.parse(draft.buildPackage(rev: 7));
      expect(space.manifest.rev, 7);
      expect(space.manifest.name, 'Mi espacio');
      expect(space.manifest.headline, 'Hola');
      _expectLegible(space.manifest.colors!.of(Brightness.dark), 'paquete oscuro');
    });

    test('E-Ink publica sin colores propios (usa la paleta de papel)', () {
      final draft = StudioDraft()..base = NudgeBaseTheme.eInkPaper;
      final space = NudgeSpacePackage.parse(draft.buildPackage(rev: 1));
      expect(space.manifest.baseTheme, NudgeBaseTheme.eInkPaper);
      expect(space.manifest.colors, isNull);
    });

    test('un borrador vacío cabe holgado en 1.5 MB', () {
      final draft = StudioDraft();
      expect(draft.e2eeBytes, 0);
      expect(draft.fitsBudget, isTrue);
      expect(draft.canAddSticker, isTrue);
    });
  });
}

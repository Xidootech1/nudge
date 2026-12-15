// Motor de temas (Fase 1): los dos temas integrados, su copia exacta de
// theme.tokens.json, contraste WCAG AA y los 4 estados de presencia.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nudge/core/appearance_controller.dart';
import 'package:nudge/core/font_registry.dart';
import 'package:nudge/core/nudge_theme_engine.dart';
import 'package:nudge/core/theme.dart';
import 'package:nudge/core/theme_tokens.dart';
import 'package:nudge/core/wcag.dart';
import 'package:nudge/widgets/presence_glyph.dart';

ThemeTokens loadTokens() => ThemeTokens.parse(File('assets/themes/theme.tokens.json').readAsStringSync());

const allPalettes = <String, NudgePalette>{
  'aero_09/dark': NudgePalettes.aeroDark,
  'aero_09/light': NudgePalettes.aeroLight,
  'e_ink_paper/ink_bw': NudgePalettes.inkBw,
  'e_ink_paper/color_paper': NudgePalettes.colorPaper,
  'e_ink_paper/night_ink': NudgePalettes.nightInk,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('tokens', () {
    test('solo hay 2 temas integrados y sin URLs', () {
      final t = loadTokens();
      expect(t.builtInThemes, ['aero_09', 'e_ink_paper']);
      expect(t.themes.keys.toSet(), {'aero_09', 'e_ink_paper'});
      expect(NudgeBaseTheme.values.map((b) => b.id).toList(), t.builtInThemes);
      expect(t.meta['allowExternalUrls'], isFalse);
      final raw = File('assets/themes/theme.tokens.json').readAsStringSync();
      expect(RegExp(r'[a-zA-Z][a-zA-Z0-9+.-]*://').hasMatch(raw), isFalse, reason: 'tokens sin URLs');
    });

    test('las paletas de Dart son copia exacta del JSON', () {
      final t = loadTokens();
      void same(Map<String, Color> json, NudgePalette p, String name, {Map<String, String> alias = const {}}) {
        final dart = p.toTokenMap();
        for (final key in dart.keys) {
          final jsonKey = alias[key] ?? key;
          expect(json.containsKey(jsonKey), isTrue, reason: '$name: falta $jsonKey en el JSON');
          expect(dart[key]!.toARGB32(), json[jsonKey]!.toARGB32(), reason: '$name.$key');
        }
      }

      same(t.aeroColors('dark'), NudgePalettes.aeroDark, 'aero dark');
      same(t.aeroColors('light'), NudgePalettes.aeroLight, 'aero light');
      // E-Ink: mate y sin acento; esas claves repiten surface/border/primary.
      const eInkAlias = {
        'surfaceGlass': 'surface',
        'borderSpecular': 'border',
        'accent': 'primary',
        'onAccent': 'onPrimary',
      };
      for (final m in EInkMode.values) {
        same(t.eInkColors(m.id), NudgePalettes.eInk(m), 'e-ink ${m.id}', alias: eInkAlias);
      }
    });

    test('los 4 estados coinciden con el JSON (color, forma y dbValue fijo)', () {
      final t = loadTokens();
      const shapes = {
        'circle_filled': PresenceShape.circleFilled,
        'clock_half': PresenceShape.clockHalf,
        'square_bar': PresenceShape.squareBar,
        'ring_dashed': PresenceShape.ringDashed,
      };
      expect(NudgeStatus.values.map((s) => s.dbValue).toList(), ['available', 'busy', 'urgent', 'invisible']);
      expect(t.presence.length, 4);
      for (final s in NudgeStatus.values) {
        final j = t.presence[s.tokenKey]!;
        expect(j['label'], s.label);
        expect(j['dbValue'], s.dbValue);
        expect(ThemeTokens.parseColor((j['color'] as Map)[r'$value'] as String).toARGB32(), s.color.toARGB32());
        expect(ThemeTokens.parseColor((j['colorOnLight'] as Map)[r'$value'] as String).toARGB32(), s.colorOnLight.toARGB32());
        expect(shapes[j['eInkShape']], s.shape);
      }
      expect(NudgeStatus.values.map((s) => s.shape).toSet().length, 4, reason: 'cada estado con su forma');
    });

    test('rgba() y #RRGGBBAA se leen igual', () {
      expect(ThemeTokens.parseColor('rgba(22, 54, 80, 0.56)').toARGB32(), 0x8F163650);
      expect(ThemeTokens.parseColor('#16365090').toARGB32(), 0x90163650);
      for (final bad in ['url(x)', 'https://x/y.png', '#12', 'rgba(300,0,0,1)', 'red']) {
        expect(() => ThemeTokens.parseColor(bad), throwsFormatException, reason: bad);
      }
    });

    test('los límites del esquema personalizado son los acordados', () {
      final l = loadTokens().limits;
      expect(l['packageTotalE2eeBytes'], 1572864);
      expect(l['customFontBytes'], NudgeFontRegistry.maxCustomFontBytes);
      expect(l['maxStickers'], 4);
    });
  });

  group('WCAG AA', () {
    for (final e in allPalettes.entries) {
      final p = e.value;
      test(e.key, () {
        void pair(String what, Color fg, Color bg, double min) {
          final opaqueBg = Wcag.over(bg, p.bg);
          final ratio = Wcag.contrast(Wcag.over(fg, opaqueBg), opaqueBg);
          expect(ratio, greaterThanOrEqualTo(min), reason: '${e.key} $what = ${ratio.toStringAsFixed(2)}');
        }

        for (final bg in {'bg': p.bg, 'surface': p.surface, 'surfaceGlass': p.surfaceGlass}.entries) {
          pair('text/${bg.key}', p.text, bg.value, Wcag.textMin);
          pair('textMuted/${bg.key}', p.textMuted, bg.value, Wcag.textMin);
          pair('primary/${bg.key}', p.primary, bg.value, Wcag.uiMin);
          pair('danger/${bg.key}', p.danger, bg.value, Wcag.uiMin);
        }
        pair('onPrimary/primary', p.onPrimary, p.primary, Wcag.textMin);
        pair('onAccent/accent', p.onAccent, p.accent, Wcag.textMin);
        pair('onDanger/danger', p.onDanger, p.danger, Wcag.textMin);
        pair('accent/bg', p.accent, p.bg, Wcag.uiMin);
      });
    }

    testWidgets('presencia ≥ 3:1 en cada tema (color o, en E-Ink, tinta)', (tester) async {
      for (final e in allPalettes.entries) {
        late BuildContext ctx;
        await tester.pumpWidget(MaterialApp(
          theme: NudgeThemeEngine.build(e.value),
          home: Builder(builder: (c) {
            ctx = c;
            return const SizedBox();
          }),
        ));
        await tester.pumpAndSettle(); // el cambio de tema se anima
        for (final s in NudgeStatus.values) {
          for (final bg in [e.value.bg, e.value.surface]) {
            final ratio = Wcag.contrast(s.colorOf(ctx), bg);
            expect(ratio, greaterThanOrEqualTo(Wcag.uiMin), reason: '${e.key} ${s.dbValue} = ${ratio.toStringAsFixed(2)}');
          }
        }
      }
    });

    test('auto-corregir siempre llega al mínimo', () {
      const pairs = [(Color(0xFFFFFF00), Color(0xFFFFFF00)), (Color(0xFF777777), Color(0xFF808080)), (Color(0xFF39B8FF), Color(0xFFEAF5FC))];
      for (final (fg, bg) in pairs) {
        expect(Wcag.contrast(Wcag.ensure(fg, bg), bg), greaterThanOrEqualTo(Wcag.textMin));
        expect(Wcag.contrast(Wcag.ensure(fg, bg, min: Wcag.uiMin), bg), greaterThanOrEqualTo(Wcag.uiMin));
      }
    });
  });

  group('motor', () {
    test('Aero usa Exo2/Nunito/Inter; E-Ink solo tipografías de lectura', () {
      final aero = NudgeThemeEngine.extFor(NudgePalettes.aeroDark);
      expect([aero.displayFont, aero.bodyFont, aero.uiFont], ['Exo2', 'Nunito', 'Inter']);
      expect(aero.glass, isTrue);
      expect(aero.suppressRichMedia, isFalse);
      for (final m in EInkMode.values) {
        final x = NudgeThemeEngine.extFor(NudgePalettes.eInk(m));
        for (final f in [x.displayFont, x.bodyFont, x.uiFont]) {
          expect(NudgeFontRegistry.readingSafeFamilies, contains(f));
        }
        expect(x.suppressRichMedia, isTrue, reason: 'E-Ink apaga fondos y GIFs');
        expect(x.monochromePresence, isTrue);
        expect(x.glass, isFalse);
      }
      final reading = NudgeThemeEngine.extFor(NudgePalettes.aeroDark, readingMode: true);
      expect(NudgeFontRegistry.readingSafeFamilies.containsAll([reading.displayFont, reading.bodyFont, reading.uiFont]), isTrue);
      expect(reading.suppressRichMedia, isTrue);
    });

    test('ThemeData: fondo opaco, drag handle 32×4 y tap targets de 48 dp', () {
      for (final p in allPalettes.values) {
        final t = NudgeThemeEngine.build(p);
        expect(t.useMaterial3, isTrue);
        expect((t.scaffoldBackgroundColor.a * 255).round(), 255);
        expect(t.bottomSheetTheme.dragHandleSize, const Size(32, 4));
        expect(t.materialTapTargetSize, MaterialTapTargetSize.padded);
        expect(t.iconTheme.size, 24);
        expect(t.extension<NudgeThemeExt>(), isNotNull);
      }
    });

    test('AppearanceController guarda y recupera la elección', () async {
      final dir = Directory.systemTemp.createTempSync('appearance');
      final a = AppearanceController.instance
        ..resetForTest()
        ..directoryOverride = () async => dir.path;
      await a.useEInk(EInkMode.colorPaper);
      await a.setShowContactDesigns(false);
      a.resetForTest();
      expect(a.base, NudgeBaseTheme.aero09);
      await a.load();
      expect(a.base, NudgeBaseTheme.eInkPaper);
      expect(a.eInkMode, EInkMode.colorPaper);
      expect(a.showContactDesigns, isFalse);
      expect(a.palette, NudgePalettes.colorPaper);
      await a.toggleEInk();
      expect(a.base, NudgeBaseTheme.aero09);
      a
        ..resetForTest()
        ..directoryOverride = null;
      dir.deleteSync(recursive: true);
    });
  });

  group('assets', () {
    test('cada fuente y licencia del pubspec existe; cada familia del registro está declarada', () {
      final pubspec = File('pubspec.yaml').readAsStringSync().replaceAll('\r\n', '\n');
      for (final m in RegExp(r'asset: (assets/\S+)').allMatches(pubspec)) {
        expect(File(m.group(1)!).existsSync(), isTrue, reason: 'Falta ${m.group(1)}');
      }
      for (final m in RegExp(r'^    - (assets/\S+)$', multiLine: true).allMatches(pubspec)) {
        final path = m.group(1)!;
        final exists = path.endsWith('/') ? Directory(path).existsSync() : File(path).existsSync();
        expect(exists, isTrue, reason: 'Falta $path');
      }
      for (final f in NudgeFontRegistry.bundledFonts) {
        expect(pubspec, contains('family: ${f.family}\n'), reason: f.family);
        expect(File(f.licenseAssetPath!).readAsStringSync(), contains('SIL OPEN FONT LICENSE'), reason: f.family);
      }
      expect(RegExp(r'^\s+google_fonts\s*:', multiLine: true).hasMatch(pubspec), isFalse);
    });

    test('los sonidos incluidos son Ogg Opus reales y cortos', () {
      final files = Directory('assets/audio').listSync().whereType<File>().toList();
      expect(files, isNotEmpty);
      for (final f in files) {
        expect(f.path, endsWith('.ogg'));
        final b = f.readAsBytesSync();
        expect(String.fromCharCodes(b.sublist(0, 4)), 'OggS', reason: f.path);
        expect(String.fromCharCodes(b.sublist(28, 36)), 'OpusHead', reason: f.path);
        expect(b.length, lessThan(100 * 1024));
      }
    });
  });

  testWidgets('PresenceGlyph dibuja los 4 estados en E-Ink sin errores', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: NudgeThemeEngine.build(NudgePalettes.inkBw),
      home: Row(children: [for (final s in NudgeStatus.values) PresenceGlyph(status: s, size: 16)]),
    ));
    expect(find.byType(PresenceGlyph), findsNWidgets(4));
    expect(find.bySemanticsLabel('Solo urgencias'), findsOneWidget);
  });
}

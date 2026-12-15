// Fase 4: el diseño del contacto vive solo dentro de SpaceThemeScope. Fuera
// de ese subárbol (cabecera del chat, resto de la app, MaterialApp) todo
// sigue con el tema integrado, y el ajuste global no cambia nunca.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nudge/core/appearance_controller.dart';
import 'package:nudge/core/chat_style.dart';
import 'package:nudge/core/nudge_theme_engine.dart';
import 'package:nudge/core/theme.dart';
import 'package:nudge/features/nudge_space/nudge_space.dart';
import 'package:nudge/screens/chat_screen.dart';
import 'package:nudge/screens/nudge_space_screen.dart';
import 'package:nudge/services/chat_service.dart';

import 'support/space_fixtures.dart';

const _peer = ContactProfile(
  id: 'peer-1',
  username: 'ana',
  displayName: 'Ana',
  subnick: '',
  status: NudgeStatus.available,
  relationStatus: 'accepted',
);

NudgeSpace _hostile({String base = 'aero_09'}) {
  final m = baseManifest()..['baseTheme'] = base;
  if (base == 'e_ink_paper') {
    m['eInkMode'] = 'ink_bw';
    m.remove('color');
  }
  return parse(buildPackage(manifest: m));
}

SpaceDesign? _resolve(NudgeSpace? s, {bool eInk = false, bool reading = false, bool enabled = true}) =>
    SpaceDesign.resolve(s, brightness: Brightness.light, viewerEInk: eInk, readingMode: reading, enabled: enabled);

void main() {
  setUp(() => AppearanceController.instance.resetForTest());

  group('SpaceDesign.resolve', () {
    test('sin Space, apagado, en E-Ink o en Modo Lectura no hay diseño', () {
      final space = _hostile();
      expect(_resolve(null), isNull);
      expect(_resolve(space, enabled: false), isNull);
      expect(_resolve(space, eInk: true), isNull);
      expect(_resolve(space, reading: true), isNull);
      expect(_resolve(space), isNotNull);
    });

    test('el diseño hostil se corrige a WCAG antes de pintarse', () {
      final d = _resolve(_hostile())!;
      expect(d.palette.bg, contactYellow);
      expect(d.palette.text, isNot(contactYellow));
      expect(d.wallpaper, isNotNull);
    });

    test('un contacto con base E-Ink usa la paleta de papel y sin fondo de pantalla', () {
      final space = _hostile(base: 'e_ink_paper');
      expect(space.manifest.baseTheme, NudgeBaseTheme.eInkPaper);
      final d = _resolve(space)!;
      expect(d.palette, NudgePalettes.eInk(EInkMode.inkBw));
      expect(d.wallpaper, isNull, reason: 'E-Ink apaga fondos y GIFs');
    });
  });

  group('SpaceThemeScope', () {
    testWidgets('solo el subárbol cambia: MaterialApp y la cabecera siguen con el tema base', (tester) async {
      final base = AppearanceController.instance.themeData;
      final baseScheme = base.colorScheme;
      final design = _resolve(_hostile())!;
      await tester.pumpWidget(MaterialApp(
        theme: base,
        home: Scaffold(
          appBar: ChatAppBar(
            peer: _peer,
            nudgeCooldown: 0,
            timerLabel: null,
            hasSpace: true,
            showDesign: true,
            readingMode: false,
            onNudge: () {},
            onOpenSpace: () {},
            onMenu: (_) {},
          ),
          body: SpaceThemeScope(design: design, child: const Center(child: Text('dentro'))),
        ),
      ));

      final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(identical(app.theme, base), isTrue, reason: 'MaterialApp.theme no se reemplaza');

      final header = tester.element(find.text('Ana'));
      expect(Theme.of(header).colorScheme.primary, baseScheme.primary);
      expect(Theme.of(header).scaffoldBackgroundColor, isNot(contactYellow));
      expect(SpaceThemeScope.chatStyleOf(header), isNull);

      final inside = tester.element(find.text('dentro'));
      expect(Theme.of(inside).scaffoldBackgroundColor, contactYellow);
      expect(identical(ChatStyle.of(inside), design.chatStyle), isTrue);
      expect(ChatStyle.of(header), isNot(same(design.chatStyle)));

      // El fondo de pantalla del contacto se pinta solo dentro.
      expect(find.byType(Image), findsOneWidget);
      expect(find.descendant(of: find.byType(SpaceThemeScope), matching: find.byType(Image)), findsOneWidget);
    });

    testWidgets('sin diseño no envuelve con Theme ni fondo', (tester) async {
      final base = AppearanceController.instance.themeData;
      await tester.pumpWidget(MaterialApp(
        theme: base,
        home: const SpaceThemeScope(design: null, child: Text('dentro')),
      ));
      final inside = tester.element(find.text('dentro'));
      expect(Theme.of(inside).colorScheme.primary, base.colorScheme.primary);
      expect(SpaceThemeScope.chatStyleOf(inside), isNull);
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('las animaciones se pausan en segundo plano y vuelven al regresar', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: SpaceThemeScope(design: _resolve(_hostile()), child: const Text('dentro')),
      ));
      bool ticking() => TickerMode.valuesOf(tester.element(find.text('dentro'))).enabled;
      expect(ticking(), isTrue);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(ticking(), isFalse);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(ticking(), isTrue);

      await tester.pumpWidget(MaterialApp(
        home: SpaceThemeScope(design: _resolve(_hostile()), animate: false, child: const Text('dentro')),
      ));
      expect(ticking(), isFalse);
    });
  });

  group('Ajustes globales', () {
    testWidgets('abrir el Nudge Space hostil no cambia el tema global', (tester) async {
      final a = AppearanceController.instance;
      final before = (a.base, a.palette, a.readingMode, a.showContactDesigns);
      final beforeScheme = a.themeData.colorScheme;
      await tester.pumpWidget(MaterialApp(
        theme: a.themeData,
        home: NudgeSpaceView(peer: _peer, space: _hostile(), showDesign: true),
      ));
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      expect((a.base, a.palette, a.readingMode, a.showContactDesigns), before);
      expect(a.themeData.colorScheme, beforeScheme);
    });

    testWidgets('con "Mostrar diseños de contactos" apagado el Space usa mis colores', (tester) async {
      final a = AppearanceController.instance;
      final dir = Directory.systemTemp.createTempSync('nudge_appearance');
      a.directoryOverride = () async => dir.path;
      await tester.runAsync(() => a.setShowContactDesigns(false));
      addTearDown(() {
        a.directoryOverride = null;
        dir.deleteSync(recursive: true);
      });
      await tester.pumpWidget(MaterialApp(
        theme: a.themeData,
        home: NudgeSpaceView(peer: _peer, space: _hostile(), showDesign: true),
      ));
      await tester.pump();
      expect(find.byType(SpaceThemeScope), findsWidgets);
      final name = tester.element(find.text('Ana').first);
      expect(Theme.of(name).scaffoldBackgroundColor, isNot(contactYellow));
      // Sin diseño: sin fondo ni banner; los stickers se ven, pero quietos.
      final space = _hostile();
      final images = find.descendant(of: find.byType(NudgeSpaceView), matching: find.byType(Image));
      expect(images, findsNWidgets(space.manifest.stickers.length));
      for (final e in images.evaluate()) {
        expect(TickerMode.valuesOf(e).enabled, isFalse, reason: 'GIFs y WebP animados en pausa');
      }
      await tester.pumpWidget(const SizedBox());
    });
  });
}

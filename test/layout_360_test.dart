// S06, S11, S13, S26 y Nudge Space en el teléfono más angosto que soporta
// Nudge (360×640 dp): sin desbordes y con áreas táctiles de 48 dp o más.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nudge/core/theme.dart';
import 'package:nudge/features/nudge_space/nudge_space.dart';
import 'package:nudge/screens/chat_screen.dart';
import 'package:nudge/screens/nudge_space_screen.dart';
import 'package:nudge/screens/theme_studio_screen.dart';
import 'package:nudge/services/chat_service.dart';
import 'package:nudge/widgets/presence_card.dart';

import 'support/space_fixtures.dart';

const _peer = ContactProfile(
  id: 'peer-1',
  username: 'una_persona_con_usuario_larguisimo',
  displayName: 'Alguien Con Un Nombre Larguísimo De Verdad Muy Largo',
  subnick: 'Un subnick que tampoco cabe en una pantalla de 360 dp de ancho',
  status: NudgeStatus.busy,
  relationStatus: 'accepted',
);

Future<void> _phone(WidgetTester tester) async {
  tester.view.physicalSize = const Size(360, 640);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Widget _app(Widget home, {ThemeData? theme}) => MaterialApp(
      theme: theme ?? NudgeTheme.light,
      builder: (context, c) => SecureBaseTheme(data: Theme.of(context), child: c!),
      home: home,
    );

void _expectTarget(WidgetTester tester, Finder f) {
  expect(f, findsWidgets);
  for (final e in f.evaluate()) {
    final size = (e.renderObject! as RenderBox).size;
    expect(size.width, greaterThanOrEqualTo(48), reason: '$f ancho ${size.width}');
    expect(size.height, greaterThanOrEqualTo(48), reason: '$f alto ${size.height}');
  }
}

ChatAppBar _bar({int cooldown = 0, String? timer = '1 h', bool hasSpace = true}) => ChatAppBar(
      peer: _peer,
      nudgeCooldown: cooldown,
      timerLabel: timer,
      hasSpace: hasSpace,
      showDesign: true,
      readingMode: false,
      onNudge: () {},
      onOpenSpace: () {},
      onMenu: (_) {},
    );

void main() {
  for (final theme in [NudgeTheme.light, NudgeTheme.dark]) {
    final label = theme.brightness.name;

    testWidgets('S11: la cabecera del chat cabe en 360 dp ($label)', (tester) async {
      await _phone(tester);
      for (final cooldown in [0, 5]) {
        await tester.pumpWidget(_app(Scaffold(appBar: _bar(cooldown: cooldown), body: const SizedBox()), theme: theme));
        await tester.pump();
        expect(tester.takeException(), isNull);
        _expectTarget(tester, find.byKey(const Key('nudge-button')));
        _expectTarget(tester, find.byType(PopupMenuButton<String>));
        final header = tester.getSize(find.byKey(const Key('chat-header')));
        expect(header.height, greaterThanOrEqualTo(48));
        expect(find.text(_peer.displayName), findsOneWidget);
      }
    });

    testWidgets('S11: el menú lleva temporizador, número de seguridad, diseño y Modo Lectura ($label)',
        (tester) async {
      await _phone(tester);
      final picked = <String>[];
      var opened = 0;
      await tester.pumpWidget(_app(
        Scaffold(
          appBar: ChatAppBar(
            peer: _peer,
            nudgeCooldown: 0,
            timerLabel: null,
            hasSpace: true,
            showDesign: false,
            readingMode: false,
            onNudge: () {},
            onOpenSpace: () => opened++,
            onMenu: picked.add,
          ),
        ),
        theme: theme,
      ));
      await tester.tap(find.byKey(const Key('chat-header')));
      expect(opened, 1, reason: 'Tocar la cabecera abre el Nudge Space');

      await tester.tap(find.byType(PopupMenuButton<String>));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      for (final t in ['Mensajes temporales', 'Número de seguridad', 'Ver diseño de @${_peer.username}', 'Modo Lectura']) {
        expect(find.text(t), findsOneWidget, reason: t);
      }
      await tester.tap(find.text('Número de seguridad'));
      await tester.pumpAndSettle();
      expect(picked, ['safety']);
    });

    testWidgets('S13: la paleta del lienzo no desborda y sus colores miden 48 dp ($label)', (tester) async {
      await _phone(tester);
      await tester.pumpWidget(_app(const Scaffold(body: DrawingCanvasSheet()), theme: theme));
      await tester.pump();
      expect(tester.takeException(), isNull);
      final palette = find.byKey(const Key('drawing-palette'));
      expect(palette, findsOneWidget);
      final dots = find.descendant(of: palette, matching: find.byType(InkResponse));
      expect(dots.evaluate().length, greaterThanOrEqualTo(6));
      _expectTarget(tester, dots);
      expect(tester.getRect(palette).right, lessThanOrEqualTo(360));
    });

    testWidgets('S06: la tarjeta de presencia cabe en 360 dp ($label)', (tester) async {
      await _phone(tester);
      await tester.pumpWidget(_app(
        Scaffold(
          body: PresenceCard(
            displayName: _peer.displayName,
            status: NudgeStatus.urgent,
            subnick: _peer.subnick,
            onStatus: (_) {},
            onEditSubnick: () {},
            onOpenStudio: () {},
          ),
        ),
        theme: theme,
      ));
      expect(tester.takeException(), isNull);
      _expectTarget(tester, find.byKey(const Key('status-menu')));
      _expectTarget(tester, find.byType(IconButton));
    });

    testWidgets('Nudge Space cabe en 360 dp con y sin diseño ($label)', (tester) async {
      await _phone(tester);
      final space = parse(buildPackage());
      for (final show in [true, false]) {
        await tester.pumpWidget(_app(NudgeSpaceView(peer: _peer, space: space, showDesign: show), theme: theme));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(SpaceAudioPlayer), findsOneWidget);
      }
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('S26: el Estudio cabe en 360 dp en modo normal y avanzado ($label)', (tester) async {
      await _phone(tester);
      await tester.pumpWidget(_app(const ThemeStudioScreen(), theme: theme));
      await tester.pump();
      expect(tester.takeException(), isNull);
      final advanced = find.byType(Switch);
      if (advanced.evaluate().isNotEmpty) {
        await tester.ensureVisible(advanced.first);
        await tester.tap(advanced.first);
        await tester.pump();
        expect(tester.takeException(), isNull);
      }
      // Recorre toda la pantalla para pintar cada sección.
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -4000));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  }
}

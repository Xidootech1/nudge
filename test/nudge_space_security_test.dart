import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
// Ajusta el nombre del paquete si en pubspec.yaml es distinto de `nudge`.
import 'package:nudge/core/font_registry.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('1. Registro y validación offline de fuentes (NudgeFontRegistry)', () {
    setUp(() {
      NudgeFontRegistry.instance.resetCustomFamiliesForTest();
    });

    test('rechaza URLs externas y path traversal en rutas de fuentes', () {
      const maliciousPaths = <String>[
        'https://evil.example/font.ttf',
        'http://127.0.0.1/leak.otf',
        'ftp://attacker.local/a.ttf',
        '../../etc/passwd',
        '/system/fonts/Roboto.ttf',
        r'..\..\windows\system.ttf',
        'font.ttf\u0000.png',
      ];

      for (final path in maliciousPaths) {
        expect(
          () => NudgeFontRegistry.assertSafeRelativeAssetPath(path),
          throwsA(isA<FontValidationException>()),
          reason: 'Debe bloquear la ruta maliciosa: $path',
        );
      }

      expect(
        () => NudgeFontRegistry.assertSafeRelativeAssetPath('custom_font.ttf'),
        returnsNormally,
      );
    });

    test('valida magic bytes reales de TTF y OTF y rechaza archivos falsos', () {
      final validTtf = Uint8List.fromList(<int>[0x00, 0x01, 0x00, 0x00, 0x00]);
      final validAppleTtf =
          Uint8List.fromList(<int>[0x74, 0x72, 0x75, 0x65, 0x00]);
      final validOtf = Uint8List.fromList(<int>[0x4F, 0x54, 0x54, 0x4F, 0x00]);
      final fakeText = Uint8List.fromList('<html>not a font</html>'.codeUnits);
      final fakeZip = Uint8List.fromList(<int>[0x50, 0x4B, 0x03, 0x04, 0x14]);

      expect(NudgeFontRegistry.hasValidFontMagicBytes(validTtf), isTrue);
      expect(NudgeFontRegistry.hasValidFontMagicBytes(validAppleTtf), isTrue);
      expect(NudgeFontRegistry.hasValidFontMagicBytes(validOtf), isTrue);
      expect(NudgeFontRegistry.hasValidFontMagicBytes(fakeText), isFalse);
      expect(NudgeFontRegistry.hasValidFontMagicBytes(fakeZip), isFalse);

      expect(
        () => NudgeFontRegistry.validateFontBytes(fakeText),
        throwsA(isA<FontValidationException>()),
      );
    });

    test('rechaza fuentes que superan el límite estricto de 2 MB', () {
      final oversized = Uint8List(NudgeFontRegistry.maxCustomFontBytes + 1);
      oversized[0] = 0x00;
      oversized[1] = 0x01;
      oversized[2] = 0x00;
      oversized[3] = 0x00;

      expect(
        () => NudgeFontRegistry.validateFontBytes(oversized),
        throwsA(isA<FontValidationException>()),
      );
    });

    test('Escudo de Seguridad: campos críticos SIEMPRE usan IBMPlexMono', () {
      final registry = NudgeFontRegistry.instance;

      expect(
        registry.resolveSafeFontFamily('PirataOne', isSecurityField: true),
        equals('IBMPlexMono'),
      );
      expect(
        registry.resolveSafeFontFamily(
          'CustomTheme_malicious',
          isSecurityField: true,
        ),
        equals('IBMPlexMono'),
      );
    });

    test('E-Ink Paper y Modo Lectura fuerzan tipografías legibles', () {
      final registry = NudgeFontRegistry.instance;

      expect(
        registry.resolveSafeFontFamily('PirataOne', isEInkMode: true),
        equals('Literata'),
      );
      expect(
        registry.resolveSafeFontFamily(
          'AtkinsonHyperlegible',
          isEInkMode: true,
        ),
        equals('AtkinsonHyperlegible'),
      );
      expect(
        registry.resolveSafeFontFamily('Silkscreen', isReadingMode: true),
        equals('Inter'),
      );
    });

    test('hace fallback silencioso a Inter ante fuentes desconocidas', () {
      final registry = NudgeFontRegistry.instance;

      expect(
        registry.resolveSafeFontFamily('RobotoFromInternet'),
        equals('Inter'),
      );
      expect(
        registry.resolveSafeFontFamily('https://fonts.example/x.ttf'),
        equals('Inter'),
      );
    });
  });

  group('2. Escáner estático anti-fugas de IP en módulos de temas y Nudge Space', () {
    test('prohíbe llamadas de red y cargadores remotos en archivos de tema/espacio', () {
      final libDir = Directory('lib');
      if (!libDir.existsSync()) {
        return;
      }

      const forbiddenTokens = <String>[
        'Image.network',
        'NetworkImage',
        'WebView',
        'google_fonts',
        'UrlSource',
        'setUrl(',
        'AudioSource.uri',
        'http://',
        'https://',
        'HttpClient(',
        'package:http/',
        'Socket.connect',
      ];

      final targetKeywords = <String>[
        'theme',
        'font',
        'nudge_space',
        'space',
        'studio',
      ];

      final violations = <String>[];

      for (final entity in libDir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;

        final normalizedPath = entity.path.replaceAll(r'\', '/').toLowerCase();
        final isThemeOrSpaceFile =
            targetKeywords.any((k) => normalizedPath.contains(k));
        if (!isThemeOrSpaceFile) continue;

        final lines = entity.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final trimmed = lines[i].trim();
          // Ignorar comentarios de línea y constantes explícitas de lista negra.
          // Solo font_registry.dart (contrato) y líneas marcadas una por una con
          // `// scanner:blocklist` quedan exentas; ningún archivo entero más.
          if (trimmed.startsWith('//') ||
              trimmed.startsWith('*') ||
              trimmed.startsWith('///') ||
              trimmed.endsWith('// scanner:blocklist') ||
              normalizedPath.endsWith('font_registry.dart')) {
            continue;
          }
          for (final token in forbiddenTokens) {
            if (trimmed.contains(token)) {
              violations.add('${entity.path}:${i + 1} contiene "$token"');
            }
          }
        }
      }

      expect(
        violations,
        isEmpty,
        reason:
            'Se detectaron posibles fugas de IP/red en módulos de temas o Nudge Space:\n'
            '${violations.join('\n')}',
      );
    });
  });

  group('3. Validación de activos multimedia y Escudo de Seguridad (completar en Fase 2-3)', () {
    test(
      'TODO Fase 2: conectar validador de .nudgespace (límites 1.5 MB, EXIF, zip bombs, magic bytes GIF/WebP/MP3/OGG)',
      () {
        // Claude debe conectar aquí el ThemeAssetValidator / NudgeSpaceParser real
        // probando: paquete > 1.5 MB, fondo > 300 KB E2EE, > 4 stickers,
        // zip bomb (flujo descomprimido), path traversal `../`, magic bytes falsos
        // y URLs externas en space.json.
      },
      skip: 'Conectar al parser real al finalizar Fase 2',
    );

    test(
      'TODO Fase 3: widget test de aislamiento de Theme en LockScreen, D10/D11 y reproductor pausado',
      () {
        // Claude debe montar un tema hostil (#FFFF00 sobre #FFFF00) y comprobar:
        // 1. LockScreen (S23) usa Theme base y fondo con alpha == 255.
        // 2. Banner de llave cambiada y diálogo D10/D11 mantienen IBMPlexMono.
        // 3. Reproductor de música de Nudge Space arranca con isPlaying == false.
      },
      skip: 'Conectar a los widgets reales al finalizar Fase 3',
    );
  });
}

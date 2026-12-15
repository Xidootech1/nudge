import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
// Ajusta el nombre del paquete si en pubspec.yaml es distinto de `nudge`.
import 'package:nudge/core/font_registry.dart';
import 'package:nudge/features/nudge_space/nudge_space.dart';

import 'support/space_fixtures.dart';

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
      'Fase 2: validador real de .nudgespace (límites 1.5 MB, EXIF, zip bombs, magic bytes GIF/WebP/MP3/OGG)',
      () {
        // Todo corre en una zona donde abrir red o disco revienta.
        expect(parse(buildPackage()).manifest.name, 'Mi espacio', reason: 'El paquete de control es válido');

        // Paquete > 1.5 MB.
        final huge = buildPackage(extra: [ZipSpec('relleno.bin', noise(1600 * 1024), deflate: false)]);
        expect(huge.length, greaterThan(1536 * 1024));
        expectRejected(huge, SpaceRejectReason.packageTooLarge);

        // Fondo > 300 KB en el paquete E2EE.
        final bigWallpaper = realWebp(340, 340, noisy: true);
        expect(bigWallpaper.length, greaterThan(300 * 1024));
        expectRejected(buildPackage(files: baseFiles()..['wallpaper.webp'] = bigWallpaper), SpaceRejectReason.fileTooLarge);

        // Más de 4 stickers.
        final m = baseManifest();
        final assets = m['assets']! as Map<String, Object?>;
        assets
          ..remove('nudgeSound')
          ..remove('messageSound')
          ..remove('profileMusic')
          ..['stickers'] = [for (var i = 1; i <= 5; i++) 'sticker_$i.webp'];
        final files = <String, List<int>>{
          'wallpaper.webp': realWebp(8, 8),
          'banner.webp': realWebp(8, 8),
          for (var i = 1; i <= 5; i++) 'sticker_$i.webp': realWebp(8, 8),
        };
        expectRejected(buildPackage(manifest: m, files: files), SpaceRejectReason.tooManyStickers);

        // Bomba zip: declara 2 KB y trae 64 MB; se corta en el flujo, antes de 1 MB.
        final bomb = baseManifest();
        final bombFiles = baseFiles();
        bomb['sha256'] = {for (final n in usedNames(bomb)) n: sha256Hex(bombFiles[n]!)};
        bombFiles.remove('wallpaper.webp');
        final bombZip = buildZip([
          ZipSpec('space.json', utf8.encode(jsonEncode(bomb))),
          ZipSpec('wallpaper.webp', List<int>.filled(64 * 1024 * 1024, 0), declaredSize: 2048),
          for (final e in bombFiles.entries) ZipSpec(e.key, e.value),
        ]);
        final e = rejectionOf(() => NudgeSpacePackage.parse(bombZip));
        expect(e.reason, SpaceRejectReason.zipBomb);
        expect(e.bytesInflated!, lessThan(1024 * 1024));

        // Path traversal `../` y rutas absolutas, en el zip y en space.json.
        for (final evil in ['../evil.webp', '/etc/passwd', r'..\evil.webp']) {
          expectRejected(buildPackage(extra: [ZipSpec(evil, realWebp(8, 8))]), SpaceRejectReason.invalidPath);
          final mm = baseManifest();
          (mm['assets']! as Map<String, Object?>)['wallpaper'] = evil;
          expectRejected(buildPackage(manifest: mm), SpaceRejectReason.invalidPath);
        }

        // Magic bytes falsos: GIF, WebP, MP3 y OGG con otro contenido.
        final text = utf8.encode('<html>no soy multimedia</html>' * 10);
        for (final (field, name) in [
          ('stickers', 'falso.gif'),
          ('wallpaper', 'falso.webp'),
          ('nudgeSound', 'falso.ogg'),
          ('messageSound', 'falso.mp3'),
        ]) {
          final mm = baseManifest();
          final a = mm['assets']! as Map<String, Object?>;
          final ff = baseFiles();
          if (field == 'stickers') {
            ff.remove('sticker_2.gif');
            a['stickers'] = ['sticker_1.webp', name, 'sticker_3.webp'];
          } else {
            ff.remove(a[field]);
            a[field] = name;
          }
          ff[name] = text;
          expectRejected(buildPackage(manifest: mm, files: ff), SpaceRejectReason.badMagic);
        }
        final mp3AsOgg = baseFiles()..['message.ogg'] = mp3File(durationMs: 500);
        expectRejected(buildPackage(files: mp3AsOgg), SpaceRejectReason.badMagic);

        // URLs externas en space.json.
        for (final url in ['https://evil.example/a.webp', 'http://x.example', 'wss://x.example', '//x.example/a']) {
          final mm = baseManifest();
          (mm['assets']! as Map<String, Object?>)['wallpaper'] = url;
          expectRejected(buildPackage(manifest: mm), SpaceRejectReason.remoteUrl);
          if (url.contains('://')) {
            // En texto libre también: aunque Nudge no abra enlaces, no viajan.
            expectRejected(buildPackage(manifest: baseManifest()..['name'] = 'ver $url'), SpaceRejectReason.remoteUrl);
          }
        }

        // EXIF: lo que importa el Estudio sale sin metadatos.
        final jpeg = jpegWithGps(64, 48);
        expect(containsAscii(jpeg, exifSecret), isTrue);
        final imported = noNetworkNoDisk(
          () => SpaceImporter.importImageSync('foto', jpeg, SpaceAssetRole.wallpaper),
        );
        for (final copy in [imported.local, imported.e2ee]) {
          expect(webpMetadataChunks(copy), isEmpty);
          expect(containsAscii(copy, exifSecret), isFalse);
        }
      },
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

// Pruebas del validador, el empaquetador y el importador de Nudge Space
// (formato 2, Fase 2). El contrato de seguridad vive en
// test/nudge_space_security_test.dart; el material de prueba, en
// test/support/space_fixtures.dart.
//
// Cuatro bloques:
//   1. El validador de paquetes .nudgespace rechaza URLs, archivos pesados,
//      rutas peligrosas, bombas zip, formatos disfrazados, audios largos,
//      huellas falsas e imágenes enormes, y cae a una fuente local si piden
//      una que no viene con la app.
//   2. Un escáner estático recorre lib/features/nudge_space/ y falla si el
//      código (sin comentarios) contiene algo que pueda abrir una conexión.
//   3. Widgets de seguridad (candado, aviso de llave cambiada, número de
//      seguridad) ignoran el tema del contacto; el reproductor arranca en pausa.
//   4. El importador local quita EXIF/GPS y etiquetas, ajusta tamaños y
//      recorta la música; lo que produce pasa el validador.
//
// Ninguna prueba se relaja para que pase: si falla, se corrige el código.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:nudge/core/font_registry.dart';
import 'package:nudge/core/nudge_theme_engine.dart';
import 'package:nudge/core/theme.dart';
import 'package:nudge/core/theme_tokens.dart';
import 'package:nudge/core/wcag.dart';
import 'package:nudge/features/nudge_space/nudge_space.dart';
import 'package:nudge/features/nudge_space/space_audio.dart';
import 'package:nudge/screens/lock_screen.dart';
import 'package:nudge/widgets/security_widgets.dart';

import 'support/space_fixtures.dart';

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
// Escáner de fuentes: quita comentarios respetando cadenas (y sus ${...}).
// ---------------------------------------------------------------------------

String stripDartComments(String src) {
  final out = StringBuffer();
  // Pila de contextos: 'code' (con su profundidad de llaves) o una cadena.
  final stack = <_Ctx>[_Ctx.code()];
  var i = 0;
  bool at(String s) => src.startsWith(s, i);
  while (i < src.length) {
    final ctx = stack.last;
    final c = src[i];
    if (ctx.quote == null) {
      if (at('//')) {
        while (i < src.length && src[i] != '\n') {
          i++;
        }
        continue;
      }
      if (at('/*')) {
        var depth = 0;
        while (i < src.length) {
          if (at('/*')) {
            depth++;
            i += 2;
          } else if (at('*/')) {
            depth--;
            i += 2;
            if (depth == 0) break;
          } else {
            i++;
          }
        }
        out.write(' ');
        continue;
      }
      var raw = false;
      var j = i;
      if (c == 'r' && i + 1 < src.length && (src[i + 1] == "'" || src[i + 1] == '"') &&
          (i == 0 || !RegExp(r'[A-Za-z0-9_$]').hasMatch(src[i - 1]))) {
        raw = true;
        j = i + 1;
      }
      final q = src[j];
      if (q == "'" || q == '"') {
        final triple = src.startsWith(q * 3, j);
        final delim = triple ? q * 3 : q;
        out.write(src.substring(i, j + delim.length));
        i = j + delim.length;
        stack.add(_Ctx.string(delim, raw));
        continue;
      }
      if (c == '{') ctx.braces++;
      if (c == '}') {
        if (ctx.braces == 0 && stack.length > 1) {
          stack.removeLast();
          out.write(c);
          i++;
          continue;
        }
        ctx.braces--;
      }
      out.write(c);
      i++;
    } else {
      if (!ctx.raw && c == r'\' && i + 1 < src.length) {
        out.write(src.substring(i, i + 2));
        i += 2;
        continue;
      }
      if (!ctx.raw && at(r'${')) {
        out.write(r'${');
        i += 2;
        stack.add(_Ctx.code());
        continue;
      }
      if (at(ctx.quote!)) {
        out.write(ctx.quote);
        i += ctx.quote!.length;
        stack.removeLast();
        continue;
      }
      out.write(c);
      i++;
    }
  }
  return out.toString();
}

class _Ctx {
  final String? quote;
  final bool raw;
  int braces = 0;
  _Ctx.code()
      : quote = null,
        raw = false;
  _Ctx.string(this.quote, this.raw);
}

final forbiddenPatterns = <String, RegExp>{
  'Image.network': RegExp(r'Image\s*\.\s*network'),
  'NetworkImage': RegExp(r'NetworkImage'),
  'WebView': RegExp(r'web_?view', caseSensitive: false),
  'google_fonts': RegExp(r'google_fonts|GoogleFonts'),
  'http(s)://': RegExp(r'https?://', caseSensitive: false),
  'ws(s)://, ftp://': RegExp(r'(wss?|ftp)://', caseSensitive: false),
  'UrlSource': RegExp(r'UrlSource'),
  'setUrl': RegExp(r'setUrl'),
  'AudioSource.uri': RegExp(r'AudioSource\s*\.\s*uri'),
  'HttpClient': RegExp(r'HttpClient'),
  'Uri.http(s)': RegExp(r'Uri\s*\.\s*https?\b'),
  'Socket': RegExp(r'\b(Raw|Secure)?(Server)?Socket\b|RawDatagramSocket'),
  'WebSocket': RegExp(r'WebSocket'),
  'InternetAddress': RegExp(r'InternetAddress'),
  'NetworkAssetBundle': RegExp(r'NetworkAssetBundle'),
  'paquetes de red': RegExp(r'''package:(http|dio|web_socket_channel|webview_flutter|cached_network_image|just_audio|audioplayers)/'''),
  'dart:html / package:web': RegExp(r'''['"](dart:html|package:web/)'''),
};

/// dart:io solo se admite con `show` y nombres sin red (descompresión).
const allowedDartIoNames = {'ZLibDecoder'};

List<String> scanSource(String path, String source) {
  final code = stripDartComments(source);
  final problems = <String>[];
  forbiddenPatterns.forEach((label, re) {
    if (re.hasMatch(code)) problems.add('$path: contiene $label');
  });
  for (final m in RegExp(r'''import\s+['"]dart:io['"]([^;]*);''').allMatches(code)) {
    final show = RegExp(r'\bshow\b(.*)').firstMatch(m.group(1)!);
    if (show == null) {
      problems.add("$path: importa dart:io completo (solo se permite 'show ${allowedDartIoNames.join(', ')}')");
      continue;
    }
    final names = show.group(1)!.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty);
    for (final n in names) {
      if (!allowedDartIoNames.contains(n)) problems.add('$path: usa $n de dart:io');
    }
  }
  return problems;
}


// ---------------------------------------------------------------------------
// Tema extremo del contacto (sale de un paquete real).
// ---------------------------------------------------------------------------

ThemeData extremeContactTheme({String background = '#FFFF00'}) {
  final m = baseManifest();
  m['color'] = {'dark': hostileColors(bg: background), 'light': hostileColors(bg: background)};
  final space = parse(buildPackage(manifest: m));
  return space.manifest.colors!.toContactTheme();
}

Widget underContactTheme(Widget child, {ThemeData? contact, bool withBase = true}) {
  final base = NudgeTheme.light;
  return MaterialApp(
    theme: base,
    builder: withBase ? (context, child) => SecureBaseTheme(data: Theme.of(context), child: child!) : null,
    home: Theme(
      data: contact ?? extremeContactTheme(),
      child: DefaultTextStyle(
        style: const TextStyle(color: contactYellow, fontFamily: 'Comic Sans MS', fontSize: 30),
        child: IconTheme(data: const IconThemeData(color: contactMagenta), child: child),
      ),
    ),
  );
}

TextStyle renderedStyle(WidgetTester tester, Finder finder) {
  final paragraph = tester.renderObject<RenderParagraph>(finder);
  return paragraph.text.style!;
}


void main() {
  // =========================================================================
  // 1. Parser y validador .nudgespace
  // =========================================================================
  group('1. Paquete .nudgespace', () {
    test('acepta un paquete válido y lo lee completo en memoria', () {
      final space = parse(buildPackage());
      final m = space.manifest;
      expect(m.name, 'Mi espacio');
      expect(m.rev, 3);
      expect(m.headline, 'Hola');
      expect(m.displayFont, 'Exo2');
      expect(m.bodyFont, 'Nunito');
      expect(m.fontFellBack, isFalse);
      expect(m.wallpaper, 'wallpaper.webp');
      expect(m.banner, 'banner.webp');
      expect(m.nudgeSound, 'nudge.opus');
      expect(m.messageSound, 'message.ogg');
      expect(m.music!.file, 'music.mp3');
      expect(m.music!.title, 'Mi canción');
      expect(m.stickers, hasLength(3));
      expect(m.colors!.light['bg'], contactYellow);
      expect(m.colors!.dark['primary'], contactMagenta);
      expect(space.files.keys, unorderedEquals(baseFiles().keys));
      expect(space.files['wallpaper.webp'], baseFiles()['wallpaper.webp']);
      final media = space.media;
      expect(media['wallpaper.webp']!.format, SpaceMediaFormat.webp);
      expect((media['wallpaper.webp']!.width, media['wallpaper.webp']!.height), (64, 96));
      expect(media['sticker_2.gif']!.frames, 2);
      expect(media['sticker_3.webp']!.frames, 3);
      expect(media['nudge.opus']!.format, SpaceMediaFormat.oggOpus);
      expect(media['nudge.opus']!.durationMs, closeTo(1000, 2));
      expect(media['message.ogg']!.format, SpaceMediaFormat.oggVorbis);
      expect(media['message.ogg']!.durationMs, closeTo(500, 2));
      expect(media['music.mp3']!.format, SpaceMediaFormat.mp3);
      expect(media['music.mp3']!.durationMs, closeTo(2000, 30));
    });

    test('acepta un paquete mínimo (solo nombre) y archivos sin comprimir', () {
      final zip = buildZip([
        ZipSpec(
          'space.json',
          utf8.encode(jsonEncode({'format': 'nudgespace', 'schemaVersion': 2, 'rev': 1, 'name': 'Solo', 'baseTheme': 'aero_09'})),
          deflate: false,
        ),
      ]);
      final space = parse(zip);
      expect(space.manifest.name, 'Solo');
      expect(space.manifest.stickers, isEmpty);
      expect(space.manifest.colors, isNull);
      expect(space.files, isEmpty);
      expect(parse(buildPackage(deflate: false)).files, hasLength(baseFiles().length));
    });

    test('el empaquetador arma lo mismo que acepta, con huellas y sin compresión', () {
      final base = baseFiles();
      final draft = parse(buildPackage(files: base)).manifest;
      final files = {for (final e in base.entries) e.key: Uint8List.fromList(e.value)};
      final zip = noNetworkNoDisk(() => NudgeSpacePackage.build(draft, files));
      expect(zip.length, lessThanOrEqualTo(SpaceLimits.maxPackageBytes));
      final again = parse(zip);
      expect(again.manifest.toJson(), draft.toJson());
      expect(again.manifest.sha256['music.mp3'], sha256Hex(files['music.mp3']!));
      // El primero es space.json, y el resultado no depende de la hora.
      expect(utf8.decode(zip.sublist(30, 30 + 'space.json'.length)), 'space.json');
      expect(NudgeSpacePackage.build(draft, files), zip);
      // Un archivo que falta no se empaqueta.
      expect(
        rejectionOf(() => NudgeSpacePackage.build(draft, Map.of(files)..remove('nudge.opus'))).reason,
        SpaceRejectReason.missingFile,
      );
    });

    test('los límites son exactamente los de theme.tokens.json', () {
      final l = ThemeTokens.parse(File('assets/themes/theme.tokens.json').readAsStringSync()).limits;
      expect(SpaceLimits.maxPackageBytes, l['packageTotalE2eeBytes']);
      expect(SpaceLimits.maxPackageBytes, 1536 * 1024);
      expect(SpaceLimits.maxWallpaperBytes, l['wallpaperE2eeBytes']);
      expect(SpaceLimits.maxWallpaperBytes, 300 * 1024);
      expect(SpaceLimits.maxWallpaperLocalBytes, l['wallpaperLocalBytes']);
      expect(SpaceLimits.maxWallpaperShortSide, l['wallpaperMaxWidth']);
      expect(SpaceLimits.maxWallpaperSide, l['wallpaperMaxHeight']);
      expect(SpaceLimits.maxStickerBytes, l['gifE2eeBytes']);
      expect(SpaceLimits.maxStickerLocalBytes, l['gifLocalBytes']);
      expect(SpaceLimits.maxStickerSide, l['gifMaxDimension']);
      expect(SpaceLimits.maxStickers, l['maxStickers']);
      expect(SpaceLimits.maxStickers, 4);
      expect(SpaceLimits.maxAlertSoundBytes, l['alertSoundBytes']);
      expect(SpaceLimits.maxAlertSoundMs, (l['alertSoundMaxSeconds'] as int) * 1000);
      expect(SpaceLimits.maxProfileMusicLocalBytes, l['profileMusicLocalBytes']);
      expect(SpaceLimits.maxProfileMusicBytes, l['profileMusicE2eeBytes']);
      expect(SpaceLimits.maxProfileMusicShareMs, (l['profileMusicE2eeMaxSeconds'] as int) * 1000);
      expect(SpaceLimits.maxCustomFontBytes, l['customFontBytes']);
      expect(SpaceLimits.maxCustomFontBytes, NudgeFontRegistry.maxCustomFontBytes);
    });

    group('bloquea URLs y rutas remotas', () {
      const remotes = [
        'http://evil.example/a.webp',
        'https://evil.example/a.webp',
        'HTTPS://EVIL.EXAMPLE/A.WEBP',
        'ws://evil.example/s',
        'wss://evil.example/s',
        'ftp://evil.example/a.webp',
        '//evil.example/a.webp',
        'file:///sdcard/a.webp',
        'content://media/external/1',
        'data:image/webp;base64,UklGRg==',
        'javascript:alert(1)',
        r'\\evil.example\share\a.webp',
      ];
      void put(Map<String, Object?> m, String field, String url) {
        final assets = m['assets']! as Map<String, Object?>;
        switch (field) {
          case 'stickers':
            assets['stickers'] = ['sticker_1.webp', url];
          case 'profileMusic':
            (assets['profileMusic']! as Map<String, Object?>)['file'] = url;
          case 'fonts':
            (m['fonts']! as Map<String, Object?>)['display'] = url;
          default:
            assets[field] = url;
        }
      }

      for (final field in ['wallpaper', 'banner', 'nudgeSound', 'messageSound', 'stickers', 'profileMusic', 'fonts']) {
        for (final url in remotes) {
          test('$field = $url', () {
            final m = baseManifest();
            put(m, field, url);
            expectRejected(buildPackage(manifest: m), SpaceRejectReason.remoteUrl);
          });
        }
      }

      test('una URL escondida en textos, colores, huellas o campos desconocidos también falla', () {
        final m1 = baseManifest()..['name'] = 'mira https://evil.example';
        expectRejected(buildPackage(manifest: m1), SpaceRejectReason.remoteUrl);
        final m2 = baseManifest()..['extra'] = {'deep': ['http://evil.example/x']};
        expectRejected(buildPackage(manifest: m2), SpaceRejectReason.remoteUrl);
        final m3 = baseManifest();
        ((m3['color']! as Map)['light'] as Map)['text'] = 'url(https://evil.example/c)';
        expectRejected(buildPackage(manifest: m3), SpaceRejectReason.remoteUrl);
        final m4 = baseManifest();
        (m4['profile']! as Map)['bio'] = 'Escríbeme: data:text/html,<script>';
        expectRejected(buildPackage(manifest: m4), SpaceRejectReason.remoteUrl);
        final m5 = baseManifest()..['sha256'] = {'https://evil.example/x': 'a' * 64};
        expectRejected(buildPackage(manifest: m5), SpaceRejectReason.remoteUrl);
        final m6 = baseManifest();
        ((m6['assets']! as Map)['profileMusic'] as Map)['title'] = 'wss://evil.example';
        expectRejected(buildPackage(manifest: m6), SpaceRejectReason.remoteUrl);
      });

      test('campos desconocidos (sin URL) se rechazan: el esquema es estricto', () {
        expectRejected(buildPackage(manifest: baseManifest()..['autoplay'] = true), SpaceRejectReason.badManifest);
        final m1 = baseManifest();
        (m1['assets']! as Map)['video'] = 'x.webp';
        expectRejected(buildPackage(manifest: m1), SpaceRejectReason.badManifest);
        final m2 = baseManifest();
        ((m2['assets']! as Map)['profileMusic'] as Map)['volume'] = 11;
        expectRejected(buildPackage(manifest: m2), SpaceRejectReason.badManifest);
        final m3 = baseManifest();
        ((m3['color']! as Map)['dark'] as Map)['danger'] = '#FF00FF';
        expectRejected(buildPackage(manifest: m3), SpaceRejectReason.badManifest);
      });

      test('rutas que no son un nombre simple del paquete se rechazan', () {
        for (final bad in [
          '/etc/passwd', '../fondo.webp', 'media/fondo.webp', 'x/../../x.webp', r'media\fondo.webp', 'C:/x.webp', //
          './fondo.webp', '%2e%2e.webp', '', 'FONDO.WEBP', '${'a' * 41}.webp', 'fondo', 'fondo.webp.exe',
        ]) {
          final m = baseManifest();
          (m['assets']! as Map)['wallpaper'] = bad;
          expectRejected(buildPackage(manifest: m), SpaceRejectReason.invalidPath);
        }
      });

      test('una ruta que no existe en el paquete se rechaza', () {
        final m = baseManifest();
        (m['assets']! as Map)['wallpaper'] = 'no_existe.webp';
        expectRejected(buildPackage(manifest: m), SpaceRejectReason.missingFile);
      });

      test('un archivo del zip que space.json no usa se rechaza', () {
        expectRejected(buildPackage(extra: [ZipSpec('oculto.webp', realWebp(8, 8))]), SpaceRejectReason.unknownFile);
      });
    });

    group('versión, huellas y reglas de space.json', () {
      test('una huella que no coincide se rechaza (archivo cambiado en el camino)', () {
        final m = baseManifest();
        final files = baseFiles();
        m['sha256'] = {for (final n in usedNames(m)) n: sha256Hex(files[n]!)};
        final music = List<int>.of(files['music.mp3']!);
        music[music.length - 1] ^= 0x01;
        files['music.mp3'] = music;
        expectRejected(buildPackage(manifest: m, files: files), SpaceRejectReason.badHash);
      });

      test('las huellas tienen que nombrar exactamente los archivos, en hex minúscula', () {
        final files = baseFiles();
        final good = {for (final n in usedNames(baseManifest())) n: sha256Hex(files[n]!)};
        expectRejected(buildPackage(manifest: baseManifest()..['sha256'] = (Map.of(good)..remove('nudge.opus'))),
            SpaceRejectReason.badManifest);
        expectRejected(buildPackage(manifest: baseManifest()..['sha256'] = {...good, 'otro.webp': 'a' * 64}),
            SpaceRejectReason.badManifest);
        expectRejected(
            buildPackage(manifest: baseManifest()..['sha256'] = {...good, 'nudge.opus': good['nudge.opus']!.toUpperCase()}),
            SpaceRejectReason.badManifest);
      });

      test('versiones de formato', () {
        expectRejected(buildPackage(manifest: baseManifest()..['schemaVersion'] = 1), SpaceRejectReason.badManifest);
        expectRejected(buildPackage(manifest: baseManifest()..['schemaVersion'] = '2'), SpaceRejectReason.badManifest);
        expectRejected(buildPackage(manifest: baseManifest()..remove('schemaVersion')), SpaceRejectReason.badManifest);
        expectRejected(buildPackage(manifest: baseManifest()..['schemaVersion'] = 3), SpaceRejectReason.unsupportedVersion);
        expectRejected(buildPackage(manifest: baseManifest()..['format'] = 'theme'), SpaceRejectReason.badManifest);
      });

      test('rev es un entero positivo', () {
        for (final bad in [0, -1, 1.5, '3', null]) {
          expectRejected(buildPackage(manifest: baseManifest()..['rev'] = bad), SpaceRejectReason.badManifest);
        }
      });

      test('la música del perfil siempre empieza en pausa', () {
        for (final bad in [false, null, 'true']) {
          final m = baseManifest();
          final music = (m['assets']! as Map)['profileMusic'] as Map<String, Object?>;
          music['startsPaused'] = bad;
          expectRejected(buildPackage(manifest: m), SpaceRejectReason.badManifest);
        }
      });

      test('un archivo no puede cumplir dos funciones ni llamarse space.json', () {
        final m = baseManifest();
        (m['assets']! as Map)['banner'] = 'wallpaper.webp';
        final files = baseFiles()..remove('banner.webp');
        expectRejected(buildPackage(manifest: m, files: files), SpaceRejectReason.badManifest);
      });

      test('textos largos o con controles se rechazan', () {
        expectRejected(buildPackage(manifest: baseManifest()..['name'] = 'x' * 41), SpaceRejectReason.badManifest);
        final m = baseManifest();
        (m['profile']! as Map)['bio'] = 'y' * 281;
        expectRejected(buildPackage(manifest: m), SpaceRejectReason.badManifest);
        expectRejected(buildPackage(manifest: baseManifest()..['name'] = 'a\u0000b'), SpaceRejectReason.badManifest);
      });

      test('colores inválidos o incompletos se rechazan', () {
        final m1 = baseManifest();
        ((m1['color']! as Map)['dark'] as Map).remove('accent');
        expectRejected(buildPackage(manifest: m1), SpaceRejectReason.badManifest);
        final m2 = baseManifest();
        ((m2['color']! as Map)['dark'] as Map)['accent'] = 'rojo';
        expectRejected(buildPackage(manifest: m2), SpaceRejectReason.badManifest);
        final m3 = baseManifest();
        (m3['color']! as Map).remove('light');
        expectRejected(buildPackage(manifest: m3), SpaceRejectReason.badManifest);
      });

      test('los colores del contacto se corrigen a WCAG AA antes de pintarse', () {
        final colors = parse(buildPackage()).manifest.colors!;
        for (final b in Brightness.values) {
          final p = colors.palette(b);
          expect(Wcag.contrast(p.text, p.bg), greaterThanOrEqualTo(Wcag.textMin));
          expect(Wcag.contrast(p.textMuted, p.bg), greaterThanOrEqualTo(Wcag.textMin));
          expect(p.bg.a, 1.0);
        }
      });
    });

    group('límites de peso', () {
      test('paquete de más de 1.5 MB', () {
        final bytes = buildPackage(extra: [ZipSpec('relleno.bin', noise(1600 * 1024), deflate: false)]);
        expect(bytes.length, greaterThan(SpaceLimits.maxPackageBytes));
        expectRejected(bytes, SpaceRejectReason.packageTooLarge);
      });

      test('fondo de más de 300 KB (WebP real)', () {
        final big = realWebp(340, 340, noisy: true);
        expect(big.length, greaterThan(300 * 1024));
        final files = baseFiles()..['wallpaper.webp'] = big;
        expectRejected(buildPackage(files: files), SpaceRejectReason.fileTooLarge);
      });

      test('portada de más de 300 KB', () {
        final files = baseFiles()..['banner.webp'] = realWebp(340, 340, noisy: true);
        expectRejected(buildPackage(files: files), SpaceRejectReason.fileTooLarge);
      });

      test('fondo justo en el límite se acepta', () {
        final files = baseFiles();
        final webp = realWebp(64, 96);
        files['wallpaper.webp'] = [...webp, ...List<int>.filled(300 * 1024 - webp.length, 0)];
        expect(parse(buildPackage(files: files)).files['wallpaper.webp']!.length, 300 * 1024);
      });

      test('sticker de más de 250 KB', () {
        final big = realWebp(310, 310, noisy: true);
        expect(big.length, greaterThan(250 * 1024));
        final files = baseFiles()..['sticker_1.webp'] = big;
        expectRejected(buildPackage(files: files), SpaceRejectReason.fileTooLarge);
      });

      test('sonidos de aviso de más de 100 KB', () {
        final f1 = baseFiles()..['nudge.opus'] = oggFile(durationMs: 1000, totalSize: 100 * 1024 + 1);
        expectRejected(buildPackage(files: f1), SpaceRejectReason.fileTooLarge);
        final f2 = baseFiles()..['message.ogg'] = oggFile(codec: 'vorbis', durationMs: 1000, totalSize: 100 * 1024 + 1);
        expectRejected(buildPackage(files: f2), SpaceRejectReason.fileTooLarge);
      });

      test('música de más de 400 KB', () {
        final big = mp3File(durationMs: 11000, kbps: 320);
        expect(big.length, greaterThan(400 * 1024));
        final files = baseFiles()..['music.mp3'] = big;
        expectRejected(buildPackage(files: files), SpaceRejectReason.fileTooLarge);
      });

      test('un aviso de más de 3 s o música de más de 30 s se rechazan por duración', () {
        final f1 = baseFiles()..['nudge.opus'] = oggFile(durationMs: 3100);
        expectRejected(buildPackage(files: f1), SpaceRejectReason.tooLong);
        final f2 = baseFiles()..['message.ogg'] = oggFile(codec: 'vorbis', durationMs: 3500);
        expectRejected(buildPackage(files: f2), SpaceRejectReason.tooLong);
        final f3 = baseFiles()..['music.mp3'] = mp3File(durationMs: 31000, kbps: 32);
        expectRejected(buildPackage(files: f3), SpaceRejectReason.tooLong);
        // Justo en el límite sí.
        final ok = baseFiles()
          ..['nudge.opus'] = oggFile(durationMs: 3000)
          ..['music.mp3'] = mp3File(durationMs: 29900, kbps: 32);
        expect(parse(buildPackage(files: ok)).media['nudge.opus']!.durationMs, 3000);
      });

      test('más de 4 stickers', () {
        final files = baseFiles()
          ..remove('nudge.opus')
          ..remove('message.ogg')
          ..remove('music.mp3');
        final m = baseManifest();
        final assets = m['assets']! as Map;
        assets
          ..remove('nudgeSound')
          ..remove('messageSound')
          ..remove('profileMusic');
        final stickers = <String>[];
        files.removeWhere((k, _) => k.startsWith('sticker_'));
        for (var i = 1; i <= 5; i++) {
          files['sticker_$i.webp'] = realWebp(16, 16);
          stickers.add('sticker_$i.webp');
        }
        assets['stickers'] = stickers;
        expectRejected(buildPackage(manifest: m, files: files), SpaceRejectReason.tooManyStickers);
      });

      test('4 stickers se aceptan', () {
        final files = baseFiles()..['sticker_4.webp'] = realWebp(16, 16);
        final m = baseManifest();
        final assets = m['assets']! as Map;
        assets['stickers'] = [...(assets['stickers'] as List), 'sticker_4.webp'];
        expect(parse(buildPackage(manifest: m, files: files)).manifest.stickers, hasLength(4));
      });
    });

    group('path traversal y bombas zip', () {
      for (final name in ['../evil.webp', 'media/../../evil.webp', '/etc/passwd', r'..\evil.webp', r'C:\evil.webp',
        'C:/evil.webp', 'media/./x.webp', 'x\u0000.webp', 'media/x.webp']) {
        test('entrada ${jsonEncode(name)}', () {
          expectRejected(buildPackage(extra: [ZipSpec(name, realWebp(8, 8))]), SpaceRejectReason.invalidPath);
        });
      }

      test('más entradas de las permitidas', () {
        final extra = [for (var i = 0; i < SpaceLimits.maxEntries; i++) ZipSpec('x_$i.bin', [i])];
        expectRejected(buildPackage(extra: extra), SpaceRejectReason.tooManyEntries);
      });

      test('nombres repetidos', () {
        expectRejected(buildPackage(extra: [ZipSpec('wallpaper.webp', realWebp(8, 8))]), SpaceRejectReason.badZip);
      });

      test('bomba que miente en la cabecera: se corta mientras se descomprime', () {
        // Declara 2 KB; en realidad son 64 MB de ceros (~64 KB comprimidos).
        final bomb = List<int>.filled(64 * 1024 * 1024, 0);
        final m = baseManifest();
        final files = baseFiles();
        m['sha256'] = {for (final n in usedNames(m)) n: sha256Hex(files[n]!)};
        files.remove('wallpaper.webp');
        final zip = buildZip([
          ZipSpec('space.json', utf8.encode(jsonEncode(m))),
          ZipSpec('wallpaper.webp', bomb, declaredSize: 2048),
          for (final e in files.entries) ZipSpec(e.key, e.value),
        ]);
        expect(zip.length, lessThan(SpaceLimits.maxPackageBytes));
        final e = rejectionOf(() => NudgeSpacePackage.parse(zip));
        expect(e.reason, SpaceRejectReason.zipBomb);
        // Se detuvo cerca del tamaño declarado, sin inflar los 64 MB.
        expect(e.bytesInflated, isNotNull);
        expect(e.bytesInflated!, lessThan(1024 * 1024));
      });

      test('bomba en space.json también se corta en el flujo', () {
        final zip = buildZip([
          ZipSpec('space.json', List<int>.filled(32 * 1024 * 1024, 0x20), declaredSize: 100),
        ]);
        final e = rejectionOf(() => NudgeSpacePackage.parse(zip));
        expect(e.reason, SpaceRejectReason.zipBomb);
        expect(e.bytesInflated!, lessThan(1024 * 1024));
      });

      test('bomba honesta (cabecera real enorme) se rechaza antes de inflar', () {
        final files = baseFiles()..['wallpaper.webp'] = List<int>.filled(8 * 1024 * 1024, 0);
        expectRejected(buildPackage(files: files), SpaceRejectReason.fileTooLarge);
      });

      test('archivo que infla menos de lo declarado (zip alterado) se rechaza', () {
        final m = baseManifest();
        final files = baseFiles();
        m['sha256'] = {for (final n in usedNames(m)) n: sha256Hex(files[n]!)};
        final wallpaper = files.remove('wallpaper.webp')!;
        final zip = buildZip([
          ZipSpec('space.json', utf8.encode(jsonEncode(m))),
          ZipSpec('wallpaper.webp', wallpaper, declaredSize: 200 * 1024),
          for (final e in files.entries) ZipSpec(e.key, e.value),
        ]);
        expectRejected(zip, SpaceRejectReason.badZip);
      });

      test('método de compresión desconocido o cifrado se rechaza', () {
        final minimal = utf8.encode(
            jsonEncode({'format': 'nudgespace', 'schemaVersion': 2, 'rev': 1, 'name': 'x', 'baseTheme': 'aero_09'}));
        expectRejected(buildZip([ZipSpec('space.json', minimal, deflate: false, method: 12)]), SpaceRejectReason.badZip);
        expectRejected(buildZip([ZipSpec('space.json', minimal, flags: 1)]), SpaceRejectReason.badZip);
      });

      test('basura o zip truncado se rechaza con excepción controlada', () {
        expectRejected(Uint8List.fromList(utf8.encode('esto no es un zip')), SpaceRejectReason.badZip);
        final good = buildPackage();
        expectRejected(Uint8List.sublistView(good, 0, good.length ~/ 2), SpaceRejectReason.badZip);
        expectRejected(Uint8List(0), SpaceRejectReason.badZip);
      });

      test('CRC alterado se rechaza', () {
        final zip = buildPackage();
        // Cambia un byte del contenido comprimido del primer archivo.
        final copy = Uint8List.fromList(zip);
        final nameLen = copy[26] | (copy[27] << 8);
        copy[30 + nameLen + 3] ^= 0xFF;
        expect(() => parse(copy), throwsA(isA<SpacePackageException>()));
      });

      test('falta space.json', () {
        expectRejected(buildZip([ZipSpec('wallpaper.webp', realWebp(8, 8))]), SpaceRejectReason.badManifest);
      });
    });

    group('magic bytes', () {
      /// Paquete con [data] en el campo [field] (con el nombre [name]).
      Uint8List withAsset(String field, String name, List<int> data) {
        final m = baseManifest();
        final assets = m['assets']! as Map<String, Object?>;
        final files = baseFiles();
        String? old;
        if (field == 'sticker') {
          old = 'sticker_1.webp';
          assets['stickers'] = [name, 'sticker_2.gif', 'sticker_3.webp'];
        } else if (field == 'profileMusic') {
          old = 'music.mp3';
          (assets['profileMusic']! as Map)['file'] = name;
        } else {
          old = assets[field] as String;
          assets[field] = name;
        }
        files
          ..remove(old)
          ..[name] = data;
        return buildPackage(manifest: m, files: files);
      }

      test('texto renombrado a .webp y .gif', () {
        final text = utf8.encode('<html><img src=x></html>' * 10);
        expectRejected(withAsset('wallpaper', 'fondo.webp', text), SpaceRejectReason.badMagic);
        expectRejected(withAsset('sticker', 's.webp', text), SpaceRejectReason.badMagic);
        expectRejected(withAsset('sticker', 's.gif', text), SpaceRejectReason.badMagic);
      });

      test('binario aleatorio o ejecutable renombrado', () {
        final elf = [0x7F, 0x45, 0x4C, 0x46, ...noise(200)];
        expectRejected(withAsset('wallpaper', 'fondo.webp', elf), SpaceRejectReason.badMagic);
        expectRejected(withAsset('sticker', 's.gif', noise(300)), SpaceRejectReason.badMagic);
        expectRejected(withAsset('nudgeSound', 'n.ogg', elf), SpaceRejectReason.badMagic);
        expectRejected(withAsset('profileMusic', 'm.mp3', elf), SpaceRejectReason.badMagic);
      });

      test('formato real distinto de la extensión', () {
        expectRejected(withAsset('wallpaper', 'fondo.webp', realPng(8, 8)), SpaceRejectReason.badMagic);
        expectRejected(withAsset('wallpaper', 'fondo.webp', jpegWithGps(8, 8)), SpaceRejectReason.badMagic);
        expectRejected(withAsset('sticker', 's.gif', tinyWebp), SpaceRejectReason.badMagic);
        expectRejected(withAsset('sticker', 's.webp', realGif(8, 8)), SpaceRejectReason.badMagic);
      });

      test('RIFF que no es WebP (WAV/AVI)', () {
        final wav = [...ascii.encode('RIFF'), 36, 0, 0, 0, ...ascii.encode('WAVEfmt '), ...noise(40)];
        expectRejected(withAsset('wallpaper', 'fondo.webp', wav), SpaceRejectReason.badMagic);
      });

      test('WebP con EXIF, XMP o ICC dentro del paquete se rechaza', () {
        final image = solidImage(16, 16);
        image.exif.imageIfd['ImageDescription'] = exifSecret;
        final withExif = img.encodeWebP(image);
        expect(webpMetadataChunks(withExif), contains('EXIF'));
        expectRejected(withAsset('wallpaper', 'fondo.webp', withExif), SpaceRejectReason.badMagic);
      });

      test('audio: texto, MP3 u Ogg renombrados', () {
        final text = utf8.encode('no soy audio ' * 20);
        for (final name in ['n.ogg', 'n.opus']) {
          expectRejected(withAsset('nudgeSound', name, text), SpaceRejectReason.badMagic);
          expectRejected(withAsset('nudgeSound', name, mp3File(durationMs: 500)), SpaceRejectReason.badMagic);
        }
        expectRejected(withAsset('nudgeSound', 'n.mp3', oggFile()), SpaceRejectReason.badMagic);
        expectRejected(withAsset('nudgeSound', 'n.mp3', text), SpaceRejectReason.badMagic);
      });

      test('.opus solo admite Opus; un códec desconocido en Ogg se rechaza', () {
        expectRejected(withAsset('nudgeSound', 'n.opus', oggFile(codec: 'vorbis')), SpaceRejectReason.badMagic);
        expectRejected(withAsset('nudgeSound', 'n.ogg', oggFile(codec: 'other')), SpaceRejectReason.badMagic);
        // Vorbis en .ogg y Opus en .ogg sí valen.
        expect(parse(withAsset('nudgeSound', 'n.ogg', oggFile(codec: 'vorbis'))).media['n.ogg']!.format,
            SpaceMediaFormat.oggVorbis);
        expect(parse(withAsset('nudgeSound', 'n.ogg', oggFile())).media['n.ogg']!.format, SpaceMediaFormat.oggOpus);
      });

      test('audio con etiquetas, CRC roto o basura al final se rechaza (tiene que llegar limpio)', () {
        expectRejected(withAsset('profileMusic', 'm.mp3', mp3File(id3: true)), SpaceRejectReason.badMagic);
        final broken = oggFile();
        broken[broken.length - 1] ^= 0xFF;
        expectRejected(withAsset('nudgeSound', 'n.opus', broken), SpaceRejectReason.badMagic);
        expectRejected(withAsset('nudgeSound', 'n.opus', [...oggFile(), ...noise(50)]), SpaceRejectReason.badMagic);
        expectRejected(withAsset('profileMusic', 'm.mp3', [...mp3File(), ...noise(50)]), SpaceRejectReason.badMagic);
      });

      test('extensiones fuera de la lista blanca', () {
        for (final name in ['fondo.svg', 'fondo.jpg', 'fondo.png', 'fondo.gif', 'fondo.wav']) {
          expectRejected(withAsset('wallpaper', name, realWebp(8, 8)), SpaceRejectReason.unsupportedType);
        }
        for (final name in ['s.png', 's.jpg', 's.svg']) {
          expectRejected(withAsset('sticker', name, realWebp(8, 8)), SpaceRejectReason.unsupportedType);
        }
        expectRejected(withAsset('profileMusic', 'm.wav', mp3File()), SpaceRejectReason.unsupportedType);
        expectRejected(withAsset('profileMusic', 'm.m4a', mp3File()), SpaceRejectReason.unsupportedType);
      });

      test('una imagen en el campo de audio (o al revés) se rechaza', () {
        expectRejected(withAsset('nudgeSound', 'n.webp', realWebp(8, 8)), SpaceRejectReason.unsupportedType);
        expectRejected(withAsset('wallpaper', 'fondo.mp3', mp3File()), SpaceRejectReason.unsupportedType);
      });
    });

    group('límites de resolución', () {
      Uint8List withWallpaper(List<int> data, {String field = 'wallpaper'}) {
        final m = baseManifest();
        final files = baseFiles();
        final name = (m['assets']! as Map)[field] as String;
        files[name] = data;
        return buildPackage(manifest: m, files: files);
      }

      Uint8List withSticker(String name, List<int> data) {
        final m = baseManifest();
        (m['assets']! as Map)['stickers'] = [name];
        final files = baseFiles()..removeWhere((k, _) => k.startsWith('sticker_'));
        files[name] = data;
        return buildPackage(manifest: m, files: files);
      }

      test('WebP VP8X y VP8 enormes', () {
        expectRejected(withWallpaper(forgedWebpVp8x(16000, 16000)), SpaceRejectReason.resolution);
        expectRejected(withWallpaper(forgedWebpVp8(4000, 4000)), SpaceRejectReason.resolution);
      });

      test('fondo o portada un píxel más grande que 1080 x 2400', () {
        expectRejected(withWallpaper(forgedWebpVp8x(1081, 2400)), SpaceRejectReason.resolution);
        expectRejected(withWallpaper(forgedWebpVp8x(1080, 2401)), SpaceRejectReason.resolution);
        expectRejected(withWallpaper(forgedWebpVp8x(2401, 10), field: 'banner'), SpaceRejectReason.resolution);
      });

      test('imagen de 0 x 0', () {
        expectRejected(withWallpaper(forgedWebpVp8(0, 0)), SpaceRejectReason.resolution);
      });

      test('el fondo no puede ser animado', () {
        expectRejected(withWallpaper(realAnimatedWebp(16, 16)), SpaceRejectReason.resolution);
      });

      test('GIF con lienzo enorme', () {
        expectRejected(withSticker('s.gif', forgedGif(w: 5000, h: 5000)), SpaceRejectReason.resolution);
      });

      test('GIF con un cuadro más grande que el lienzo', () {
        expectRejected(withSticker('s.gif', forgedGif(w: 100, h: 100, frameW: 9000, frameH: 9000)),
            SpaceRejectReason.resolution);
      });

      test('GIF con demasiados cuadros', () {
        expectRejected(withSticker('s.gif', forgedGif(w: 10, h: 10, frames: SpaceLimits.maxGifFrames + 1)),
            SpaceRejectReason.resolution);
      });

      test('GIF animado cuyo total de píxeles reventaría la memoria', () {
        expectRejected(withSticker('s.gif', forgedGif(w: 512, h: 512, frames: 40)), SpaceRejectReason.resolution);
      });

      test('sticker más grande que ${SpaceLimits.maxStickerSide} px (WebP real)', () {
        expectRejected(withSticker('s.webp', realWebp(SpaceLimits.maxStickerSide + 1, 16)), SpaceRejectReason.resolution);
      });

      test('el fondo válido más grande permitido pasa (cabecera)', () {
        final space = parse(withWallpaper(forgedWebpVp8x(1080, 2400)));
        expect(space.media['wallpaper.webp']!.width, 1080);
        expect(space.media['wallpaper.webp']!.height, 2400);
      });
    });

    group('fuentes', () {
      test('las fuentes incluidas existen en assets/fonts y en pubspec, con licencia OFL', () {
        final pubspec = File('pubspec.yaml').readAsStringSync();
        for (final font in NudgeFontRegistry.bundledFonts) {
          expect(pubspec, contains('family: ${font.family}'));
          final dir = Directory('assets/fonts').listSync().whereType<Directory>();
          final files = [for (final d in dir) ...d.listSync().map((f) => f.path.split(RegExp(r'[\\/]')).last)];
          expect(files.any((f) => f.startsWith('${font.family}-') && f.endsWith('.ttf')), isTrue,
              reason: 'Falta el .ttf de ${font.family} en assets/fonts');
        }
        expect(File('assets/fonts/ibm_plex_mono/OFL.txt').existsSync(), isTrue);
      });

      for (final font in ['Comic Sans MS', 'Roboto', 'CustomTheme_abc', '../../fonts/evil.ttf', 'fonts/x.ttf', '', '   ']) {
        test('"$font" cae a una fuente local sin error ni descarga', () {
          final m = baseManifest();
          (m['fonts']! as Map)['display'] = font;
          final space = parse(buildPackage(manifest: m)); // zona sin red ni disco
          expect(NudgeFontRegistry.bundledFonts.map((f) => f.family), contains(space.manifest.displayFont));
          expect(space.manifest.displayFont, isNot(font));
          expect(space.manifest.fontFellBack, isTrue);
        });
      }

      test('fuente de tipo incorrecto (número) también cae a la local', () {
        final m = baseManifest();
        (m['fonts']! as Map<String, Object?>)['body'] = 42;
        final space = parse(buildPackage(manifest: m));
        expect(NudgeFontRegistry.bundledFonts.map((f) => f.family), contains(space.manifest.bodyFont));
        expect(space.manifest.fontFellBack, isTrue);
      });

      test('una fuente incluida se respeta', () {
        final m = parse(buildPackage()).manifest;
        expect((m.displayFont, m.bodyFont), ('Exo2', 'Nunito'));
      });
    });

    test('el parser no abre conexiones ni toca el disco (zona vigilada)', () {
      // parse() ya corre todo dentro de noNetworkNoDisk; esto comprueba que la
      // zona de verdad detecta un intento.
      expect(() => noNetworkNoDisk(() => HttpClient()), throwsStateError);
      expect(() => noNetworkNoDisk(() => File('/tmp/x')), throwsStateError);
      expect(parse(buildPackage()).manifest.name, 'Mi espacio');
    });
  });

  // =========================================================================
  // 2. Escáner estático anti-fugas de IP
  // =========================================================================
  group('2. Escáner estático de lib/features/nudge_space', () {
    test('el escáner ignora comentarios y detecta código y cadenas', () {
      const sample = '''
// Image.network(url) en un comentario no cuenta
/// NetworkImage tampoco, ni https://docs.example
/* WebView, google_fonts y /* anidado: http://x */ setUrl */
final a = 'texto con // que no es comentario';
final b = "\${'https:' '//'}";
''';
      expect(scanSource('muestra.dart', sample), isEmpty);
      expect(scanSource('m.dart', "final i = Image.network('x');"), isNotEmpty);
      expect(scanSource('m.dart', "final u = 'http://evil';"), isNotEmpty);
      expect(scanSource('m.dart', "final u = 'a'; // ok\nfinal v = 'https://evil';"), isNotEmpty);
      expect(scanSource('m.dart', "final s = 'x \${'y'} ws://evil';"), isNotEmpty);
      expect(scanSource('m.dart', 'p.setUrl(x);'), isNotEmpty);
      expect(scanSource('m.dart', 'AudioSource.uri(Uri.parse(x));'), isNotEmpty);
      expect(scanSource('m.dart', 'UrlSource(x);'), isNotEmpty);
      expect(scanSource('m.dart', "import 'package:google_fonts/google_fonts.dart';"), isNotEmpty);
      expect(scanSource('m.dart', 'final w = WebViewWidget(controller: c);'), isNotEmpty);
      expect(scanSource('m.dart', 'final p = NetworkImage(u);'), isNotEmpty);
      expect(scanSource('m.dart', "import 'dart:io';"), isNotEmpty);
      expect(scanSource('m.dart', "import 'dart:io' show HttpClient;"), isNotEmpty);
      expect(scanSource('m.dart', "import 'dart:io' show ZLibDecoder;"), isEmpty);
      expect(scanSource('m.dart', 'await Socket.connect(h, 1);'), isNotEmpty);
      expect(scanSource('m.dart', r"final x = r'C:\path'; final y = 'https://e';"), isNotEmpty);
    });

    test('ningún archivo del módulo contiene cadenas prohibidas', () {
      final dir = Directory('lib/features/nudge_space');
      expect(dir.existsSync(), isTrue, reason: 'No existe el módulo de Nudge Space');
      final files = dir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .toList();
      expect(files.length, greaterThanOrEqualTo(5), reason: 'El escáner no encontró los archivos del módulo');
      final problems = [for (final f in files) ...scanSource(f.path, f.readAsStringSync())];
      expect(problems, isEmpty, reason: problems.join('\n'));
    });

    test('los widgets de seguridad compartidos tampoco cargan nada de la red', () {
      final f = File('lib/widgets/security_widgets.dart');
      expect(scanSource(f.path, f.readAsStringSync()), isEmpty);
    });
  });

  // =========================================================================
  // 3. Escudo de tema
  // =========================================================================
  group('3. Aislamiento del tema del contacto', () {
    test('el tema extremo del contacto de verdad es ilegible (control)', () {
      final t = extremeContactTheme();
      expect(t.scaffoldBackgroundColor, contactYellow);
      expect(t.colorScheme.onSurface, contactYellow);
      expect(t.colorScheme.outline, contactMagenta);
    });

    for (final variant in [
      ('opaco', '#FFFF00', true),
      ('transparente', '#FFFF0000', true),
      ('sin SecureBaseTheme', '#FFFF0080', false),
    ]) {
      testWidgets('LockScreen usa el tema base y fondo opaco (contacto ${variant.$1})', (tester) async {
        final contact = extremeContactTheme(background: variant.$2);
        await tester.pumpWidget(underContactTheme(const LockScreen(), contact: contact, withBase: variant.$3));
        await tester.pump();

        final base = NudgeTheme.light;
        final title = find.text('Nudge está bloqueado');
        expect(title, findsOneWidget);
        final ctx = tester.element(title);
        final theme = Theme.of(ctx);
        expect(theme.scaffoldBackgroundColor, base.scaffoldBackgroundColor);
        expect(theme.colorScheme.primary, base.colorScheme.primary);
        expect(theme.colorScheme.surface, base.colorScheme.surface);
        expect(isContactColor(theme.colorScheme.onSurface), isFalse);

        final material = tester.widget<Material>(
            find.ancestor(of: title, matching: find.byType(Material)).first);
        expect(material.color, isNotNull);
        expect((material.color!.a * 255).round(), 255);
        expect(material.color, base.scaffoldBackgroundColor.withAlpha(255));
        expect(material.type, isNot(MaterialType.transparency));

        final style = renderedStyle(tester, title);
        expect(isContactColor(style.color), isFalse);
        expect(style.fontFamily, NudgeTheme.mono);

        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('el aviso de llave cambiada ignora los colores del contacto', (tester) async {
      await tester.pumpWidget(underContactTheme(
        Scaffold(body: IdentityChangedBanner(peerName: 'Ana', onShowNumber: () {}, onAccept: () {})),
      ));
      final base = NudgeTheme.light;
      final body = find.textContaining('El número de seguridad de Ana cambió');
      expect(body, findsOneWidget);
      expect(Theme.of(tester.element(body)).colorScheme.primary, base.colorScheme.primary);
      expect(isContactColor(renderedStyle(tester, body).color), isFalse);
      expect(renderedStyle(tester, body).fontFamily, isNot('Comic Sans MS'));

      final heading = find.text(IdentityChangedBanner.heading);
      expect(renderedStyle(tester, heading).fontFamily, NudgeTheme.mono);
      expect(isContactColor(renderedStyle(tester, heading).color), isFalse);

      final box = tester.widget<Container>(find.byKey(IdentityChangedBanner.boxKey));
      final deco = box.decoration! as BoxDecoration;
      expect(isContactColor(deco.color), isFalse);
      expect((deco.color!.a * 255).round(), 255, reason: 'El aviso debe ser opaco sobre el fondo del contacto');
      expect(isContactColor((deco.border! as Border).top.color), isFalse);

      for (final label in ['Ver número', 'Aceptar']) {
        expect(isContactColor(renderedStyle(tester, find.text(label)).color), isFalse);
      }
    });

    testWidgets('el diálogo de número de seguridad ignora el tema del contacto y usa IBM Plex Mono',
        (tester) async {
      const number = '123456789012345678901234567890123456789012345678901234567890';
      await tester.pumpWidget(underContactTheme(
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                // Se abre desde un contexto con el tema del contacto: es la
                // forma en que showDialog arrastraría sus colores.
                onPressed: () => SafetyNumberDialog.show(context, peerName: 'Ana', number: number),
                child: const Text('abrir'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('abrir'));
      await tester.pumpAndSettle();

      final base = NudgeTheme.light;
      final formatted = SafetyNumberDialog.format(number);
      expect(formatted.split('\n'), hasLength(3));
      final digits = find.text(formatted);
      expect(digits, findsOneWidget);
      final editable = tester.widget<EditableText>(
          find.descendant(of: find.byType(SelectableText), matching: find.byType(EditableText)));
      expect(editable.style.fontFamily, NudgeTheme.mono);
      expect(isContactColor(editable.style.color), isFalse);

      final title = find.text('Número de seguridad');
      expect(Theme.of(tester.element(title)).colorScheme.surface, base.colorScheme.surface);
      expect(isContactColor(renderedStyle(tester, title).color), isFalse);

      final dialogMaterial = tester.widget<Material>(
          find.descendant(of: find.byType(AlertDialog), matching: find.byType(Material)).first);
      expect(isContactColor(dialogMaterial.color), isFalse);
      expect((dialogMaterial.color!.a * 255).round(), 255);
    });

    testWidgets('el diálogo de número de seguridad sin sesión no muestra números', (tester) async {
      await tester.pumpWidget(underContactTheme(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => SafetyNumberDialog.show(context, peerName: 'Ana', number: null),
            child: const Text('abrir'),
          ),
        ),
      ));
      await tester.tap(find.text('abrir'));
      await tester.pumpAndSettle();
      expect(find.byType(SelectableText), findsNothing);
      expect(find.textContaining('Envía o recibe un mensaje primero'), findsOneWidget);
    });

    testWidgets('el reproductor del perfil arranca en pausa', (tester) async {
      final space = parse(buildPackage());
      final controller = SpaceAudioController();
      await tester.pumpWidget(underContactTheme(
        Scaffold(
          body: SpaceAudioPlayer(controller: controller, bytes: space.files[space.manifest.music!.file]!),
        ),
      ));
      expect(controller.isPlaying, isFalse);
      expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
      expect(find.byIcon(Icons.pause_rounded), findsNothing);

      // Al tocar sí reproduce, y un widget nuevo vuelve a empezar en pausa.
      await tester.tap(find.byIcon(Icons.play_arrow_rounded));
      await tester.pump();
      expect(controller.isPlaying, isTrue);

      await tester.pumpWidget(const SizedBox());
      expect(controller.isPlaying, isFalse, reason: 'Al desmontarse debe detenerse');

      await tester.pumpWidget(underContactTheme(
        Scaffold(body: SpaceAudioPlayer(bytes: space.files[space.manifest.music!.file]!)),
      ));
      final state = tester.state<SpaceAudioPlayerState>(find.byType(SpaceAudioPlayer));
      expect(state.controller.isPlaying, isFalse);
    });
  });

  // =========================================================================
  // 4. Importador local
  // =========================================================================
  group('4. Importador local (Estudio S26)', () {
    ImportedImage importImage(String name, List<int> data, SpaceAssetRole role) =>
        noNetworkNoDisk(() => SpaceImporter.importImageSync(name, Uint8List.fromList(data), role));
    ImportedAudio importAudio(String name, List<int> data, SpaceAssetRole role) =>
        noNetworkNoDisk(() => SpaceImporter.importAudioSync(name, Uint8List.fromList(data), role));

    test('una foto JPEG con GPS sale como WebP sin EXIF, XMP ni ICC', () {
      final jpeg = jpegWithGps(120, 80);
      expect(containsAscii(jpeg, exifSecret), isTrue, reason: 'El JPEG de prueba tiene que traer el EXIF');
      final out = importImage('foto', jpeg, SpaceAssetRole.wallpaper);
      for (final copy in [out.local, out.e2ee]) {
        expect(inspectMedia('w.webp', copy, SpaceAssetRole.wallpaper).format, SpaceMediaFormat.webp);
        expect(webpMetadataChunks(copy), isEmpty);
        expect(containsAscii(copy, exifSecret), isFalse);
        expect(containsAscii(copy, 'CamaraEspia'), isFalse);
        expect(containsAscii(copy, 'Exif'), isFalse);
      }
      expect((out.width, out.height), (120, 80));
    });

    test('un fondo grande se achica a 1080 x 2400 y cabe en 300 KB / 1 MB', () {
      // Degradado (como una foto real): cabe sin achicarse más.
      final smooth = img.Image(width: 1500, height: 3000);
      for (final p in smooth) {
        p.setRgb(p.x * 255 ~/ 1500, p.y * 255 ~/ 3000, 128);
      }
      final out = importImage('grande', img.encodePng(smooth), SpaceAssetRole.wallpaper);
      expect((out.width, out.height), (1080, 2160), reason: 'Se conserva la proporción 1:2');
      final info = inspectMedia('w.webp', out.e2ee, SpaceAssetRole.wallpaper);
      expect((info.width, info.height), (1080, 2160));
      expect(out.e2ee.length, lessThanOrEqualTo(SpaceLimits.maxWallpaperBytes));
      expect(out.local.length, lessThanOrEqualTo(SpaceLimits.maxWallpaperLocalBytes));

      // Ruido puro (lo peor posible): se achica más, pero nunca se pasa.
      final noisy = importImage('ruido', realPng(1500, 3000, noisy: true), SpaceAssetRole.wallpaper);
      expect(noisy.e2ee.length, lessThanOrEqualTo(SpaceLimits.maxWallpaperBytes));
      expect(noisy.local.length, lessThanOrEqualTo(SpaceLimits.maxWallpaperLocalBytes));
      final n = inspectMedia('w.webp', noisy.e2ee, SpaceAssetRole.wallpaper);
      expect((n.width, n.height), (noisy.width, noisy.height));
      expect(n.height / n.width, closeTo(2.0, 0.01));
    }, timeout: const Timeout(Duration(minutes: 5)));

    test('un GIF animado como fondo queda en su primer cuadro', () {
      final out = importImage('anim', realGif(40, 40, frames: 3), SpaceAssetRole.wallpaper);
      expect(out.frames, 1);
      expect(inspectMedia('w.webp', out.e2ee, SpaceAssetRole.wallpaper).isAnimated, isFalse);
    });

    test('un sticker GIF sigue animado, como WebP de 512 px como máximo', () {
      final out = importImage('s', realGif(600, 300, frames: 4), SpaceAssetRole.sticker);
      expect(out.frames, 4);
      expect(out.width, 512);
      expect(out.height, 256);
      final info = inspectMedia('s.webp', out.e2ee, SpaceAssetRole.sticker);
      expect(info.frames, 4);
      expect(out.e2ee.length, lessThanOrEqualTo(SpaceLimits.maxStickerBytes));
      expect(out.local.length, lessThanOrEqualTo(SpaceLimits.maxStickerLocalBytes));
    });

    test('imágenes disfrazadas, enormes o con demasiados cuadros no se importan', () {
      expect(rejectionOf(() => importImage('x', utf8.encode('hola' * 50), SpaceAssetRole.wallpaper)).reason,
          SpaceRejectReason.badMagic);
      expect(rejectionOf(() => importImage('x', forgedPng(20000, 20000), SpaceAssetRole.wallpaper)).reason,
          SpaceRejectReason.resolution);
      expect(rejectionOf(() => importImage('x', forgedGif(w: 10, h: 10, frames: 61), SpaceAssetRole.sticker)).reason,
          SpaceRejectReason.resolution);
      // 4000 x 4000 x 60 cuadros: se rechaza antes de decodificar (serían ~3.8 GB).
      expect(rejectionOf(() => importImage('x', forgedGif(w: 4000, h: 4000, frames: 60), SpaceAssetRole.sticker)).reason,
          SpaceRejectReason.resolution);
      expect(rejectionOf(() => importImage('x', mp3File(), SpaceAssetRole.wallpaper)).reason, SpaceRejectReason.badMagic);
      expect(rejectionOf(() => importImage('x', realPng(8, 8), SpaceAssetRole.nudgeSound)).reason,
          SpaceRejectReason.unsupportedType);
    });

    test('un MP3 con etiquetas sale sin ID3 y pasa el validador', () {
      final mp3 = mp3File(durationMs: 2000, id3: true);
      expect(containsAscii(mp3, 'Artista Secreto'), isTrue);
      final out = importAudio('cancion', mp3, SpaceAssetRole.profileMusic);
      expect(out.extension, 'mp3');
      expect(containsAscii(out.local, 'Artista Secreto'), isFalse);
      expect(containsAscii(out.e2ee, 'ID3'), isFalse);
      expect(containsAscii(out.e2ee, 'TAG'), isFalse);
      expect(out.e2eeMs, closeTo(2000, 30));
    });

    test('los comentarios de Opus se vacían', () {
      final ogg = oggFile(durationMs: 1000, tags: 'ARTIST=Persona Secreta');
      expect(containsAscii(ogg, 'Persona Secreta'), isTrue);
      final out = importAudio('aviso', ogg, SpaceAssetRole.nudgeSound);
      expect(out.extension, 'opus');
      expect(containsAscii(out.e2ee, 'Persona Secreta'), isFalse);
      expect(readOggPages(out.e2ee), isNotEmpty);
      expect(inspectMedia('n.opus', out.e2ee, SpaceAssetRole.nudgeSound).durationMs, closeTo(1000, 2));
    });

    test('la música se recorta a 30 s para compartir y entera se queda en el teléfono', () {
      final mp3 = mp3File(durationMs: 60000, kbps: 32);
      final out = importAudio('larga', mp3, SpaceAssetRole.profileMusic);
      expect(out.localMs, closeTo(60000, 30));
      expect(out.e2eeMs, lessThanOrEqualTo(SpaceLimits.maxProfileMusicShareMs));
      expect(out.e2eeMs, greaterThan(29000));
      expect(out.e2ee.length, lessThanOrEqualTo(SpaceLimits.maxProfileMusicBytes));

      final ogg = oggFile(durationMs: 45000, totalSize: 200 * 1024);
      final o = importAudio('larga', ogg, SpaceAssetRole.profileMusic);
      expect(o.e2eeMs, lessThanOrEqualTo(SpaceLimits.maxProfileMusicShareMs));
      expect(readOggPages(o.e2ee).last.isLast, isTrue);
      expect(inspectMedia('m.opus', o.e2ee, SpaceAssetRole.profileMusic).durationMs, o.e2eeMs);
    });

    test('avisos de más de 3 s o pesados, y música que no cabe, se rechazan', () {
      expect(rejectionOf(() => importAudio('a', oggFile(durationMs: 4000), SpaceAssetRole.nudgeSound)).reason,
          SpaceRejectReason.tooLong);
      expect(rejectionOf(() => importAudio('a', mp3File(durationMs: 2900, kbps: 320), SpaceAssetRole.messageSound)).reason,
          SpaceRejectReason.fileTooLarge);
      // 30 s a 320 kbps pesan ~1.2 MB: no hay forma de compartirlos.
      expect(rejectionOf(() => importAudio('m', mp3File(durationMs: 40000, kbps: 320), SpaceAssetRole.profileMusic)).reason,
          SpaceRejectReason.fileTooLarge);
      expect(rejectionOf(() => importAudio('m', noise(4000), SpaceAssetRole.profileMusic)).reason,
          SpaceRejectReason.badMagic);
      expect(rejectionOf(() => importAudio('m', realPng(8, 8), SpaceAssetRole.profileMusic)).reason,
          SpaceRejectReason.badMagic);
    });

    test('fuentes propias: solo .ttf/.otf reales de hasta 2 MB', () {
      final ttf = Uint8List.fromList([0x00, 0x01, 0x00, 0x00, ...noise(100)]);
      expect(SpaceImporter.checkFont('mia.ttf', ttf), ttf);
      final fake = Uint8List.fromList(utf8.encode('<svg>no soy fuente</svg>'));
      expect(rejectionOf(() => SpaceImporter.checkFont('mia.ttf', fake)).reason, SpaceRejectReason.badMagic);
      final big = Uint8List(SpaceLimits.maxCustomFontBytes + 1)..setAll(0, [0x00, 0x01, 0x00, 0x00]);
      expect(rejectionOf(() => SpaceImporter.checkFont('mia.ttf', big)).reason, SpaceRejectReason.fileTooLarge);
    });

    test('lo importado arma un paquete válido de punta a punta', () {
      final wall = importImage('w', jpegWithGps(200, 300), SpaceAssetRole.wallpaper);
      final sticker = importImage('s', realGif(64, 64, frames: 3), SpaceAssetRole.sticker);
      final nudge = importAudio('n', oggFile(durationMs: 800), SpaceAssetRole.nudgeSound);
      final music = importAudio('m', mp3File(durationMs: 40000, kbps: 32, id3: true), SpaceAssetRole.profileMusic);
      final draft = SpaceManifest(
        rev: 1,
        name: 'Importado',
        baseTheme: NudgeBaseTheme.aero09,
        displayFont: 'Exo2',
        bodyFont: 'Nunito',
        fontFellBack: false,
        wallpaper: 'wallpaper.webp',
        stickers: const ['sticker_1.webp'],
        nudgeSound: 'nudge.${nudge.extension}',
        music: SpaceMusic(file: 'music.${music.extension}'),
      );
      final zip = noNetworkNoDisk(() => NudgeSpacePackage.build(draft, {
            'wallpaper.webp': wall.e2ee,
            'sticker_1.webp': sticker.e2ee,
            'nudge.${nudge.extension}': nudge.e2ee,
            'music.${music.extension}': music.e2ee,
          }));
      final space = parse(zip);
      expect(space.files, hasLength(4));
      expect(space.media['music.mp3']!.durationMs, lessThanOrEqualTo(30000));
      expect(containsAscii(zip, exifSecret), isFalse);
      expect(containsAscii(zip, 'Artista Secreto'), isFalse);
    });
  });
}

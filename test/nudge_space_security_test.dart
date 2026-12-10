// Pruebas de seguridad y privacidad de Nudge Space.
//
// Tres bloques:
//   1. El validador de paquetes .nudgespace rechaza URLs, archivos pesados,
//      rutas peligrosas, bombas zip, formatos disfrazados e imágenes enormes,
//      y cae a la fuente local si piden una que no está en la lista blanca.
//   2. Un escáner estático recorre lib/features/nudge_space/ y falla si el
//      código (sin comentarios) contiene algo que pueda abrir una conexión.
//   3. Widgets de seguridad (candado, aviso de llave cambiada, número de
//      seguridad) ignoran el tema del contacto; el reproductor arranca en pausa.
//
// Ninguna prueba se relaja para que pase: si falla, se corrige el validador.

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:nudge/core/theme.dart';
import 'package:nudge/features/nudge_space/nudge_space.dart';
import 'package:nudge/screens/lock_screen.dart';
import 'package:nudge/widgets/security_widgets.dart';

// ---------------------------------------------------------------------------
// Utilidades: zip hecho a mano (para poder mentir en las cabeceras), imágenes
// reales y cabeceras falsificadas.
// ---------------------------------------------------------------------------

class ZipSpec {
  final String name;
  final List<int> data;
  final bool deflate;

  /// Tamaño descomprimido que se escribe en las cabeceras (por defecto, el real).
  final int? declaredSize;
  final int method;
  final int flags;
  ZipSpec(this.name, this.data, {this.deflate = true, this.declaredSize, int? method, this.flags = 0})
      : method = method ?? (deflate ? 8 : 0);
}

final _crcTable = List<int>.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
  }
  return c;
});

int crc32(List<int> data) {
  var c = 0xFFFFFFFF;
  for (final b in data) {
    c = _crcTable[(c ^ b) & 0xFF] ^ (c >> 8);
  }
  return c ^ 0xFFFFFFFF;
}

Uint8List buildZip(List<ZipSpec> entries) {
  final out = BytesBuilder();
  final central = BytesBuilder();
  void u16(BytesBuilder b, int v) => b.add([v & 0xFF, (v >> 8) & 0xFF]);
  void u32(BytesBuilder b, int v) => b.add([v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF]);
  for (final e in entries) {
    final name = utf8.encode(e.name);
    final body = e.deflate ? ZLibEncoder(raw: true, level: 9).convert(e.data) : e.data;
    final size = e.declaredSize ?? e.data.length;
    final crc = crc32(e.data);
    final offset = out.length;
    u32(out, 0x04034b50);
    u16(out, 20);
    u16(out, e.flags);
    u16(out, e.method);
    u16(out, 0);
    u16(out, 0);
    u32(out, crc);
    u32(out, body.length);
    u32(out, size);
    u16(out, name.length);
    u16(out, 0);
    out.add(name);
    out.add(body);

    u32(central, 0x02014b50);
    u16(central, 20);
    u16(central, 20);
    u16(central, e.flags);
    u16(central, e.method);
    u16(central, 0);
    u16(central, 0);
    u32(central, crc);
    u32(central, body.length);
    u32(central, size);
    u16(central, name.length);
    u16(central, 0);
    u16(central, 0);
    u16(central, 0);
    u16(central, 0);
    u32(central, 0);
    u32(central, offset);
    central.add(name);
  }
  final cdOffset = out.length;
  final cd = central.toBytes();
  out.add(cd);
  u32(out, 0x06054b50);
  u16(out, 0);
  u16(out, 0);
  u16(out, entries.length);
  u16(out, entries.length);
  u32(out, cd.length);
  u32(out, cdOffset);
  u16(out, 0);
  return out.toBytes();
}

final _rng = Random(42);
List<int> noise(int n) => List<int>.generate(n, (_) => _rng.nextInt(256));

Uint8List realPng(int w, int h, {bool noisy = false}) {
  final image = img.Image(width: w, height: h, numChannels: 4);
  for (final p in image) {
    if (noisy) {
      p.setRgba(_rng.nextInt(256), _rng.nextInt(256), _rng.nextInt(256), _rng.nextInt(256));
    } else {
      p.setRgba(30, 144, 255, 255);
    }
  }
  return img.encodePng(image, level: 9);
}

Uint8List realGif(int w, int h, {int frames = 2}) {
  final anim = img.Image(width: w, height: h, numChannels: 3);
  img.fill(anim, color: img.ColorRgb8(255, 0, 0));
  for (var i = 1; i < frames; i++) {
    final f = img.Image(width: w, height: h, numChannels: 3);
    img.fill(f, color: img.ColorRgb8(0, 0, 255 - i));
    anim.addFrame(f);
  }
  return img.encodeGif(anim);
}

/// WebP sin pérdida de 1 x 1 (archivo real).
final tinyWebp = base64.decode('UklGRhoAAABXRUJQVlA4TA0AAAAvAAAAEAcQERGIiP4HAA==');

/// PNG con IHDR que declara las dimensiones pedidas (cabecera falsificada).
Uint8List forgedPng(int w, int h) {
  final b = BytesBuilder();
  b.add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  b.add([0, 0, 0, 13]);
  b.add(ascii.encode('IHDR'));
  final dims = ByteData(13)
    ..setUint32(0, w)
    ..setUint32(4, h)
    ..setUint8(8, 8)
    ..setUint8(9, 6);
  b.add(dims.buffer.asUint8List());
  b.add([0, 0, 0, 0]);
  b.add(noise(64));
  return b.toBytes();
}

/// GIF falsificado: lienzo y cuadros con las dimensiones que se pidan.
Uint8List forgedGif({required int w, required int h, int frames = 1, int? frameW, int? frameH}) {
  final b = BytesBuilder();
  void u16(int v) => b.add([v & 0xFF, (v >> 8) & 0xFF]);
  b.add(ascii.encode('GIF89a'));
  u16(w);
  u16(h);
  b.add([0, 0, 0]);
  for (var i = 0; i < frames; i++) {
    b.add([0x21, 0xF9, 0x04, 0x04, 0x02, 0x00, 0x00, 0x00]);
    b.addByte(0x2C);
    u16(0);
    u16(0);
    u16(frameW ?? w);
    u16(frameH ?? h);
    b.addByte(0);
    b.add([0x02, 0x02, 0x4C, 0x01, 0x00]);
  }
  b.addByte(0x3B);
  return b.toBytes();
}

/// WebP extendido (VP8X) cuyo lienzo declara las dimensiones pedidas.
Uint8List forgedWebpVp8x(int w, int h) {
  final chunk = BytesBuilder();
  chunk.add(ascii.encode('VP8X'));
  chunk.add([10, 0, 0, 0]);
  chunk.add([0, 0, 0, 0]);
  void u24(int v) => chunk.add([v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF]);
  u24(w - 1);
  u24(h - 1);
  final body = chunk.toBytes();
  final b = BytesBuilder();
  b.add(ascii.encode('RIFF'));
  final size = 4 + body.length;
  b.add([size & 0xFF, (size >> 8) & 0xFF, (size >> 16) & 0xFF, (size >> 24) & 0xFF]);
  b.add(ascii.encode('WEBP'));
  b.add(body);
  return b.toBytes();
}

/// WebP con pérdida (VP8) cuyo cuadro clave declara las dimensiones pedidas.
Uint8List forgedWebpVp8(int w, int h) {
  final payload = BytesBuilder();
  payload.add([0x10, 0x02, 0x00]); // etiqueta de cuadro clave
  payload.add([0x9D, 0x01, 0x2A]);
  payload.add([w & 0xFF, (w >> 8) & 0x3F, h & 0xFF, (h >> 8) & 0x3F]);
  payload.add(List<int>.filled(10, 0));
  final p = payload.toBytes();
  final b = BytesBuilder();
  b.add(ascii.encode('RIFF'));
  final size = 4 + 8 + p.length;
  b.add([size & 0xFF, (size >> 8) & 0xFF, 0, 0]);
  b.add(ascii.encode('WEBP'));
  b.add(ascii.encode('VP8 '));
  b.add([p.length & 0xFF, (p.length >> 8) & 0xFF, 0, 0]);
  b.add(p);
  return b.toBytes();
}

/// Primera página Ogg con la cabecera de Opus o Vorbis, y relleno opcional.
Uint8List oggFile({String codec = 'opus', int totalSize = 2048}) {
  final head = codec == 'opus'
      ? [...ascii.encode('OpusHead'), 1, 2, 0x38, 0x01, 0x80, 0xBB, 0, 0, 0, 0, 0]
      : codec == 'vorbis'
          ? [1, ...ascii.encode('vorbis'), 0, 0, 0, 0, 2, 0x44, 0xAC, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xB8, 1]
          : ascii.encode('NotACodecAtAll!!!!!');
  final b = BytesBuilder();
  b.add(ascii.encode('OggS'));
  b.add([0, 0x02]);
  b.add(List<int>.filled(8, 0));
  b.add([1, 0, 0, 0]);
  b.add([0, 0, 0, 0]);
  b.add([0, 0, 0, 0]);
  b.add([1, head.length]);
  b.add(head);
  if (b.length < totalSize) b.add(noise(totalSize - b.length));
  return b.toBytes();
}

Map<String, Object?> baseManifest() => {
      'format': 'nudgespace',
      'version': 1,
      'name': 'Mi espacio',
      'font': 'IBMPlexMono',
      'colors': {
        'background': '#FFFF00',
        'text': '#FFFF00',
        'accent': '#FF00FF',
        'border': '#FF00FF',
      },
      'background': 'media/fondo.png',
      'audio': 'media/loop.ogg',
      'nudgeSound': 'media/nudge.opus',
      'stickers': ['stickers/1.png', 'stickers/2.gif', 'stickers/3.webp'],
    };

Map<String, List<int>> baseFiles() => {
      'media/fondo.png': realPng(64, 96),
      'media/loop.ogg': oggFile(codec: 'opus', totalSize: 4096),
      'media/nudge.opus': oggFile(codec: 'opus', totalSize: 1024),
      'stickers/1.png': realPng(32, 32),
      'stickers/2.gif': realGif(24, 24),
      'stickers/3.webp': tinyWebp,
    };

Uint8List buildPackage({
  Map<String, Object?>? manifest,
  Map<String, List<int>>? files,
  List<ZipSpec> extra = const [],
}) {
  final m = manifest ?? baseManifest();
  final f = files ?? baseFiles();
  return buildZip([
    ZipSpec('space.json', utf8.encode(jsonEncode(m))),
    for (final e in f.entries) ZipSpec(e.key, e.value),
    ...extra,
  ]);
}

/// Corre [body] en una zona donde cualquier intento de red o de disco revienta.
T noNetworkNoDisk<T>(T Function() body) {
  Never boom(String what) => throw StateError('El parser intentó usar $what');
  return HttpOverrides.runZoned(
    () => IOOverrides.runZoned(
      body,
      socketConnect: (host, port, {sourceAddress, sourcePort = 0, timeout}) => boom('Socket.connect'),
      socketStartConnect: (host, port, {sourceAddress, sourcePort = 0}) => boom('Socket.startConnect'),
      serverSocketBind: (address, port, {backlog = 0, v6Only = false, shared = false}) => boom('ServerSocket'),
      createFile: (path) => boom('File($path)'),
      createDirectory: (path) => boom('Directory($path)'),
    ),
    createHttpClient: (_) => boom('HttpClient'),
  );
}

NudgeSpace parse(Uint8List bytes) => noNetworkNoDisk(() => NudgeSpacePackage.parse(bytes));

void expectRejected(Uint8List bytes, SpaceRejectReason reason) {
  try {
    parse(bytes);
  } on SpacePackageException catch (e) {
    expect(e.reason, reason, reason: 'Se rechazó, pero por otro motivo: $e');
    return;
  }
  fail('El paquete debía rechazarse ($reason) y fue aceptado');
}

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
// Tema extremo del contacto.
// ---------------------------------------------------------------------------

const contactYellow = Color(0xFFFFFF00);
const contactMagenta = Color(0xFFFF00FF);

bool isContactColor(Color? c) {
  if (c == null) return false;
  final rgb = c.toARGB32() & 0x00FFFFFF;
  return rgb == 0xFFFF00 || rgb == 0xFF00FF;
}

/// Tema que saldría de un paquete real con colores ilegibles.
ThemeData extremeContactTheme({String background = '#FFFF00'}) {
  final m = baseManifest();
  (m['colors'] as Map)['background'] = background;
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
      expect(m.font, 'IBMPlexMono');
      expect(m.fontFellBack, isFalse);
      expect(m.background, 'media/fondo.png');
      expect(m.audio, 'media/loop.ogg');
      expect(m.nudgeSound, 'media/nudge.opus');
      expect(m.stickers, hasLength(3));
      expect(m.colors!.background, contactYellow);
      expect(space.files.keys, containsAll(baseFiles().keys));
      expect(space.files['media/fondo.png'], baseFiles()['media/fondo.png']);
      expect(space.media['media/fondo.png']!.format, SpaceMediaFormat.png);
      expect(space.media['media/fondo.png']!.width, 64);
      expect(space.media['media/fondo.png']!.height, 96);
      expect(space.media['stickers/2.gif']!.frames, 2);
      expect(space.media['stickers/3.webp']!.format, SpaceMediaFormat.webp);
      expect(space.media['media/loop.ogg']!.format, SpaceMediaFormat.oggOpus);
      expect(space.media['media/nudge.opus']!.format, SpaceMediaFormat.oggOpus);
    });

    test('acepta un paquete mínimo (solo nombre) y archivos sin comprimir', () {
      final zip = buildZip([
        ZipSpec('space.json', utf8.encode(jsonEncode({'format': 'nudgespace', 'version': 1, 'name': 'Solo'})),
            deflate: false),
      ]);
      final space = parse(zip);
      expect(space.manifest.name, 'Solo');
      expect(space.manifest.font, NudgeTheme.mono);
      expect(space.manifest.stickers, isEmpty);
      expect(space.files, isEmpty);
    });

    test('los límites son exactamente los acordados', () {
      expect(SpaceLimits.maxPackageBytes, 1536 * 1024);
      expect(SpaceLimits.maxBackgroundBytes, 300 * 1024);
      expect(SpaceLimits.maxAudioLoopBytes, 250 * 1024);
      expect(SpaceLimits.maxStickerBytes, 150 * 1024);
      expect(SpaceLimits.maxStickers, 4);
    });

    group('bloquea URLs y rutas remotas', () {
      const remotes = [
        'http://evil.example/a.png',
        'https://evil.example/a.png',
        'HTTPS://EVIL.EXAMPLE/A.PNG',
        'ws://evil.example/s',
        'wss://evil.example/s',
        'ftp://evil.example/a.png',
        '//evil.example/a.png',
        'file:///sdcard/a.png',
        'content://media/external/1',
        'data:image/png;base64,iVBORw0KGgo=',
        'javascript:alert(1)',
        r'\\evil.example\share\a.png',
      ];
      for (final field in ['background', 'audio', 'nudgeSound', 'stickers', 'font']) {
        for (final url in remotes) {
          test('$field = $url', () {
            final m = baseManifest();
            m[field] = field == 'stickers' ? ['stickers/1.png', url] : url;
            final reason = field == 'font' && !url.contains('://')
                ? null // una fuente rara sin esquema solo cae a la local
                : SpaceRejectReason.remoteUrl;
            if (reason == null) {
              final space = parse(buildPackage(manifest: m));
              expect(space.manifest.font, NudgeTheme.mono);
              expect(space.manifest.fontFellBack, isTrue);
            } else if (field == 'font' || url.contains('://') || url.startsWith('//') || url.contains(':')) {
              expectRejected(buildPackage(manifest: m), SpaceRejectReason.remoteUrl);
            } else {
              expectRejected(buildPackage(manifest: m), SpaceRejectReason.invalidPath);
            }
          });
        }
      }

      test('una URL escondida en el nombre o en un campo desconocido también falla', () {
        final m1 = baseManifest()..['name'] = 'mira https://evil.example';
        expectRejected(buildPackage(manifest: m1), SpaceRejectReason.remoteUrl);
        final m2 = baseManifest()..['extra'] = {'deep': ['http://evil.example/x']};
        expectRejected(buildPackage(manifest: m2), SpaceRejectReason.remoteUrl);
        final m3 = baseManifest();
        (m3['colors'] as Map)['text'] = 'url(https://evil.example/c)';
        expectRejected(buildPackage(manifest: m3), SpaceRejectReason.remoteUrl);
      });

      test('campos desconocidos (sin URL) se rechazan: el esquema es estricto', () {
        final m = baseManifest()..['autoplay'] = true;
        expectRejected(buildPackage(manifest: m), SpaceRejectReason.badManifest);
      });

      test('rutas no relativas o fuera del paquete se rechazan', () {
        for (final bad in ['/etc/passwd', '../fondo.png', 'media/../../x.png', r'media\fondo.png', 'C:/x.png',
          './media/fondo.png', 'media//fondo.png', 'media/%2e%2e/x.png', '']) {
          final m = baseManifest()..['background'] = bad;
          expectRejected(buildPackage(manifest: m), SpaceRejectReason.invalidPath);
        }
      });

      test('una ruta que no existe en el paquete se rechaza', () {
        final m = baseManifest()..['background'] = 'media/no-existe.png';
        expectRejected(buildPackage(manifest: m), SpaceRejectReason.missingFile);
      });

      test('un archivo del zip que space.json no usa se rechaza', () {
        expectRejected(buildPackage(extra: [ZipSpec('media/oculto.png', realPng(8, 8))]),
            SpaceRejectReason.unknownFile);
      });
    });

    group('límites de peso', () {
      test('paquete de más de 1.5 MB', () {
        final bytes = buildPackage(extra: [ZipSpec('relleno.bin', noise(1600 * 1024), deflate: false)]);
        expect(bytes.length, greaterThan(SpaceLimits.maxPackageBytes));
        expectRejected(bytes, SpaceRejectReason.packageTooLarge);
      });

      test('fondo de más de 300 KB (PNG real)', () {
        final big = realPng(330, 330, noisy: true);
        expect(big.length, greaterThan(300 * 1024));
        final files = baseFiles()..['media/fondo.png'] = big;
        expectRejected(buildPackage(files: files), SpaceRejectReason.fileTooLarge);
      });

      test('fondo justo en el límite se acepta', () {
        final files = baseFiles();
        final png = realPng(64, 96);
        // PNG válido con relleno al final hasta 300 KB exactos.
        files['media/fondo.png'] = [...png, ...List<int>.filled(300 * 1024 - png.length, 0)];
        expect(parse(buildPackage(files: files)).files['media/fondo.png']!.length, 300 * 1024);
      });

      test('loop de audio de más de 250 KB', () {
        final files = baseFiles()..['media/loop.ogg'] = oggFile(codec: 'opus', totalSize: 250 * 1024 + 1);
        expectRejected(buildPackage(files: files), SpaceRejectReason.fileTooLarge);
      });

      test('sticker de más de 150 KB', () {
        final big = realPng(210, 210, noisy: true);
        expect(big.length, greaterThan(150 * 1024));
        final files = baseFiles()..['stickers/1.png'] = big;
        expectRejected(buildPackage(files: files), SpaceRejectReason.fileTooLarge);
      });

      test('sonido de Nudge de más de ${SpaceLimits.maxNudgeSoundBytes ~/ 1024} KB', () {
        final files = baseFiles()
          ..['media/nudge.opus'] = oggFile(codec: 'opus', totalSize: SpaceLimits.maxNudgeSoundBytes + 1);
        expectRejected(buildPackage(files: files), SpaceRejectReason.fileTooLarge);
      });

      test('más de 4 stickers', () {
        final files = baseFiles();
        final m = baseManifest();
        final stickers = <String>[];
        for (var i = 1; i <= 5; i++) {
          files['stickers/s$i.png'] = realPng(16, 16);
          stickers.add('stickers/s$i.png');
        }
        files.removeWhere((k, _) => k.startsWith('stickers/') && !k.contains('/s'));
        m['stickers'] = stickers;
        expectRejected(buildPackage(manifest: m, files: files), SpaceRejectReason.tooManyStickers);
      });

      test('4 stickers se aceptan', () {
        final files = baseFiles()..['stickers/4.png'] = realPng(16, 16);
        final m = baseManifest();
        m['stickers'] = [...(m['stickers'] as List), 'stickers/4.png'];
        expect(parse(buildPackage(manifest: m, files: files)).manifest.stickers, hasLength(4));
      });
    });

    group('path traversal y bombas zip', () {
      for (final name in ['../evil.png', 'media/../../evil.png', '/etc/passwd', r'..\evil.png', r'C:\evil.png',
        'C:/evil.png', 'media/./x.png', 'media/\u0000.png']) {
        test('entrada "$name"', () {
          expectRejected(buildPackage(extra: [ZipSpec(name, realPng(8, 8))]), SpaceRejectReason.invalidPath);
        });
      }

      test('más entradas de las permitidas', () {
        final extra = [for (var i = 0; i < SpaceLimits.maxEntries; i++) ZipSpec('x/$i.bin', [i])];
        expectRejected(buildPackage(extra: extra), SpaceRejectReason.tooManyEntries);
      });

      test('nombres repetidos', () {
        expectRejected(buildPackage(extra: [ZipSpec('media/fondo.png', realPng(8, 8))]),
            SpaceRejectReason.badZip);
      });

      test('bomba que miente en la cabecera: se corta mientras se descomprime', () {
        // Declara 2 KB; en realidad son 64 MB de ceros (~64 KB comprimidos).
        final bomb = List<int>.filled(64 * 1024 * 1024, 0);
        final files = baseFiles()..remove('media/fondo.png');
        final zip = buildZip([
          ZipSpec('space.json', utf8.encode(jsonEncode(baseManifest()))),
          ZipSpec('media/fondo.png', bomb, declaredSize: 2048),
          for (final e in files.entries) ZipSpec(e.key, e.value),
        ]);
        expect(zip.length, lessThan(SpaceLimits.maxPackageBytes));
        try {
          parse(zip);
          fail('La bomba fue aceptada');
        } on SpacePackageException catch (e) {
          expect(e.reason, SpaceRejectReason.zipBomb);
          // Se detuvo cerca del tamaño declarado, sin inflar los 64 MB.
          expect(e.bytesInflated, isNotNull);
          expect(e.bytesInflated!, lessThan(1024 * 1024));
        }
      });

      test('bomba en space.json también se corta en el flujo', () {
        final zip = buildZip([
          ZipSpec('space.json', List<int>.filled(32 * 1024 * 1024, 0x20), declaredSize: 100),
        ]);
        try {
          parse(zip);
          fail('La bomba fue aceptada');
        } on SpacePackageException catch (e) {
          expect(e.reason, SpaceRejectReason.zipBomb);
          expect(e.bytesInflated!, lessThan(1024 * 1024));
        }
      });

      test('bomba honesta (cabecera real enorme) se rechaza antes de inflar', () {
        final files = baseFiles()..['media/fondo.png'] = List<int>.filled(8 * 1024 * 1024, 0);
        expectRejected(buildPackage(files: files), SpaceRejectReason.fileTooLarge);
      });

      test('archivo que infla menos de lo declarado (zip alterado) se rechaza', () {
        final files = baseFiles()..remove('media/fondo.png');
        final zip = buildZip([
          ZipSpec('space.json', utf8.encode(jsonEncode(baseManifest()))),
          ZipSpec('media/fondo.png', realPng(16, 16), declaredSize: 200 * 1024),
          for (final e in files.entries) ZipSpec(e.key, e.value),
        ]);
        expectRejected(zip, SpaceRejectReason.badZip);
      });

      test('método de compresión desconocido o cifrado se rechaza', () {
        expectRejected(buildPackage(extra: []).let((_) => buildZip([
              ZipSpec('space.json', utf8.encode(jsonEncode({'format': 'nudgespace', 'version': 1, 'name': 'x'})),
                  deflate: false, method: 12),
            ])), SpaceRejectReason.badZip);
        expectRejected(buildZip([
          ZipSpec('space.json', utf8.encode(jsonEncode({'format': 'nudgespace', 'version': 1, 'name': 'x'})),
              flags: 1),
        ]), SpaceRejectReason.badZip);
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
        expectRejected(buildZip([ZipSpec('media/fondo.png', realPng(8, 8))]), SpaceRejectReason.badManifest);
      });
    });

    group('magic bytes', () {
      Uint8List withBackground(String path, List<int> data) {
        final m = baseManifest()..['background'] = path;
        final files = baseFiles()
          ..remove('media/fondo.png')
          ..[path] = data;
        return buildPackage(manifest: m, files: files);
      }

      test('texto renombrado a .png, .webp y .gif', () {
        final text = utf8.encode('<html><img src=x></html>' * 10);
        for (final ext in ['png', 'webp', 'gif']) {
          expectRejected(withBackground('media/fondo.$ext', text), SpaceRejectReason.badMagic);
        }
      });

      test('binario aleatorio o ejecutable renombrado', () {
        final elf = [0x7F, 0x45, 0x4C, 0x46, ...noise(200)];
        expectRejected(withBackground('media/fondo.webp', elf), SpaceRejectReason.badMagic);
        expectRejected(withBackground('media/fondo.gif', noise(300)), SpaceRejectReason.badMagic);
      });

      test('formato real distinto de la extensión', () {
        expectRejected(withBackground('media/fondo.png', realGif(8, 8)), SpaceRejectReason.badMagic);
        expectRejected(withBackground('media/fondo.webp', realPng(8, 8)), SpaceRejectReason.badMagic);
        expectRejected(withBackground('media/fondo.gif', tinyWebp), SpaceRejectReason.badMagic);
      });

      test('RIFF que no es WebP (WAV/AVI)', () {
        final wav = [...ascii.encode('RIFF'), 36, 0, 0, 0, ...ascii.encode('WAVEfmt '), ...noise(40)];
        expectRejected(withBackground('media/fondo.webp', wav), SpaceRejectReason.badMagic);
      });

      test('audio: texto o MP3 renombrado a .ogg/.opus', () {
        final text = utf8.encode('no soy audio ' * 20);
        final mp3 = [...ascii.encode('ID3'), 4, 0, 0, ...noise(300)];
        for (final ext in ['ogg', 'opus']) {
          final m = baseManifest()..['audio'] = 'media/loop.$ext';
          for (final data in [text, mp3]) {
            final files = baseFiles()
              ..remove('media/loop.ogg')
              ..['media/loop.$ext'] = data;
            expectRejected(buildPackage(manifest: m, files: files), SpaceRejectReason.badMagic);
          }
        }
      });

      test('Ogg que no es Opus (Vorbis u otro códec) se rechaza', () {
        final files = baseFiles()..['media/loop.ogg'] = oggFile(codec: 'other');
        expectRejected(buildPackage(files: files), SpaceRejectReason.badMagic);
        final files1 = baseFiles()..['media/loop.ogg'] = oggFile(codec: 'vorbis');
        expectRejected(buildPackage(files: files1), SpaceRejectReason.badMagic);
        final files2 = baseFiles()..['media/nudge.opus'] = oggFile(codec: 'vorbis');
        expectRejected(buildPackage(files: files2), SpaceRejectReason.badMagic);
      });

      test('extensiones fuera de la lista blanca (.svg, .jpg, .mp3, sin extensión)', () {
        for (final path in ['media/fondo.svg', 'media/fondo.jpg', 'media/fondo', 'media/fondo.png.exe']) {
          expectRejected(withBackground(path, realPng(8, 8)), SpaceRejectReason.unsupportedType);
        }
        final m = baseManifest()..['audio'] = 'media/loop.mp3';
        final files = baseFiles()
          ..remove('media/loop.ogg')
          ..['media/loop.mp3'] = oggFile();
        expectRejected(buildPackage(manifest: m, files: files), SpaceRejectReason.unsupportedType);
      });

      test('una imagen en el campo de audio (o al revés) se rechaza', () {
        final m = baseManifest()..['audio'] = 'media/fondo.png';
        final files = baseFiles()..remove('media/loop.ogg');
        expectRejected(buildPackage(manifest: m, files: files), SpaceRejectReason.unsupportedType);
      });
    });

    group('límites de resolución', () {
      Uint8List withBackground(String path, List<int> data) {
        final m = baseManifest()..['background'] = path;
        final files = baseFiles()
          ..remove('media/fondo.png')
          ..[path] = data;
        return buildPackage(manifest: m, files: files);
      }

      test('PNG de 10000 x 10000 (cabecera falsificada)', () {
        expectRejected(withBackground('media/fondo.png', forgedPng(10000, 10000)), SpaceRejectReason.resolution);
      });

      test('PNG de un lado demasiado largo aunque tenga pocos píxeles', () {
        expectRejected(withBackground('media/fondo.png', forgedPng(SpaceLimits.maxBackgroundSide + 1, 10)),
            SpaceRejectReason.resolution);
      });

      test('PNG dentro del lado máximo pero con demasiados píxeles', () {
        expectRejected(withBackground('media/fondo.png', forgedPng(2000, 2000)), SpaceRejectReason.resolution);
      });

      test('PNG de 0 x 0', () {
        expectRejected(withBackground('media/fondo.png', forgedPng(0, 0)), SpaceRejectReason.resolution);
      });

      test('GIF con lienzo enorme', () {
        expectRejected(withBackground('media/fondo.gif', forgedGif(w: 5000, h: 5000)), SpaceRejectReason.resolution);
      });

      test('GIF con un cuadro más grande que el lienzo', () {
        expectRejected(withBackground('media/fondo.gif', forgedGif(w: 100, h: 100, frameW: 9000, frameH: 9000)),
            SpaceRejectReason.resolution);
      });

      test('GIF con demasiados cuadros', () {
        expectRejected(
            withBackground('media/fondo.gif', forgedGif(w: 10, h: 10, frames: SpaceLimits.maxGifFrames + 1)),
            SpaceRejectReason.resolution);
      });

      test('GIF animado cuyo total de píxeles reventaría la memoria', () {
        expectRejected(withBackground('media/fondo.gif', forgedGif(w: 1000, h: 1000, frames: 20)),
            SpaceRejectReason.resolution);
      });

      test('WebP VP8X y VP8 enormes', () {
        expectRejected(withBackground('media/fondo.webp', forgedWebpVp8x(16000, 16000)), SpaceRejectReason.resolution);
        expectRejected(withBackground('media/fondo.webp', forgedWebpVp8(4000, 4000)), SpaceRejectReason.resolution);
      });

      test('sticker más grande que ${SpaceLimits.maxStickerSide} px (PNG real)', () {
        final files = baseFiles()..['stickers/1.png'] = realPng(SpaceLimits.maxStickerSide + 1, 16);
        expectRejected(buildPackage(files: files), SpaceRejectReason.resolution);
      });

      test('el fondo válido más grande permitido pasa (cabecera)', () {
        final space = parse(withBackground('media/fondo.webp', forgedWebpVp8x(1080, 2400)));
        expect(space.media['media/fondo.webp']!.width, 1080);
        expect(space.media['media/fondo.webp']!.height, 2400);
      });
    });

    group('lista blanca de fuentes', () {
      test('las fuentes permitidas existen en assets/fonts y en pubspec, con licencia OFL', () {
        final pubspec = File('pubspec.yaml').readAsStringSync();
        expect(File('assets/fonts/OFL.txt').existsSync(), isTrue);
        expect(SpaceFonts.allowed, contains(NudgeTheme.mono));
        for (final family in SpaceFonts.allowed) {
          expect(pubspec, contains('family: $family'));
          final files = Directory('assets/fonts').listSync().map((f) => f.path.split('/').last);
          expect(files.any((f) => f.startsWith('$family-') && f.endsWith('.ttf')), isTrue,
              reason: 'Falta el .ttf de $family en assets/fonts');
        }
        expect(SpaceFonts.fallback, NudgeTheme.mono);
      });

      for (final font in ['Comic Sans MS', 'Roboto', 'Inter', '../../fonts/evil.ttf', 'fonts/x.ttf', '', '   ']) {
        test('"$font" cae a la fuente local sin error ni descarga', () {
          final m = baseManifest()..['font'] = font;
          final space = parse(buildPackage(manifest: m)); // zona sin red ni disco
          expect(space.manifest.font, SpaceFonts.fallback);
          expect(space.manifest.fontFellBack, isTrue);
        });
      }

      test('fuente de tipo incorrecto (número) también cae a la local', () {
        final m = baseManifest()..['font'] = 42;
        final space = parse(buildPackage(manifest: m));
        expect(space.manifest.font, SpaceFonts.fallback);
      });

      test('una fuente permitida se respeta', () {
        expect(parse(buildPackage()).manifest.font, 'IBMPlexMono');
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
      ('transparente', '#00FFFF00', true),
      ('sin SecureBaseTheme', '#80FFFF00', false),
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
            find.ancestor(of: title, matching: find.byType(Material)).last);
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
          body: SpaceAudioPlayer(controller: controller, bytes: space.files[space.manifest.audio!]!),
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
        Scaffold(body: SpaceAudioPlayer(bytes: space.files[space.manifest.audio!]!)),
      ));
      final state = tester.state<SpaceAudioPlayerState>(find.byType(SpaceAudioPlayer));
      expect(state.controller.isPlaying, isFalse);
    });
  });
}

extension<T> on T {
  R let<R>(R Function(T) f) => f(this);
}

// Material de prueba compartido para Nudge Space: zip hecho a mano (para poder
// mentir en las cabeceras), imágenes y audios reales, cabeceras falsificadas y
// un paquete base válido (formato 2).

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:nudge/features/nudge_space/nudge_space.dart';
import 'package:nudge/features/nudge_space/space_audio.dart' show oggCrc;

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

// ─────────────────────────────── imágenes ───────────────────────────────

img.Image solidImage(int w, int h, {bool noisy = false, int channels = 4}) {
  final image = img.Image(width: w, height: h, numChannels: channels);
  for (final p in image) {
    if (noisy) {
      p.setRgba(_rng.nextInt(256), _rng.nextInt(256), _rng.nextInt(256), 255);
    } else {
      p.setRgba(30, 144, 255, 255);
    }
  }
  return image;
}

Uint8List realPng(int w, int h, {bool noisy = false}) => img.encodePng(solidImage(w, h, noisy: noisy), level: 9);

/// WebP real sin pérdida (lo que más pesa con ruido: sirve para pasarse del límite).
Uint8List realWebp(int w, int h, {bool noisy = false}) => img.encodeWebP(solidImage(w, h, noisy: noisy));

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

/// WebP animado real.
Uint8List realAnimatedWebp(int w, int h, {int frames = 3}) {
  final anim = solidImage(w, h);
  anim.frameDuration = 100;
  for (var i = 1; i < frames; i++) {
    final f = solidImage(w, h);
    img.fill(f, color: img.ColorRgba8(0, 200, i * 40, 255));
    f.frameDuration = 100;
    anim.addFrame(f);
  }
  return img.encodeWebP(anim);
}

/// WebP sin pérdida de 1 x 1 (archivo real).
final tinyWebp = base64.decode('UklGRhoAAABXRUJQVlA4TA0AAAAvAAAAEAcQERGIiP4HAA==');

/// Texto que se esconde en el EXIF de [jpegWithGps].
const exifSecret = 'CASA-SECRETA-19.4326N';

/// JPEG real con EXIF: descripción, cámara y coordenadas GPS.
Uint8List jpegWithGps(int w, int h) {
  final image = solidImage(w, h, noisy: true, channels: 3);
  image.exif.imageIfd['ImageDescription'] = exifSecret;
  image.exif.imageIfd['Make'] = 'CamaraEspia';
  image.exif.gpsIfd['GPSLatitudeRef'] = 'N';
  image.exif.gpsIfd['GPSLongitudeRef'] = 'W';
  return img.encodeJpg(image, quality: 90);
}

bool containsAscii(List<int> data, String needle) {
  final n = ascii.encode(needle);
  outer:
  for (var i = 0; i + n.length <= data.length; i++) {
    for (var j = 0; j < n.length; j++) {
      if (data[i + j] != n[j]) continue outer;
    }
    return true;
  }
  return false;
}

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
Uint8List forgedWebpVp8x(int w, int h, {int flags = 0}) {
  final chunk = BytesBuilder();
  chunk.add(ascii.encode('VP8X'));
  chunk.add([10, 0, 0, 0]);
  chunk.add([flags, 0, 0, 0]);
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

// ──────────────────────────────── audio ────────────────────────────────

/// Una página Ogg con CRC correcto.
Uint8List oggPage({required int type, required int granule, required int seq, required List<int> body, int serial = 0x4E554447}) {
  final segs = <int>[];
  var n = body.length;
  while (n >= 255) {
    segs.add(255);
    n -= 255;
  }
  segs.add(n);
  if (segs.length > 255) throw ArgumentError('página demasiado grande');
  final b = BytesBuilder()
    ..add(ascii.encode('OggS'))
    ..add([0, type]);
  final g = ByteData(8)..setInt64(0, granule, Endian.little);
  b.add(g.buffer.asUint8List());
  final s = ByteData(12)
    ..setUint32(0, serial, Endian.little)
    ..setUint32(4, seq, Endian.little);
  b.add(s.buffer.asUint8List());
  b.addByte(segs.length);
  b.add(segs);
  b.add(body);
  final page = b.toBytes();
  ByteData.sublistView(page).setUint32(22, oggCrc(page), Endian.little);
  return page;
}

/// Ogg real en estructura (páginas encadenadas, CRC, granule): Opus, Vorbis o
/// un códec desconocido. [tags] se mete en los comentarios (para ver que se borran).
Uint8List oggFile({String codec = 'opus', int durationMs = 1000, int totalSize = 2048, String? tags}) {
  const preSkip = 312;
  final rate = codec == 'vorbis' ? 44100 : 48000;
  final List<int> head;
  final List<int> second;
  final comment = tags == null ? <int>[] : utf8.encode(tags);
  List<int> le32(int v) => [v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF];
  if (codec == 'opus') {
    head = [...ascii.encode('OpusHead'), 1, 2, preSkip & 0xFF, preSkip >> 8, ...le32(48000), 0, 0, 0];
    second = [
      ...ascii.encode('OpusTags'), ...le32(4), ...ascii.encode('test'), //
      ...le32(tags == null ? 0 : 1), if (tags != null) ...le32(comment.length), ...comment,
    ];
  } else if (codec == 'vorbis') {
    head = [1, ...ascii.encode('vorbis'), 0, 0, 0, 0, 2, ...le32(44100), ...List.filled(12, 0), 0xB8, 1];
    second = [3, ...ascii.encode('vorbis'), ...le32(4), ...ascii.encode('test'), ...le32(0), ...comment, 1];
  } else {
    head = ascii.encode('NotACodecAtAll!!!!!');
    second = noise(20);
  }
  final pages = <Uint8List>[
    oggPage(type: 0x02, granule: 0, seq: 0, body: head),
    oggPage(type: 0x00, granule: 0, seq: 1, body: second),
  ];
  var size = pages.fold<int>(0, (a, p) => a + p.length);
  final endGranule = (codec == 'opus' ? preSkip : 0) + durationMs * rate ~/ 1000;
  // Páginas de audio hasta llegar (al menos) al tamaño pedido; el granule crece parejo.
  int pageSize(int body) => 27 + body ~/ 255 + 1 + body;
  final bodies = <int>[];
  var planned = size;
  do {
    var body = min(4000, max(1, totalSize - planned - 27 - 16));
    while (planned + pageSize(body) < totalSize && body < 4000) {
      body++;
    }
    bodies.add(body);
    planned += pageSize(body);
  } while (planned < totalSize);
  final total = bodies.fold<int>(0, (a, b) => a + b);
  var acc = 0;
  for (var i = 0; i < bodies.length; i++) {
    acc += bodies[i];
    final last = i == bodies.length - 1;
    final granule = last ? endGranule : (codec == 'opus' ? preSkip : 0) + (endGranule - (codec == 'opus' ? preSkip : 0)) * acc ~/ total;
    final p = oggPage(type: last ? 0x04 : 0x00, granule: granule, seq: 2 + i, body: noise(bodies[i]));
    pages.add(p);
    size += p.length;
  }
  final b = BytesBuilder();
  for (final p in pages) {
    b.add(p);
  }
  return b.toBytes();
}

/// MP3 de capa III (cuadros reales en estructura, contenido de ruido).
/// [kbps] en MPEG-1 a 44.1 kHz; con [id3] lleva etiquetas al principio y al final.
Uint8List mp3File({int durationMs = 1000, int kbps = 64, bool id3 = false, String tagText = 'Artista Secreto'}) {
  const bitrates = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320];
  final idx = bitrates.indexOf(kbps);
  if (idx <= 0) throw ArgumentError('kbps no válido');
  final frameLen = 144 * kbps * 1000 ~/ 44100;
  final frames = (durationMs * 44100 / 1152 / 1000).ceil();
  final b = BytesBuilder();
  if (id3) {
    final body = [...ascii.encode('TIT2'), 0, 0, 0, tagText.length + 1, 0, 0, 0, ...ascii.encode(tagText)];
    b.add([...ascii.encode('ID3'), 4, 0, 0, 0, 0, 0, body.length]);
    b.add(body);
  }
  for (var i = 0; i < frames; i++) {
    b.add([0xFF, 0xFB, (idx << 4) | 0x00, 0xC4]);
    b.add(noise(frameLen - 4));
  }
  if (id3) {
    b.add([...ascii.encode('TAG'), ...ascii.encode(tagText.padRight(125, ' '))]);
  }
  return b.toBytes();
}

// ─────────────────────────────── paquete ───────────────────────────────

const contactYellow = Color(0xFFFFFF00);
const contactMagenta = Color(0xFFFF00FF);

bool isContactColor(Color? c) {
  if (c == null) return false;
  final rgb = c.toARGB32() & 0x00FFFFFF;
  return rgb == 0xFFFF00 || rgb == 0xFF00FF;
}

/// Colores extremos (amarillo sobre amarillo, bordes magenta).
Map<String, Object?> hostileColors({String bg = '#FFFF00'}) => <String, Object?>{
      'bg': bg,
      'surface': '#FFFF00',
      'surfaceGlass': '#FFFF00',
      'borderSpecular': '#FF00FF',
      'primary': '#FF00FF',
      'onPrimary': '#FFFF00',
      'accent': '#FF00FF',
      'onAccent': '#FFFF00',
      'text': '#FFFF00',
      'textMuted': '#FFFF00',
    };

Map<String, Object?> baseManifest() => <String, Object?>{
      'format': 'nudgespace',
      'schemaVersion': 2,
      'tokensVersion': '2.0.0',
      'rev': 3,
      'name': 'Mi espacio',
      'baseTheme': 'aero_09',
      'profile': <String, Object?>{'headline': 'Hola', 'bio': 'Dibujo y escucho música.\nNota: sin enlaces.'},
      'color': <String, Object?>{'dark': hostileColors(), 'light': hostileColors()},
      'fonts': <String, Object?>{'display': 'Exo2', 'body': 'Nunito'},
      'assets': <String, Object?>{
        'wallpaper': 'wallpaper.webp',
        'banner': 'banner.webp',
        'stickers': <Object?>['sticker_1.webp', 'sticker_2.gif', 'sticker_3.webp'],
        'nudgeSound': 'nudge.opus',
        'messageSound': 'message.ogg',
        'profileMusic': <String, Object?>{'file': 'music.mp3', 'title': 'Mi canción', 'startsPaused': true},
      },
    };

Map<String, List<int>> baseFiles() => {
      'wallpaper.webp': realWebp(64, 96),
      'banner.webp': realWebp(96, 32),
      'sticker_1.webp': realWebp(32, 32),
      'sticker_2.gif': realGif(24, 24),
      'sticker_3.webp': realAnimatedWebp(16, 16),
      'nudge.opus': oggFile(codec: 'opus', durationMs: 1000, totalSize: 1024),
      'message.ogg': oggFile(codec: 'vorbis', durationMs: 500, totalSize: 1024),
      'music.mp3': mp3File(durationMs: 2000),
    };

/// Nombres de archivo que usa un space.json (aunque sea inválido).
List<String> usedNames(Map<String, Object?> m) {
  final a = m['assets'];
  if (a is! Map) return const [];
  final out = <String>[];
  for (final k in ['wallpaper', 'banner', 'nudgeSound', 'messageSound']) {
    if (a[k] is String) out.add(a[k] as String);
  }
  if (a['stickers'] is List) out.addAll((a['stickers'] as List).whereType<String>());
  final pm = a['profileMusic'];
  if (pm is Map && pm['file'] is String) out.add(pm['file'] as String);
  return out;
}

/// Arma un paquete. Si space.json no trae `sha256`, se calcula para los
/// archivos que usa (los que falten en [files] se huellan vacíos).
Uint8List buildPackage({
  Map<String, Object?>? manifest,
  Map<String, List<int>>? files,
  List<ZipSpec> extra = const [],
  bool deflate = true,
}) {
  final m = manifest ?? baseManifest();
  final f = files ?? baseFiles();
  if (!m.containsKey('sha256')) {
    m['sha256'] = {for (final n in usedNames(m)) n: sha256Hex(f[n] ?? const [])};
  }
  return buildZip([
    ZipSpec('space.json', utf8.encode(jsonEncode(m)), deflate: deflate),
    for (final e in f.entries) ZipSpec(e.key, e.value, deflate: deflate),
    ...extra,
  ]);
}

/// Corre [body] en una zona donde cualquier intento de red o de disco revienta.
T noNetworkNoDisk<T>(T Function() body) {
  Never boom(String what) => throw StateError('Se intentó usar $what');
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

SpacePackageException rejectionOf(void Function() body) {
  try {
    noNetworkNoDisk(body);
  } on SpacePackageException catch (e) {
    return e;
  }
  fail('Debía rechazarse y fue aceptado');
}

void expectRejected(Uint8List bytes, SpaceRejectReason reason) {
  final e = rejectionOf(() => NudgeSpacePackage.parse(bytes));
  expect(e.reason, reason, reason: 'Se rechazó, pero por otro motivo: $e');
}

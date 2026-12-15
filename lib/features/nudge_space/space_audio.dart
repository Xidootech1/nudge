import 'dart:convert';
import 'dart:typed_data';

/// Audio de Nudge Space sin decodificarlo: reconoce Ogg (Opus o Vorbis) y
/// MP3 por sus bytes reales, mide la duración, recorta en límite de página o
/// de cuadro (sin recodificar) y quita etiquetas con datos personales.
///
/// Todo en memoria y en Dart puro: nada de red, disco ni plugins.
enum SpaceAudioCodec { opus, vorbis, mp3 }

class SpaceAudioInfo {
  const SpaceAudioInfo(this.codec, this.durationMs);
  final SpaceAudioCodec codec;
  final int durationMs;
}

/// El archivo no es del formato que dice ser (o está dañado).
class SpaceAudioFormatException implements Exception {
  const SpaceAudioFormatException(this.message);
  final String message;
  @override
  String toString() => 'SpaceAudioFormatException: $message';
}

Never _bad(String why) => throw SpaceAudioFormatException(why);

bool _at(Uint8List d, int o, List<int> sig) {
  if (o < 0 || d.length < o + sig.length) return false;
  for (var i = 0; i < sig.length; i++) {
    if (d[o + i] != sig[i]) return false;
  }
  return true;
}

final _oggS = ascii.encode('OggS');
final _opusHead = ascii.encode('OpusHead');
final _opusTags = ascii.encode('OpusTags');
final _vorbisId = [1, ...ascii.encode('vorbis')];

// ───────────────────────────── Ogg ─────────────────────────────

/// Una página Ogg ya comprobada (estructura y CRC).
class OggPage {
  OggPage(this.offset, this.length, this.headerType, this.granule, this.sequence, this.segments);
  final int offset;
  final int length;
  final int headerType;
  final int granule;
  final int sequence;

  /// Tabla de segmentos (lacing).
  final List<int> segments;

  int get bodyOffset => offset + 27 + segments.length;
  bool get isFirst => (headerType & 0x02) != 0;
  bool get isLast => (headerType & 0x04) != 0;
}

final List<int> _oggCrcTable = List<int>.generate(256, (i) {
  var r = i << 24;
  for (var k = 0; k < 8; k++) {
    r = (r & 0x80000000) != 0 ? ((r << 1) ^ 0x04C11DB7) : (r << 1);
  }
  return r & 0xFFFFFFFF;
});

/// CRC de una página Ogg (con el campo del CRC en cero).
int oggCrc(Uint8List page) {
  var crc = 0;
  for (var i = 0; i < page.length; i++) {
    final b = (i >= 22 && i < 26) ? 0 : page[i];
    crc = ((crc << 8) & 0xFFFFFFFF) ^ _oggCrcTable[((crc >> 24) & 0xFF) ^ b];
  }
  return crc;
}

/// Recorre todas las páginas: tienen que encadenarse hasta el final exacto
/// del archivo, con su CRC correcto y un solo flujo.
List<OggPage> readOggPages(Uint8List d) {
  final pages = <OggPage>[];
  final b = ByteData.sublistView(d);
  var p = 0;
  int? serial;
  while (p < d.length) {
    if (!_at(d, p, _oggS) || p + 27 > d.length) _bad('página Ogg inválida en $p');
    if (d[p + 4] != 0) _bad('versión de Ogg desconocida');
    final n = d[p + 26];
    if (p + 27 + n > d.length) _bad('Ogg truncado');
    final segs = d.sublist(p + 27, p + 27 + n);
    final body = segs.fold<int>(0, (a, s) => a + s);
    final len = 27 + n + body;
    if (p + len > d.length) _bad('Ogg truncado');
    final s = b.getUint32(p + 14, Endian.little);
    if (serial != null && s != serial) _bad('Ogg con más de un flujo');
    serial = s;
    final page = Uint8List.sublistView(d, p, p + len);
    if (oggCrc(page) != b.getUint32(p + 22, Endian.little)) _bad('CRC de página Ogg incorrecto');
    pages.add(OggPage(p, len, d[p + 5], b.getInt64(p + 6, Endian.little), b.getUint32(p + 18, Endian.little), segs));
    p += len;
  }
  if (pages.isEmpty || !pages.first.isFirst) _bad('Ogg sin página inicial');
  return pages;
}

/// Códec del primer paquete (la página inicial).
SpaceAudioCodec oggCodec(Uint8List d, List<OggPage> pages) {
  final first = pages.first;
  final o = first.bodyOffset;
  if (_at(d, o, _opusHead)) {
    if (first.length - (o - first.offset) < 19) _bad('cabecera Opus corta');
    if ((d[o + 8] & 0xF0) != 0 || d[o + 9] == 0) _bad('cabecera Opus inválida');
    return SpaceAudioCodec.opus;
  }
  if (_at(d, o, _vorbisId)) {
    if (first.length - (o - first.offset) < 30) _bad('cabecera Vorbis corta');
    final rate = ByteData.sublistView(d).getUint32(o + 12, Endian.little);
    if (rate == 0) _bad('cabecera Vorbis inválida');
    return SpaceAudioCodec.vorbis;
  }
  _bad('el Ogg no es Opus ni Vorbis');
}

int _oggRate(Uint8List d, OggPage first, SpaceAudioCodec codec) =>
    codec == SpaceAudioCodec.opus ? 48000 : ByteData.sublistView(d).getUint32(first.bodyOffset + 12, Endian.little);

int _opusPreSkip(Uint8List d, OggPage first) =>
    ByteData.sublistView(d).getUint16(first.bodyOffset + 10, Endian.little);

int _oggSamplesToMs(Uint8List d, List<OggPage> pages, SpaceAudioCodec codec, int granule) {
  final first = pages.first;
  final skip = codec == SpaceAudioCodec.opus ? _opusPreSkip(d, first) : 0;
  final samples = granule - skip;
  if (samples <= 0) return 0;
  return (samples * 1000) ~/ _oggRate(d, first, codec);
}

int _lastGranule(List<OggPage> pages) {
  for (final p in pages.reversed) {
    if (p.granule >= 0) return p.granule;
  }
  return 0;
}

// ───────────────────────────── MP3 ─────────────────────────────

const _mp3Bitrates = <List<int>>[
  // MPEG-1 capa III
  [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0],
  // MPEG-2 y 2.5 capa III
  [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160, 0],
];
const _mp3Rates = <int, List<int>>{
  3: [44100, 48000, 32000], // MPEG-1
  2: [22050, 24000, 16000], // MPEG-2
  0: [11025, 12000, 8000], // MPEG-2.5
};

class _Mp3Frame {
  const _Mp3Frame(this.length, this.samples, this.rate);
  final int length;
  final int samples;
  final int rate;
}

/// Cabecera de cuadro MP3 (solo capa III) en [o], o null si no hay una.
_Mp3Frame? _mp3FrameAt(Uint8List d, int o) {
  if (o + 4 > d.length || d[o] != 0xFF || (d[o + 1] & 0xE0) != 0xE0) return null;
  final version = (d[o + 1] >> 3) & 0x03; // 3 = MPEG-1, 2 = MPEG-2, 0 = 2.5
  final layer = (d[o + 1] >> 1) & 0x03; // 1 = capa III
  if (version == 1 || layer != 1) return null;
  final bitrateIndex = (d[o + 2] >> 4) & 0x0F;
  final rateIndex = (d[o + 2] >> 2) & 0x03;
  if (bitrateIndex == 0 || bitrateIndex == 15 || rateIndex == 3) return null;
  final padding = (d[o + 2] >> 1) & 0x01;
  final mpeg1 = version == 3;
  final bitrate = _mp3Bitrates[mpeg1 ? 0 : 1][bitrateIndex] * 1000;
  final rate = _mp3Rates[version]![rateIndex];
  final samples = mpeg1 ? 1152 : 576;
  final length = (samples ~/ 8) * bitrate ~/ rate + padding;
  if (length < 4) return null;
  return _Mp3Frame(length, samples, rate);
}

int _id3v2Size(Uint8List d) {
  if (!_at(d, 0, ascii.encode('ID3')) || d.length < 10) return 0;
  final size = (d[6] & 0x7F) << 21 | (d[7] & 0x7F) << 14 | (d[8] & 0x7F) << 7 | (d[9] & 0x7F);
  final footer = (d[5] & 0x10) != 0 ? 10 : 0;
  final total = 10 + size + footer;
  if (total > d.length) _bad('etiqueta ID3 más grande que el archivo');
  return total;
}

/// Cuadros MP3 contiguos desde el principio (tras ID3v2) hasta el final, o
/// hasta una etiqueta ID3v1/APE final si [allowTrailingTags].
List<(int, _Mp3Frame)> _mp3Frames(Uint8List d, {required bool allowTrailingTags}) {
  var p = _id3v2Size(d);
  final frames = <(int, _Mp3Frame)>[];
  while (p < d.length) {
    final f = _mp3FrameAt(d, p);
    if (f == null || p + f.length > d.length) {
      if (frames.isEmpty) _bad('no es un MP3 (sin cuadros de audio)');
      if (allowTrailingTags) break;
      _bad('MP3 con datos que no son audio al final');
    }
    frames.add((p, f));
    p += f.length;
  }
  if (frames.isEmpty) _bad('MP3 sin cuadros');
  return frames;
}

// ───────────────────────────── API ─────────────────────────────

/// Reconoce y mide un audio. Con [strict] (lo que llega en un paquete) el
/// archivo tiene que ser canónico: sin etiquetas ni basura al final.
SpaceAudioInfo inspectAudio(Uint8List d, {bool strict = true}) {
  if (_at(d, 0, _oggS)) {
    final pages = readOggPages(d);
    final codec = oggCodec(d, pages);
    return SpaceAudioInfo(codec, _oggSamplesToMs(d, pages, codec, _lastGranule(pages)));
  }
  if (_at(d, 0, ascii.encode('ID3')) || (d.length > 1 && d[0] == 0xFF && (d[1] & 0xE0) == 0xE0)) {
    if (strict && _id3v2Size(d) > 0) _bad('MP3 con etiqueta ID3');
    final frames = _mp3Frames(d, allowTrailingTags: !strict);
    var ms = 0.0;
    for (final (_, f) in frames) {
      ms += f.samples * 1000 / f.rate;
    }
    return SpaceAudioInfo(SpaceAudioCodec.mp3, ms.round());
  }
  _bad('no es Ogg ni MP3');
}

/// MP3 sin ID3v2, ID3v1 ni basura: solo los cuadros, recortado a [maxMs].
Uint8List cleanMp3(Uint8List d, {int? maxMs}) {
  final frames = _mp3Frames(d, allowTrailingTags: true);
  final out = BytesBuilder(copy: false);
  var ms = 0.0;
  for (final (o, f) in frames) {
    final next = ms + f.samples * 1000 / f.rate;
    if (maxMs != null && next > maxMs) break;
    out.add(Uint8List.sublistView(d, o, o + f.length));
    ms = next;
  }
  if (out.isEmpty) _bad('el MP3 queda vacío al recortarlo');
  return out.toBytes();
}

/// Ogg recortado a [maxMs] en límite de página (la última queda marcada como
/// final), y en Opus con las etiquetas (artista, título...) vaciadas.
Uint8List cleanOgg(Uint8List d, {int? maxMs}) {
  final pages = readOggPages(d);
  final codec = oggCodec(d, pages);
  final out = BytesBuilder(copy: false);
  var lastKept = -1;
  final kept = <Uint8List>[];
  for (var i = 0; i < pages.length; i++) {
    final p = pages[i];
    final isHeader = i < 2;
    if (!isHeader && maxMs != null && p.granule >= 0 && _oggSamplesToMs(d, pages, codec, p.granule) > maxMs) {
      break;
    }
    var bytes = Uint8List.fromList(Uint8List.sublistView(d, p.offset, p.offset + p.length));
    if (codec == SpaceAudioCodec.opus && i == 1) bytes = _emptyOpusTags(bytes, p) ?? bytes;
    kept.add(bytes);
    lastKept = i;
  }
  if (lastKept < 2) _bad('el Ogg queda sin audio al recortarlo');
  // La última página conservada cierra el flujo.
  final last = kept.last;
  last[5] = last[5] | 0x04;
  for (final page in kept) {
    page.setRange(22, 26, [0, 0, 0, 0]);
    final crc = oggCrc(page);
    ByteData.sublistView(page).setUint32(22, crc, Endian.little);
    out.add(page);
  }
  return out.toBytes();
}

/// Página con un único paquete OpusTags: se cambia por uno sin comentarios.
Uint8List? _emptyOpusTags(Uint8List page, OggPage info) {
  final body = info.bodyOffset - info.offset;
  if (!_at(page, body, _opusTags)) return null;
  // Solo si la página tiene exactamente ese paquete.
  final lacing = info.segments;
  if (lacing.isEmpty || lacing.last == 255) return null;
  var packets = 0;
  for (final s in lacing) {
    if (s < 255) packets++;
  }
  if (packets != 1) return null;
  final vendor = ascii.encode('Nudge');
  final packet = BytesBuilder()
    ..add(_opusTags)
    ..add(_u32le(vendor.length))
    ..add(vendor)
    ..add(_u32le(0));
  final p = packet.toBytes();
  final segs = <int>[for (var n = p.length; n >= 0; n -= 255) n >= 255 ? 255 : n];
  final out = BytesBuilder()
    ..add(Uint8List.sublistView(page, 0, 26))
    ..addByte(segs.length)
    ..add(segs)
    ..add(p);
  return out.toBytes();
}

List<int> _u32le(int v) => [v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF];

import 'dart:convert';
// Solo el descompresor: nada de red ni de disco (lo vigila el escáner de pruebas).
import 'dart:io' show ZLibDecoder;
import 'dart:typed_data';

import 'space_exception.dart';

/// Una entrada del directorio central de un zip.
class SafeZipEntry {
  final String name;
  final int method;
  final int flags;
  final int compressedSize;
  final int declaredSize;
  final int crc;
  final int dataOffset;

  const SafeZipEntry({
    required this.name,
    required this.method,
    required this.flags,
    required this.compressedSize,
    required this.declaredSize,
    required this.crc,
    required this.dataOffset,
  });

  bool get isDirectory => name.endsWith('/');
}

/// Lector de zip en memoria, desconfiado por diseño:
/// - solo "stored" (0) y "deflate" (8), sin cifrado ni zip64;
/// - cada entrada tiene que caber en el archivo y no pisar a otra;
/// - el nombre de la cabecera local tiene que ser el del directorio central;
/// - al extraer se cuenta lo que sale MIENTRAS se infla y se corta en cuanto
///   pasa del tamaño declarado: la cabecera nunca es la única defensa.
class SafeZip {
  final Uint8List _bytes;
  final List<SafeZipEntry> entries;

  SafeZip._(this._bytes, this.entries);

  static Never _bad(String why) => throw SpacePackageException(SpaceRejectReason.badZip, why);

  static SafeZip open(Uint8List bytes, {required int maxEntries}) {
    final data = ByteData.sublistView(bytes);
    int u16(int o) => data.getUint16(o, Endian.little);
    int u32(int o) => data.getUint32(o, Endian.little);

    if (bytes.length < 22) _bad('No es un zip');
    // Fin del directorio central: tiene que cerrar el archivo exactamente.
    var eocd = -1;
    final lowest = bytes.length - 22 - 0xFFFF;
    for (var i = bytes.length - 22; i >= 0 && i >= lowest; i--) {
      if (u32(i) == 0x06054b50 && i + 22 + u16(i + 20) == bytes.length) {
        eocd = i;
        break;
      }
    }
    if (eocd < 0) _bad('No se encontró el directorio del zip');
    if (u16(eocd + 4) != 0 || u16(eocd + 6) != 0) _bad('Zip en varias partes');
    final count = u16(eocd + 10);
    if (count != u16(eocd + 8)) _bad('Zip en varias partes');
    if (count == 0xFFFF || u32(eocd + 16) == 0xFFFFFFFF) _bad('Zip64 no admitido');
    if (count > maxEntries) {
      throw SpacePackageException(
        SpaceRejectReason.tooManyEntries,
        'El paquete tiene $count archivos (máximo $maxEntries)',
      );
    }
    final cdSize = u32(eocd + 12);
    final cdOffset = u32(eocd + 16);
    if (cdOffset + cdSize > eocd) _bad('Directorio fuera del archivo');

    final entries = <SafeZipEntry>[];
    final spans = <List<int>>[];
    var p = cdOffset;
    for (var n = 0; n < count; n++) {
      if (p + 46 > cdOffset + cdSize || u32(p) != 0x02014b50) _bad('Directorio dañado');
      final flags = u16(p + 8);
      final method = u16(p + 10);
      final crc = u32(p + 16);
      final csize = u32(p + 20);
      final usize = u32(p + 24);
      final nameLen = u16(p + 28);
      final extraLen = u16(p + 30);
      final commentLen = u16(p + 32);
      final local = u32(p + 42);
      final end = p + 46 + nameLen + extraLen + commentLen;
      if (end > cdOffset + cdSize) _bad('Directorio dañado');
      final nameBytes = Uint8List.sublistView(bytes, p + 46, p + 46 + nameLen);
      final String name;
      try {
        name = utf8.decode(nameBytes);
      } on FormatException {
        throw const SpacePackageException(SpaceRejectReason.invalidPath, 'Nombre de archivo con bytes inválidos');
      }
      if ((flags & 0x0001) != 0 || (flags & 0x0040) != 0) _bad('Zip cifrado');
      if (method != 0 && method != 8) _bad('Método de compresión $method no admitido');
      if (method == 0 && csize != usize) _bad('Tamaños incoherentes');

      // Cabecera local: mismo nombre y método; los datos dentro del archivo.
      if (local + 30 > cdOffset || u32(local) != 0x04034b50) _bad('Cabecera local dañada');
      if (u16(local + 8) != method) _bad('Cabecera local incoherente');
      final lNameLen = u16(local + 26);
      final lExtraLen = u16(local + 28);
      if (lNameLen != nameLen) _bad('Cabecera local incoherente');
      final lName = Uint8List.sublistView(bytes, local + 30, local + 30 + lNameLen);
      for (var i = 0; i < nameLen; i++) {
        if (lName[i] != nameBytes[i]) _bad('Cabecera local incoherente');
      }
      final dataOffset = local + 30 + lNameLen + lExtraLen;
      if (dataOffset + csize > cdOffset) _bad('Datos fuera del archivo');
      spans.add([local, dataOffset + csize]);
      entries.add(
        SafeZipEntry(
          name: name,
          method: method,
          flags: flags,
          compressedSize: csize,
          declaredSize: usize,
          crc: crc,
          dataOffset: dataOffset,
        ),
      );
      p = end;
    }
    if (p != cdOffset + cdSize) _bad('Directorio dañado');
    // Entradas que se pisan: truco clásico de las bombas "superpuestas".
    spans.sort((a, b) => a[0].compareTo(b[0]));
    for (var i = 1; i < spans.length; i++) {
      if (spans[i][0] < spans[i - 1][1]) _bad('Entradas superpuestas');
    }
    return SafeZip._(bytes, entries);
  }

  /// Extrae [e] sin dejar que salga más de [maxBytes] ni más de lo declarado.
  Uint8List extract(SafeZipEntry e, {required int maxBytes}) {
    if (e.declaredSize > maxBytes) {
      throw SpacePackageException(
        SpaceRejectReason.fileTooLarge,
        '${e.name} pesa ${e.declaredSize} bytes (máximo $maxBytes)',
      );
    }
    final limit = e.declaredSize;
    final raw = Uint8List.sublistView(_bytes, e.dataOffset, e.dataOffset + e.compressedSize);
    final Uint8List out;
    if (e.method == 0) {
      out = Uint8List.fromList(raw);
    } else {
      final sink = _LimitedSink(limit);
      try {
        final input = ZLibDecoder(raw: true).startChunkedConversion(sink);
        // Trozos pequeños: lo máximo que puede salir de golpe queda acotado.
        const step = 512;
        for (var i = 0; i < raw.length; i += step) {
          input.add(Uint8List.sublistView(raw, i, i + step > raw.length ? raw.length : i + step));
        }
        input.close();
      } on _Overflow {
        throw SpacePackageException(
          SpaceRejectReason.zipBomb,
          '${e.name} se descomprime en más de lo que declara ($limit bytes)',
          bytesInflated: sink.count,
        );
      } catch (_) {
        _bad('${e.name}: datos comprimidos dañados');
      }
      out = sink.bytes();
    }
    if (out.length != e.declaredSize) _bad('${e.name}: el tamaño real no coincide con el declarado');
    if (_crc32(out) != e.crc) _bad('${e.name}: CRC incorrecto');
    return out;
  }
}

class _Overflow implements Exception {}

class _LimitedSink implements Sink<List<int>> {
  final int limit;
  final _builder = BytesBuilder(copy: true);
  int count = 0;
  _LimitedSink(this.limit);

  @override
  void add(List<int> chunk) {
    count += chunk.length;
    if (count > limit) throw _Overflow();
    _builder.add(chunk);
  }

  @override
  void close() {}

  Uint8List bytes() => _builder.takeBytes();
}

final List<int> _crcTable = List<int>.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
  }
  return c;
});

int _crc32(Uint8List data) {
  var c = 0xFFFFFFFF;
  for (final b in data) {
    c = _crcTable[(c ^ b) & 0xFF] ^ (c >> 8);
  }
  return c ^ 0xFFFFFFFF;
}

/// Escribe un zip sin comprimir ("stored"): WebP, Opus y MP3 ya vienen
/// comprimidos, y así el lector no tiene nada que inflar. Nombres en el orden
/// dado, sin fechas (el paquete no revela cuándo se armó).
Uint8List writeStoredZip(List<(String, Uint8List)> files) {
  final out = BytesBuilder(copy: false);
  final central = BytesBuilder(copy: false);
  void u16(BytesBuilder b, int v) => b.add([v & 0xFF, (v >> 8) & 0xFF]);
  void u32(BytesBuilder b, int v) => b.add([v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF]);
  for (final (name, data) in files) {
    final n = utf8.encode(name);
    final crc = _crc32(data);
    final offset = out.length;
    u32(out, 0x04034b50);
    u16(out, 20); // versión necesaria
    u16(out, 0x0800); // nombres en UTF-8
    u16(out, 0); // stored
    u16(out, 0);
    u16(out, 0x21); // 1980-01-01
    u32(out, crc);
    u32(out, data.length);
    u32(out, data.length);
    u16(out, n.length);
    u16(out, 0);
    out.add(n);
    out.add(data);

    u32(central, 0x02014b50);
    u16(central, 20);
    u16(central, 20);
    u16(central, 0x0800);
    u16(central, 0);
    u16(central, 0);
    u16(central, 0x21);
    u32(central, crc);
    u32(central, data.length);
    u32(central, data.length);
    u16(central, n.length);
    u16(central, 0);
    u16(central, 0);
    u16(central, 0);
    u16(central, 0);
    u32(central, 0);
    u32(central, offset);
    central.add(n);
  }
  final cdOffset = out.length;
  final cd = central.toBytes();
  out.add(cd);
  u32(out, 0x06054b50);
  u16(out, 0);
  u16(out, 0);
  u16(out, files.length);
  u16(out, files.length);
  u32(out, cd.length);
  u32(out, cdOffset);
  u16(out, 0);
  return out.toBytes();
}

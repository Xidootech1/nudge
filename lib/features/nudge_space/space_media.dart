import 'dart:convert';
import 'dart:typed_data';

import 'space_exception.dart';
import 'space_limits.dart';

/// Formatos admitidos dentro de un paquete.
enum SpaceMediaFormat { png, gif, webp, oggOpus }

/// Para qué se usa un archivo del paquete.
enum SpaceAssetRole { background, sticker, audioLoop, nudgeSound }

extension SpaceAssetRoleInfo on SpaceAssetRole {
  bool get isImage => this == SpaceAssetRole.background || this == SpaceAssetRole.sticker;

  int get maxBytes => switch (this) {
    SpaceAssetRole.background => SpaceLimits.maxBackgroundBytes,
    SpaceAssetRole.sticker => SpaceLimits.maxStickerBytes,
    SpaceAssetRole.audioLoop => SpaceLimits.maxAudioLoopBytes,
    SpaceAssetRole.nudgeSound => SpaceLimits.maxNudgeSoundBytes,
  };
}

/// Lo que se sabe de un archivo leyendo solo su cabecera (sin decodificarlo).
class SpaceMediaInfo {
  final SpaceMediaFormat format;
  final int width;
  final int height;
  final int frames;
  const SpaceMediaInfo(this.format, {this.width = 0, this.height = 0, this.frames = 1});
}

const _imageExtensions = {'png': SpaceMediaFormat.png, 'gif': SpaceMediaFormat.gif, 'webp': SpaceMediaFormat.webp};
const _audioExtensions = {'ogg', 'opus'};

String _extension(String path) {
  final name = path.split('/').last;
  final dot = name.lastIndexOf('.');
  return dot <= 0 ? '' : name.substring(dot + 1).toLowerCase();
}

/// Comprueba que la extensión está en la lista blanca y sirve para [role].
/// Se llama antes de extraer nada.
void checkExtension(String path, SpaceAssetRole role) {
  final ext = _extension(path);
  final ok = role.isImage ? _imageExtensions.containsKey(ext) : _audioExtensions.contains(ext);
  if (!ok) {
    throw SpacePackageException(SpaceRejectReason.unsupportedType, '$path: tipo .$ext no admitido para ${role.name}');
  }
}

Never _magic(String path, String why) => throw SpacePackageException(SpaceRejectReason.badMagic, '$path: $why');

Never _tooBig(String path, String why) => throw SpacePackageException(SpaceRejectReason.resolution, '$path: $why');

/// Verifica los bytes reales contra la extensión y los límites de [role].
SpaceMediaInfo inspectMedia(String path, Uint8List data, SpaceAssetRole role) {
  checkExtension(path, role);
  final ext = _extension(path);
  if (!role.isImage) {
    _checkOggOpus(path, data);
    return const SpaceMediaInfo(SpaceMediaFormat.oggOpus);
  }
  final expected = _imageExtensions[ext]!;
  final info = switch (expected) {
    SpaceMediaFormat.png => _png(path, data),
    SpaceMediaFormat.gif => _gif(path, data),
    SpaceMediaFormat.webp => _webp(path, data),
    SpaceMediaFormat.oggOpus => throw StateError('inalcanzable'),
  };
  _checkDimensions(path, info, role);
  return info;
}

void _checkDimensions(String path, SpaceMediaInfo i, SpaceAssetRole role) {
  if (i.width <= 0 || i.height <= 0) _tooBig(path, 'dimensiones ${i.width} x ${i.height} inválidas');
  final long = i.width > i.height ? i.width : i.height;
  final short = i.width > i.height ? i.height : i.width;
  if (role == SpaceAssetRole.background) {
    if (long > SpaceLimits.maxBackgroundSide || short > SpaceLimits.maxBackgroundShortSide) {
      _tooBig(
        path,
        '${i.width} x ${i.height} px (máximo '
        '${SpaceLimits.maxBackgroundShortSide} x ${SpaceLimits.maxBackgroundSide})',
      );
    }
  } else if (long > SpaceLimits.maxStickerSide) {
    _tooBig(path, '${i.width} x ${i.height} px (máximo ${SpaceLimits.maxStickerSide} px por lado)');
  }
  if (i.frames < 1 || i.frames > SpaceLimits.maxGifFrames) {
    _tooBig(path, '${i.frames} cuadros (máximo ${SpaceLimits.maxGifFrames})');
  }
  if (i.width * i.height * i.frames > SpaceLimits.maxAnimationPixels) {
    _tooBig(path, 'demasiados píxeles en total (${i.width} x ${i.height} x ${i.frames})');
  }
}

bool _startsWith(Uint8List d, List<int> sig, [int at = 0]) {
  if (d.length < at + sig.length) return false;
  for (var i = 0; i < sig.length; i++) {
    if (d[at + i] != sig[i]) return false;
  }
  return true;
}

// PNG: firma, IHDR primero y, si es APNG, el número de cuadros de acTL.
SpaceMediaInfo _png(String path, Uint8List d) {
  if (!_startsWith(d, const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) || d.length < 33) {
    _magic(path, 'no es un PNG');
  }
  final b = ByteData.sublistView(d);
  if (b.getUint32(8) != 13 || !_startsWith(d, ascii.encode('IHDR'), 12)) _magic(path, 'PNG sin IHDR');
  final w = b.getUint32(16);
  final h = b.getUint32(20);
  var frames = 1;
  var p = 33;
  while (p + 12 <= d.length) {
    final len = b.getUint32(p);
    final type = String.fromCharCodes(d, p + 4, p + 8);
    if (type == 'IDAT' || type == 'IEND') break;
    if (type == 'acTL' && len >= 8 && p + 16 <= d.length) frames = b.getUint32(p + 8);
    if (len > d.length) break;
    p += 12 + len;
  }
  return SpaceMediaInfo(SpaceMediaFormat.png, width: w, height: h, frames: frames);
}

// GIF: se recorren los bloques para contar cuadros y medir cada uno.
SpaceMediaInfo _gif(String path, Uint8List d) {
  if (!(_startsWith(d, ascii.encode('GIF87a')) || _startsWith(d, ascii.encode('GIF89a'))) || d.length < 13) {
    _magic(path, 'no es un GIF');
  }
  int u16(int o) => d[o] | (d[o + 1] << 8);
  final w = u16(6);
  final h = u16(8);
  var p = 13;
  if ((d[10] & 0x80) != 0) p += 3 * (1 << ((d[10] & 0x07) + 1));
  var frames = 0;
  void skipSubBlocks() {
    while (true) {
      if (p >= d.length) _magic(path, 'GIF truncado');
      final size = d[p++];
      if (size == 0) return;
      p += size;
    }
  }

  while (true) {
    if (p >= d.length) _magic(path, 'GIF truncado');
    final block = d[p++];
    if (block == 0x3B) break;
    if (block == 0x21) {
      if (p >= d.length) _magic(path, 'GIF truncado');
      p++; // etiqueta
      skipSubBlocks();
    } else if (block == 0x2C) {
      if (p + 9 > d.length) _magic(path, 'GIF truncado');
      final x = u16(p), y = u16(p + 2), fw = u16(p + 4), fh = u16(p + 6);
      final packed = d[p + 8];
      p += 9;
      if (fw == 0 || fh == 0 || x + fw > w || y + fh > h) {
        _tooBig(path, 'cuadro de $fw x $fh px fuera del lienzo de $w x $h');
      }
      if ((packed & 0x80) != 0) p += 3 * (1 << ((packed & 0x07) + 1));
      p++; // tamaño mínimo de código LZW
      skipSubBlocks();
      frames++;
      if (frames > SpaceLimits.maxGifFrames) _tooBig(path, 'más de ${SpaceLimits.maxGifFrames} cuadros');
    } else {
      _magic(path, 'bloque GIF desconocido');
    }
  }
  if (frames == 0) _magic(path, 'GIF sin imágenes');
  return SpaceMediaInfo(SpaceMediaFormat.gif, width: w, height: h, frames: frames);
}

// WebP: RIFF....WEBP y luego VP8, VP8L o VP8X (con ANMF si es animado).
SpaceMediaInfo _webp(String path, Uint8List d) {
  if (!_startsWith(d, ascii.encode('RIFF')) || !_startsWith(d, ascii.encode('WEBP'), 8) || d.length < 30) {
    _magic(path, 'no es un WebP');
  }
  final b = ByteData.sublistView(d);
  if (b.getUint32(4, Endian.little) + 8 > d.length) _magic(path, 'WebP truncado');
  final chunk = String.fromCharCodes(d, 12, 16);
  int u24(int o) => d[o] | (d[o + 1] << 8) | (d[o + 2] << 16);
  switch (chunk) {
    case 'VP8 ':
      if (!_startsWith(d, const [0x9D, 0x01, 0x2A], 23)) _magic(path, 'VP8 sin código de inicio');
      return SpaceMediaInfo(
        SpaceMediaFormat.webp,
        width: b.getUint16(26, Endian.little) & 0x3FFF,
        height: b.getUint16(28, Endian.little) & 0x3FFF,
      );
    case 'VP8L':
      if (d[20] != 0x2F) _magic(path, 'VP8L sin firma');
      final bits = b.getUint32(21, Endian.little);
      return SpaceMediaInfo(SpaceMediaFormat.webp, width: (bits & 0x3FFF) + 1, height: ((bits >> 14) & 0x3FFF) + 1);
    case 'VP8X':
      final animated = (d[20] & 0x02) != 0;
      var frames = 1;
      if (animated) {
        frames = 0;
        var p = 12;
        while (p + 8 <= d.length) {
          final len = b.getUint32(p + 4, Endian.little);
          if (String.fromCharCodes(d, p, p + 4) == 'ANMF') frames++;
          p += 8 + len + (len & 1);
        }
      }
      return SpaceMediaInfo(SpaceMediaFormat.webp, width: u24(24) + 1, height: u24(27) + 1, frames: frames);
    default:
      _magic(path, 'WebP con bloque desconocido');
  }
}

// Ogg: primera página con BOS y el paquete OpusHead dentro.
void _checkOggOpus(String path, Uint8List d) {
  if (!_startsWith(d, ascii.encode('OggS')) || d.length < 28) _magic(path, 'no es un Ogg');
  if (d[4] != 0 || (d[5] & 0x02) == 0) _magic(path, 'Ogg sin página inicial');
  final segments = d[26];
  final start = 27 + segments;
  if (d.length < start + 19) _magic(path, 'Ogg truncado');
  if (!_startsWith(d, ascii.encode('OpusHead'), start)) _magic(path, 'el Ogg no es Opus');
  if ((d[start + 8] & 0xF0) != 0 || d[start + 9] == 0) _magic(path, 'cabecera Opus inválida');
}

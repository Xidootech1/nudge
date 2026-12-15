import 'dart:convert';
import 'dart:typed_data';

import 'space_audio.dart';
import 'space_exception.dart';
import 'space_limits.dart';

/// Formatos que se reconocen por sus bytes. JPEG y PNG solo se aceptan al
/// importar (se convierten a WebP); dentro de un paquete van WebP y GIF.
enum SpaceMediaFormat { png, jpeg, gif, webp, oggOpus, oggVorbis, mp3 }

/// Para qué se usa un archivo del paquete.
enum SpaceAssetRole { wallpaper, banner, sticker, nudgeSound, messageSound, profileMusic }

extension SpaceAssetRoleInfo on SpaceAssetRole {
  bool get isImage => this == SpaceAssetRole.wallpaper || this == SpaceAssetRole.banner || this == SpaceAssetRole.sticker;

  bool get isAlert => this == SpaceAssetRole.nudgeSound || this == SpaceAssetRole.messageSound;

  /// Peso máximo dentro del paquete E2EE.
  int get maxBytes => switch (this) {
        SpaceAssetRole.wallpaper => SpaceLimits.maxWallpaperBytes,
        SpaceAssetRole.banner => SpaceLimits.maxBannerBytes,
        SpaceAssetRole.sticker => SpaceLimits.maxStickerBytes,
        SpaceAssetRole.nudgeSound || SpaceAssetRole.messageSound => SpaceLimits.maxAlertSoundBytes,
        SpaceAssetRole.profileMusic => SpaceLimits.maxProfileMusicBytes,
      };

  /// Duración máxima dentro del paquete (solo audio).
  int get maxDurationMs => isAlert ? SpaceLimits.maxAlertSoundMs : SpaceLimits.maxProfileMusicShareMs;

  /// Extensiones admitidas dentro del paquete.
  Set<String> get extensions => switch (this) {
        SpaceAssetRole.wallpaper || SpaceAssetRole.banner => const {'webp'},
        SpaceAssetRole.sticker => const {'webp', 'gif'},
        _ => const {'ogg', 'opus', 'mp3'},
      };
}

/// Lo que se sabe de un archivo leyendo solo su cabecera (sin decodificarlo).
class SpaceMediaInfo {
  final SpaceMediaFormat format;
  final int width;
  final int height;
  final int frames;
  final int durationMs;
  const SpaceMediaInfo(this.format, {this.width = 0, this.height = 0, this.frames = 1, this.durationMs = 0});

  bool get isAnimated => frames > 1;
}

String extensionOf(String path) {
  final name = path.split('/').last;
  final dot = name.lastIndexOf('.');
  return dot <= 0 ? '' : name.substring(dot + 1).toLowerCase();
}

/// Comprueba que la extensión está en la lista blanca y sirve para [role].
/// Se llama antes de extraer nada.
void checkExtension(String path, SpaceAssetRole role) {
  final ext = extensionOf(path);
  if (!role.extensions.contains(ext)) {
    throw SpacePackageException(SpaceRejectReason.unsupportedType, '$path: tipo .$ext no admitido para ${role.name}');
  }
}

Never _magic(String path, String why) => throw SpacePackageException(SpaceRejectReason.badMagic, '$path: $why');

Never _tooBig(String path, String why) => throw SpacePackageException(SpaceRejectReason.resolution, '$path: $why');

/// Verifica los bytes reales de un archivo del paquete contra su extensión y
/// los límites de [role] (dimensiones, cuadros y duración).
SpaceMediaInfo inspectMedia(String path, Uint8List data, SpaceAssetRole role) {
  checkExtension(path, role);
  final ext = extensionOf(path);
  if (!role.isImage) {
    final info = _audio(path, data, ext, strict: true);
    if (info.durationMs > role.maxDurationMs + SpaceLimits.durationToleranceMs) {
      throw SpacePackageException(
        SpaceRejectReason.tooLong,
        '$path: dura ${info.durationMs} ms (máximo ${role.maxDurationMs})',
      );
    }
    return info;
  }
  final info = switch (ext) {
    'gif' => _gif(path, data),
    'webp' => _webp(path, data),
    _ => throw StateError('inalcanzable'),
  };
  // El importador nunca deja metadatos: si llegan, el paquete no es de Nudge.
  if (ext == 'webp' && webpMetadataChunks(data).isNotEmpty) {
    _magic(path, 'WebP con metadatos (EXIF, XMP o ICC)');
  }
  checkImageLimits(path, info, role);
  return info;
}

/// Reconoce una imagen que el usuario quiere importar (JPEG, PNG, WebP o GIF)
/// sin decodificarla, para no abrir un archivo hostil ni gigantesco.
SpaceMediaInfo sniffImportImage(String path, Uint8List d) {
  final SpaceMediaInfo info;
  if (_startsWith(d, const [0xFF, 0xD8, 0xFF])) {
    info = _jpeg(path, d);
  } else if (_startsWith(d, const [0x89, 0x50, 0x4E, 0x47])) {
    info = _png(path, d);
  } else if (_startsWith(d, ascii.encode('GIF8'))) {
    info = _gif(path, d);
  } else if (_startsWith(d, ascii.encode('RIFF'))) {
    info = _webp(path, d);
  } else {
    _magic(path, 'no es una imagen JPEG, PNG, WebP ni GIF');
  }
  if (info.width <= 0 || info.height <= 0) _tooBig(path, 'dimensiones inválidas');
  final long = info.width > info.height ? info.width : info.height;
  if (long > SpaceLimits.maxImportSide || info.width * info.height > SpaceLimits.maxImportPixels) {
    _tooBig(path, '${info.width} x ${info.height} px es demasiado grande para importar');
  }
  if (info.frames > SpaceLimits.maxGifFrames) _tooBig(path, 'más de ${SpaceLimits.maxGifFrames} cuadros');
  return info;
}

/// Reconoce un audio que el usuario quiere importar (admite etiquetas, que el
/// importador quita). Se juzga por el contenido: la extensión de salida la
/// pone el importador según el códec real.
SpaceMediaInfo sniffImportAudio(String path, Uint8List d) => _audio(path, d, null, strict: false);

SpaceMediaInfo _audio(String path, Uint8List d, String? ext, {required bool strict}) {
  final SpaceAudioInfo a;
  try {
    a = inspectAudio(d, strict: strict);
  } on SpaceAudioFormatException catch (e) {
    _magic(path, e.message);
  }
  final ok = switch (ext) {
    null => true,
    'opus' => a.codec == SpaceAudioCodec.opus,
    'ogg' => a.codec == SpaceAudioCodec.opus || a.codec == SpaceAudioCodec.vorbis,
    'mp3' => a.codec == SpaceAudioCodec.mp3,
    _ => false,
  };
  if (!ok) _magic(path, 'el contenido (${a.codec.name}) no corresponde a .$ext');
  final format = switch (a.codec) {
    SpaceAudioCodec.opus => SpaceMediaFormat.oggOpus,
    SpaceAudioCodec.vorbis => SpaceMediaFormat.oggVorbis,
    SpaceAudioCodec.mp3 => SpaceMediaFormat.mp3,
  };
  return SpaceMediaInfo(format, durationMs: a.durationMs);
}

void checkImageLimits(String path, SpaceMediaInfo i, SpaceAssetRole role) {
  if (i.width <= 0 || i.height <= 0) _tooBig(path, 'dimensiones ${i.width} x ${i.height} inválidas');
  final long = i.width > i.height ? i.width : i.height;
  final short = i.width > i.height ? i.height : i.width;
  if (role == SpaceAssetRole.wallpaper || role == SpaceAssetRole.banner) {
    final maxLong = role == SpaceAssetRole.wallpaper ? SpaceLimits.maxWallpaperSide : SpaceLimits.maxBannerSide;
    final maxShort =
        role == SpaceAssetRole.wallpaper ? SpaceLimits.maxWallpaperShortSide : SpaceLimits.maxBannerShortSide;
    if (long > maxLong || short > maxShort) {
      _tooBig(path, '${i.width} x ${i.height} px (máximo $maxShort x $maxLong)');
    }
    if (i.frames != 1) _tooBig(path, 'el fondo y la portada no pueden ser animados');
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

// JPEG: se busca el primer SOF (cabecera de cuadro) para leer las medidas.
SpaceMediaInfo _jpeg(String path, Uint8List d) {
  final b = ByteData.sublistView(d);
  var p = 2;
  while (p + 4 <= d.length) {
    if (d[p] != 0xFF) _magic(path, 'JPEG dañado');
    final marker = d[p + 1];
    if (marker == 0xD8 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7) || marker == 0xFF) {
      p += marker == 0xFF ? 1 : 2;
      continue;
    }
    final len = b.getUint16(p + 2);
    if (len < 2 || p + 2 + len > d.length) _magic(path, 'JPEG truncado');
    final isSof = marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC;
    if (isSof) {
      if (len < 7) _magic(path, 'JPEG con cabecera corta');
      return SpaceMediaInfo(SpaceMediaFormat.jpeg, height: b.getUint16(p + 5), width: b.getUint16(p + 7));
    }
    if (marker == 0xDA) break; // empieza la imagen sin haber visto un SOF
    p += 2 + len;
  }
  _magic(path, 'JPEG sin cabecera de imagen');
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

/// Bloques de metadatos de un WebP (EXIF, XMP, perfil ICC). El importador
/// nunca los deja; las pruebas lo comprueban con esto.
Set<String> webpMetadataChunks(Uint8List d) {
  final found = <String>{};
  if (!_startsWith(d, ascii.encode('RIFF')) || !_startsWith(d, ascii.encode('WEBP'), 8)) return found;
  final b = ByteData.sublistView(d);
  var p = 12;
  while (p + 8 <= d.length) {
    final id = String.fromCharCodes(d, p, p + 4);
    if (id == 'EXIF' || id == 'XMP ' || id == 'ICCP') found.add(id);
    final len = b.getUint32(p + 4, Endian.little);
    p += 8 + len + (len & 1);
  }
  return found;
}

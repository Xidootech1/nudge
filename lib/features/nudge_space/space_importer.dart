import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../../core/font_registry.dart';
import 'space_audio.dart';
import 'space_exception.dart';
import 'space_limits.dart';
import 'space_media.dart';

/// Imagen importada: una copia local para mi teléfono y otra, más liviana,
/// para el paquete que viaja cifrado. Las dos son WebP hechas desde los
/// píxeles: no llevan EXIF, GPS, XMP, ICC ni miniaturas del original.
/// [width] y [height] son los de la copia que se comparte (si no cabía en su
/// límite se achicó más que la local).
class ImportedImage {
  final Uint8List local;
  final Uint8List e2ee;
  final int width;
  final int height;
  final int frames;
  const ImportedImage(this.local, this.e2ee, this.width, this.height, this.frames);
}

/// Audio importado, sin etiquetas (ID3, comentarios Vorbis/Opus vaciados).
/// [e2ee] es lo que puede viajar en el paquete; [extension] es la que le toca.
class ImportedAudio {
  final Uint8List local;
  final Uint8List e2ee;
  final int localMs;
  final int e2eeMs;
  final String extension;
  const ImportedAudio(this.local, this.e2ee, this.localMs, this.e2eeMs, this.extension);
}

/// Importador local del Estudio: todo en memoria, sin red ni disco.
///
/// Las funciones `...Sync` son puras (las usan las pruebas); las asíncronas
/// las corren en otro isolate para no congelar la pantalla. Lo que sale de
/// aquí ya pasó [inspectMedia]: el paquete que se arme con ello es válido.
class SpaceImporter {
  SpaceImporter._();

  static Future<ImportedImage> importImage(String name, Uint8List bytes, SpaceAssetRole role) =>
      Isolate.run(() => importImageSync(name, bytes, role));

  static Future<ImportedAudio> importAudio(String name, Uint8List bytes, SpaceAssetRole role) =>
      Isolate.run(() => importAudioSync(name, bytes, role));

  // ---------------------------------------------------------------- imágenes

  static ImportedImage importImageSync(String name, Uint8List bytes, SpaceAssetRole role) {
    if (!role.isImage) {
      throw SpacePackageException(SpaceRejectReason.unsupportedType, '$name: ${role.name} no es una imagen');
    }
    if (bytes.length > SpaceLimits.maxImportImageBytes) {
      throw SpacePackageException(SpaceRejectReason.fileTooLarge, '$name pesa demasiado para importarlo');
    }
    final info = sniffImportImage(name, bytes);
    final animated = role == SpaceAssetRole.sticker && info.isAnimated;
    if (animated && info.frames > SpaceLimits.maxGifFrames) {
      throw SpacePackageException(
        SpaceRejectReason.resolution,
        '$name tiene ${info.frames} cuadros (máximo ${SpaceLimits.maxGifFrames})',
      );
    }

    // Antes de decodificar: un GIF chico en bytes puede ocupar gigas en memoria.
    if (info.width * info.height * (animated ? info.frames : 1) > SpaceLimits.maxImportPixels) {
      throw SpacePackageException(SpaceRejectReason.resolution, '$name: demasiados píxeles para importar');
    }
    img.Image? decoded;
    try {
      decoded = animated ? img.decodeImage(bytes) : img.decodeImage(bytes, frame: 0);
    } catch (_) {
      decoded = null;
    }
    if (decoded == null) {
      throw SpacePackageException(SpaceRejectReason.badMagic, '$name no se pudo leer como imagen');
    }
    if (info.format == SpaceMediaFormat.jpeg) decoded = img.bakeOrientation(decoded);

    final (w, h) = _fit(decoded.width, decoded.height, role);
    final clean = _fresh(decoded, w, h, animated: animated);
    if (animated && w * h * clean.numFrames > SpaceLimits.maxAnimationPixels) {
      throw SpacePackageException(SpaceRejectReason.resolution, '$name: animación demasiado grande');
    }

    final localMax = role == SpaceAssetRole.sticker ? SpaceLimits.maxStickerLocalBytes : SpaceLimits.maxWallpaperLocalBytes;
    final (local, _) = _encodeUnder(clean, localMax, name, startQuality: 90);
    final (e2ee, shared) = _encodeUnder(clean, role.maxBytes, name, startQuality: 80);
    // Lo que va a viajar se revisa igual que lo que llega.
    inspectMedia('$name.webp', e2ee, role);
    return ImportedImage(local, e2ee, shared.width, shared.height, shared.numFrames);
  }

  /// Medidas de salida: sin agrandar, dentro del límite de la función.
  static (int, int) _fit(int w, int h, SpaceAssetRole role) {
    final double scale;
    if (role == SpaceAssetRole.sticker) {
      final long = w > h ? w : h;
      scale = long > SpaceLimits.maxStickerSide ? SpaceLimits.maxStickerSide / long : 1.0;
    } else {
      final long = w > h ? w : h;
      final short = w > h ? h : w;
      final maxLong = role == SpaceAssetRole.banner ? SpaceLimits.maxBannerSide : SpaceLimits.maxWallpaperSide;
      final maxShort = role == SpaceAssetRole.banner ? SpaceLimits.maxBannerShortSide : SpaceLimits.maxWallpaperShortSide;
      final s1 = long > maxLong ? maxLong / long : 1.0;
      final s2 = short > maxShort ? maxShort / short : 1.0;
      scale = s1 < s2 ? s1 : s2;
    }
    if (scale >= 1.0) return (w, h);
    int r(int v) => (v * scale).floor().clamp(1, 1 << 30);
    return (r(w), r(h));
  }

  /// Imagen nueva hecha solo con los píxeles RGBA: nada de metadatos.
  static img.Image _fresh(img.Image src, int w, int h, {required bool animated}) {
    img.Image frameOf(img.Image f) {
      final sized = (f.width == w && f.height == h)
          ? f
          : img.copyResize(f, width: w, height: h, interpolation: img.Interpolation.average);
      final rgba = sized.convert(format: img.Format.uint8, numChannels: 4, alpha: 255);
      final px = Uint8List.fromList(rgba.getBytes(order: img.ChannelOrder.rgba));
      return img.Image.fromBytes(width: w, height: h, bytes: px.buffer, numChannels: 4);
    }

    final frames = animated ? src.frames : [src.frames.first];
    final out = frameOf(frames.first);
    if (animated) {
      out.frameDuration = frames.first.frameDuration;
      out.loopCount = src.loopCount;
      for (final f in frames.skip(1)) {
        final copy = frameOf(f);
        copy.frameDuration = f.frameDuration;
        out.addFrame(copy);
      }
    }
    return out;
  }

  /// WebP con pérdida bajando la calidad (y luego el tamaño) hasta caber.
  static (Uint8List, img.Image) _encodeUnder(img.Image image, int maxBytes, String name, {required int startQuality}) {
    var current = image;
    for (var shrink = 0; shrink < 4; shrink++) {
      for (var q = startQuality; q >= 30; q -= 10) {
        final out = img.encodeWebP(current, lossless: false, quality: q, exact: false);
        if (out.length <= maxBytes) return (out, current);
      }
      final w = (current.width * 0.8).floor();
      final h = (current.height * 0.8).floor();
      if (w < 16 || h < 16) break;
      current = _fresh(current, w, h, animated: current.numFrames > 1);
    }
    throw SpacePackageException(
      SpaceRejectReason.fileTooLarge,
      '$name no cabe en ${maxBytes ~/ 1024} KB ni bajando la calidad',
    );
  }

  // ------------------------------------------------------------------ audio

  static ImportedAudio importAudioSync(String name, Uint8List bytes, SpaceAssetRole role) {
    if (role.isImage) {
      throw SpacePackageException(SpaceRejectReason.unsupportedType, '$name: ${role.name} no es audio');
    }
    final isMusic = role == SpaceAssetRole.profileMusic;
    final inputMax = isMusic ? SpaceLimits.maxProfileMusicLocalBytes : SpaceLimits.maxAlertSoundBytes;
    if (bytes.length > inputMax) {
      throw SpacePackageException(
        SpaceRejectReason.fileTooLarge,
        '$name pesa ${bytes.length ~/ 1024} KB (máximo ${inputMax ~/ 1024} KB)',
      );
    }
    final info = sniffImportAudio(name, bytes);
    final isMp3 = info.format == SpaceMediaFormat.mp3;
    final ext = switch (info.format) {
      SpaceMediaFormat.mp3 => 'mp3',
      SpaceMediaFormat.oggOpus => 'opus',
      _ => 'ogg',
    };

    if (!isMusic && info.durationMs > SpaceLimits.maxAlertSoundMs + SpaceLimits.durationToleranceMs) {
      throw SpacePackageException(
        SpaceRejectReason.tooLong,
        '$name dura ${info.durationMs} ms (máximo ${SpaceLimits.maxAlertSoundMs} ms)',
      );
    }

    Uint8List clean(int? maxMs) {
      try {
        return isMp3 ? cleanMp3(bytes, maxMs: maxMs) : cleanOgg(bytes, maxMs: maxMs);
      } on SpaceAudioFormatException catch (e) {
        throw SpacePackageException(SpaceRejectReason.badMagic, '$name: ${e.message}');
      }
    }

    final local = clean(null);
    final share = isMusic ? clean(SpaceLimits.maxProfileMusicShareMs) : local;
    if (share.length > role.maxBytes) {
      throw SpacePackageException(
        SpaceRejectReason.fileTooLarge,
        '$name: la parte que se comparte pesa ${share.length ~/ 1024} KB (máximo ${role.maxBytes ~/ 1024} KB). '
        'Usa un audio con menos calidad.',
      );
    }
    final localInfo = inspectAudio(local);
    final shareInfo = inspectMedia('$name.$ext', share, role);
    return ImportedAudio(local, share, localInfo.durationMs, shareInfo.durationMs, ext);
  }

  // ---------------------------------------------------------------- fuentes

  /// Fuentes propias: solo se validan y se quedan en el teléfono. Nunca
  /// viajan en un paquete (el contacto ve la fuente local equivalente).
  static Uint8List checkFont(String name, Uint8List bytes) {
    try {
      NudgeFontRegistry.validateFontBytes(bytes);
    } on FontValidationException catch (e) {
      final reason = bytes.length > SpaceLimits.maxCustomFontBytes
          ? SpaceRejectReason.fileTooLarge
          : SpaceRejectReason.badMagic;
      throw SpacePackageException(reason, '$name: ${e.message}');
    }
    return bytes;
  }
}

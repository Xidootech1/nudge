import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

/// Limpia las fotos antes de enviarlas.
///
/// Una foto de cámara trae datos ocultos: ubicación GPS, fecha y hora, modelo
/// del teléfono, número de serie de la lente, una miniatura (que puede mostrar
/// la foto antes de recortarla) y perfiles XMP/ICC. Borrar etiquetas una por
/// una deja huecos, así que aquí se hace lo seguro: se decodifica a píxeles y
/// se codifica un JPEG nuevo que solo contiene esos píxeles.
class PhotoService {
  PhotoService._();

  /// Lado más largo del resultado: buena calidad en pantalla sin pesar de más.
  static const maxSide = 2048;
  static const jpegQuality = 82;

  /// Devuelve un JPEG nuevo sin metadatos. Usa el decodificador del sistema,
  /// que entiende HEIC y aplica la rotación que guardó la cámara antes de que
  /// esa información se descarte.
  static Future<Uint8List> sanitize(Uint8List original) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(original);
    final codec = await ui.instantiateImageCodecWithSize(buffer, getTargetSize: (w, h) {
      // Solo una medida: así se conserva la proporción pase lo que pase.
      if (w >= h && w > maxSide) return ui.TargetImageSize(width: maxSide);
      if (h > w && h > maxSide) return ui.TargetImageSize(height: maxSide);
      return const ui.TargetImageSize();
    });
    final frame = await codec.getNextFrame();
    final image = frame.image;
    try {
      final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (rgba == null) throw const FormatException('No se pudo leer la foto');
      return await compute(_encodeJpeg, _RawPixels(image.width, image.height, rgba.buffer.asUint8List()));
    } finally {
      image.dispose();
      codec.dispose();
    }
  }
}

class _RawPixels {
  const _RawPixels(this.width, this.height, this.rgba);
  final int width;
  final int height;
  final Uint8List rgba;
}

Uint8List _encodeJpeg(_RawPixels p) {
  final pixels = img.Image.fromBytes(
    width: p.width,
    height: p.height,
    bytes: p.rgba.buffer,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
  // Las zonas transparentes (capturas PNG) quedan blancas, no negras.
  final flat = img.Image(width: p.width, height: p.height)..clear(img.ColorRgb8(255, 255, 255));
  img.compositeImage(flat, pixels);
  return img.encodeJpg(flat, quality: PhotoService.jpegQuality);
}

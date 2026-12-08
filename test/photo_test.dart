import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:nudge/services/photo_service.dart';

bool _contains(Uint8List haystack, List<int> needle) {
  outer:
  for (var i = 0; i <= haystack.length - needle.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) continue outer;
    }
    return true;
  }
  return false;
}

void main() {
  testWidgets('la foto enviada no lleva GPS, modelo ni EXIF, y se reduce', (tester) async {
    // Foto de "cámara" con metadatos privados.
    final photo = img.Image(width: 3000, height: 1500)..clear(img.ColorRgb8(30, 120, 200));
    photo.exif.imageIfd['Model'] = 'Telefono-Secreto-XYZ';
    photo.exif.imageIfd['Make'] = 'MarcaPrivada';
    photo.exif.gpsIfd['GPSLatitudeRef'] = 'N';
    photo.exif.gpsIfd['GPSLatitude'] = [32, 31, 0];
    final original = img.encodeJpg(photo, quality: 90);
    expect(_contains(original, ascii.encode('Telefono-Secreto-XYZ')), isTrue,
        reason: 'la prueba debe partir de una foto con metadatos');

    final clean = (await tester.runAsync(() => PhotoService.sanitize(original)))!;

    expect(_contains(clean, ascii.encode('Telefono-Secreto-XYZ')), isFalse);
    expect(_contains(clean, ascii.encode('MarcaPrivada')), isFalse);
    expect(_contains(clean, ascii.encode('Exif')), isFalse);
    final decoded = img.decodeJpg(clean)!;
    expect(decoded.width, PhotoService.maxSide);
    expect(decoded.height, PhotoService.maxSide ~/ 2);
    expect(decoded.exif.isEmpty, isTrue);
  });

  testWidgets('se respeta la rotación que guardó la cámara antes de borrarla', (tester) async {
    // Sensor horizontal, teléfono vertical: la cámara guarda "girar 90°".
    final photo = img.Image(width: 300, height: 100)..clear(img.ColorRgb8(200, 50, 50));
    photo.exif.imageIfd.orientation = 6;
    final original = img.encodeJpg(photo);

    final clean = (await tester.runAsync(() => PhotoService.sanitize(original)))!;
    final decoded = img.decodeJpg(clean)!;
    expect(decoded.width, 100);
    expect(decoded.height, 300);
  });
}

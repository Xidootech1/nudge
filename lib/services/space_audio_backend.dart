import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';

import '../features/nudge_space/space_audio_player.dart';

/// Motor de audio real de Nudge Space (audioplayers, licencia MIT).
///
/// Solo recibe bytes que ya están en memoria (`BytesSource`; en Android es un
/// `MediaDataSource`, sin archivos temporales ni servidor local). No existe
/// forma de pasarle una dirección: ver la regla 1 del plan (cero fugas de IP).
/// Vive fuera de `lib/features/nudge_space/` porque ese módulo no puede
/// importar plugins de audio (lo vigila el escáner de las pruebas).
class AudioplayersSpaceBackend implements SpaceAudioBackend {
  AudioplayersSpaceBackend() : _player = AudioPlayer();

  final AudioPlayer _player;
  Uint8List? _loaded;
  bool _loop = false;

  @override
  Future<void> play(Uint8List bytes, {bool loop = true}) async {
    if (!identical(bytes, _loaded)) {
      await _player.stop();
      await _player.setSource(BytesSource(bytes, mimeType: _mimeOf(bytes)));
      _loaded = bytes;
    }
    if (loop != _loop) {
      await _player.setReleaseMode(loop ? ReleaseMode.loop : ReleaseMode.stop);
      _loop = loop;
    }
    await _player.resume();
  }

  @override
  Future<void> pause() => _player.pause();

  @override
  void dispose() {
    _player.dispose();
  }

  /// Ya pasó el validador: solo puede ser Ogg (Opus/Vorbis) o MP3.
  static String _mimeOf(Uint8List b) =>
      b.length >= 4 && b[0] == 0x4F && b[1] == 0x67 && b[2] == 0x67 && b[3] == 0x53 ? 'audio/ogg' : 'audio/mpeg';
}

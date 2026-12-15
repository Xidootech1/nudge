import 'dart:typed_data';

import 'package:flutter/material.dart';

/// Motor de audio. Recibe solo bytes que ya están en memoria: no hay forma de
/// pasarle una dirección. El real es `AudioplayersSpaceBackend`
/// (lib/services/space_audio_backend.dart); [SilentAudioBackend] no suena y
/// es el de las pruebas.
abstract class SpaceAudioBackend {
  Future<void> play(Uint8List bytes, {bool loop = true});
  Future<void> pause();
  void dispose();
}

class SilentAudioBackend implements SpaceAudioBackend {
  const SilentAudioBackend();
  @override
  Future<void> play(Uint8List bytes, {bool loop = true}) async {}
  @override
  Future<void> pause() async {}
  @override
  void dispose() {}
}

/// Estado del reproductor del perfil. Empieza en pausa y no tiene autoplay.
class SpaceAudioController extends ChangeNotifier {
  final SpaceAudioBackend backend;
  SpaceAudioController({this.backend = const SilentAudioBackend()});

  Uint8List? _bytes;
  bool _playing = false;
  bool get isPlaying => _playing;

  /// Carga un audio nuevo. Siempre lo deja en pausa.
  void load(Uint8List bytes) {
    _bytes = bytes;
    stop();
  }

  void play() {
    final bytes = _bytes;
    if (bytes == null || _playing) return;
    _playing = true;
    backend.play(bytes);
    notifyListeners();
  }

  void stop() {
    final was = _playing;
    _playing = false;
    backend.pause();
    if (was) notifyListeners();
  }

  void toggle() => _playing ? stop() : play();

  @override
  void dispose() {
    _playing = false;
    backend.dispose();
    super.dispose();
  }
}

/// Mini reproductor del perfil. Arranca en pausa siempre, se detiene al
/// desmontarse y cuando la app pasa a segundo plano.
class SpaceAudioPlayer extends StatefulWidget {
  final SpaceAudioController? controller;
  final Uint8List bytes;
  final String? title;

  /// Motor para el controlador propio (si no se pasa [controller]).
  final SpaceAudioBackend Function()? backendFactory;
  const SpaceAudioPlayer({super.key, this.controller, required this.bytes, this.title, this.backendFactory});

  @override
  State<SpaceAudioPlayer> createState() => SpaceAudioPlayerState();
}

class SpaceAudioPlayerState extends State<SpaceAudioPlayer> with WidgetsBindingObserver {
  late final SpaceAudioController controller = widget.controller ??
      SpaceAudioController(backend: widget.backendFactory?.call() ?? const SilentAudioBackend());
  bool get _owned => widget.controller == null;

  @override
  void initState() {
    super.initState();
    controller.load(widget.bytes); // deja isPlaying en false
    controller.addListener(_changed);
    WidgetsBinding.instance.addObserver(this);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(SpaceAudioPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.bytes, widget.bytes)) controller.load(widget.bytes);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) controller.stop();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    controller.removeListener(_changed);
    controller.stop();
    if (_owned) controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final playing = controller.isPlaying;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: playing ? 'Pausa' : 'Reproducir',
          icon: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
          onPressed: controller.toggle,
        ),
        if (widget.title != null) Flexible(child: Text(widget.title!, overflow: TextOverflow.ellipsis)),
      ],
    );
  }
}

import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';

/// Cámara dentro de Nudge: la foto nunca pasa por la app de cámara ni por la
/// galería. El archivo temporal que crea el plugin se borra al leerlo.
/// Devuelve los bytes de la foto (todavía con metadatos; se limpian al enviar).
class CameraScreen extends StatefulWidget {
  const CameraScreen({super.key});

  @override
  State<CameraScreen> createState() => _CameraScreenState();
}

class _CameraScreenState extends State<CameraScreen> with WidgetsBindingObserver {
  List<CameraDescription> _cameras = const [];
  int _index = 0;
  CameraController? _controller;
  String? _error;
  bool _taking = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _start();
  }

  Future<void> _start() async {
    try {
      _cameras = await availableCameras();
      if (_cameras.isEmpty) {
        setState(() => _error = 'Este dispositivo no tiene cámara.');
        return;
      }
      await _open(_cameras[_index]);
    } on CameraException catch (e) {
      setState(() => _error = e.code == 'CameraAccessDenied'
          ? 'Nudge necesita permiso de cámara. Actívalo en Ajustes > Aplicaciones > Nudge.'
          : 'No se pudo abrir la cámara.');
    }
  }

  Future<void> _open(CameraDescription camera) async {
    final old = _controller;
    _controller = null;
    if (mounted) setState(() {});
    await old?.dispose();
    final controller = CameraController(camera, ResolutionPreset.veryHigh, enableAudio: false);
    await controller.initialize();
    if (!mounted) {
      await controller.dispose();
      return;
    }
    setState(() => _controller = controller);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    if (state == AppLifecycleState.inactive) {
      _controller = null;
      controller.dispose();
    } else if (state == AppLifecycleState.resumed && _cameras.isNotEmpty) {
      _open(_cameras[_index]);
    }
  }

  Future<void> _switch() async {
    if (_cameras.length < 2) return;
    _index = (_index + 1) % _cameras.length;
    await _open(_cameras[_index]);
  }

  Future<void> _take() async {
    final controller = _controller;
    if (controller == null || _taking) return;
    setState(() => _taking = true);
    try {
      final shot = await controller.takePicture();
      final file = File(shot.path);
      final bytes = await file.readAsBytes();
      await file.delete();
      if (mounted) Navigator.pop(context, bytes);
    } catch (_) {
      if (mounted) {
        setState(() => _taking = false);
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('No se pudo tomar la foto.')));
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          children: [
            Center(
              child: _error != null
                  ? Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(_error!,
                          textAlign: TextAlign.center, style: const TextStyle(color: Colors.white)),
                    )
                  : controller == null
                      ? const CircularProgressIndicator()
                      : CameraPreview(controller),
            ),
            Positioned(
              top: 8,
              left: 8,
              child: IconButton(
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close_rounded, color: Colors.white),
                tooltip: 'Cancelar',
              ),
            ),
            if (_error == null)
              Positioned(
                bottom: 24,
                left: 0,
                right: 0,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    const SizedBox(width: 48),
                    GestureDetector(
                      onTap: _take,
                      child: Container(
                        width: 72,
                        height: 72,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 4),
                          color: _taking ? Colors.white54 : Colors.white24,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: _cameras.length > 1 ? _switch : null,
                      icon: const Icon(Icons.cameraswitch_rounded, color: Colors.white),
                      tooltip: 'Cambiar cámara',
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

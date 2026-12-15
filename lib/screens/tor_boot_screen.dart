import 'package:flutter/material.dart';

import '../core/appearance_controller.dart';
import '../core/theme.dart';
import '../main.dart' show startNudge;
import '../services/tor_connection.dart';
import 'connection_screen.dart';

/// Lo primero que se ve en modo protegido: Tor arranca antes de que la app
/// abra cualquier conexión.
class TorBootApp extends StatelessWidget {
  const TorBootApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Nudge',
        debugShowCheckedModeBanner: false,
        themeMode: AppearanceController.instance.themeMode,
        theme: AppearanceController.instance.themeData,
        darkTheme: AppearanceController.instance.themeData,
        home: const _TorBootScreen(),
      );
}

class _TorBootScreen extends StatefulWidget {
  const _TorBootScreen();

  @override
  State<_TorBootScreen> createState() => _TorBootScreenState();
}

class _TorBootScreenState extends State<_TorBootScreen> {
  int _progress = 0;
  String? _error;

  @override
  void initState() {
    super.initState();
    _connect();
  }

  Future<void> _connect({bool fresh = false}) async {
    setState(() {
      _error = null;
      _progress = 0;
    });
    try {
      await TorConnection.instance.connect(
        fresh: fresh,
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
      );
      await startNudge();
    } catch (e) {
      if (mounted) setState(() => _error = e is TorException ? e.message : 'No se pudo conectar: $e');
    }
  }

  Future<void> _useNormal() async {
    await TorConnection.instance.save(TorMode.off);
    await TorConnection.instance.restartApp();
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Icon(Icons.vpn_lock_rounded, size: 56, color: Theme.of(context).colorScheme.onSurfaceVariant),
              const SizedBox(height: 18),
              Text(
                'NUDGE // MODO PROTEGIDO',
                textAlign: TextAlign.center,
                style: TextStyle(fontFamily: NudgeTheme.mono, fontSize: 12, letterSpacing: 1.5),
              ),
              const SizedBox(height: 24),
              if (error == null) ...[
                Text('Conectando por Tor… $_progress%', textAlign: TextAlign.center),
                const SizedBox(height: 12),
                LinearProgressIndicator(value: _progress == 0 ? null : _progress / 100),
                const SizedBox(height: 16),
                Text(
                  'Tu IP queda oculta para Supabase, para nosotros y para quien vigile tu red. '
                  'Puede tardar uno o dos minutos.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ] else ...[
                Text(error, textAlign: TextAlign.center),
                const SizedBox(height: 20),
                FilledButton(onPressed: () => _connect(fresh: true), child: const Text('Reintentar')),
                const SizedBox(height: 8),
                OutlinedButton(
                  onPressed: () => ConnectionScreen.open(context),
                  child: const Text('Probar otros puentes'),
                ),
                TextButton(onPressed: _useNormal, child: const Text('Usar conexión normal')),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

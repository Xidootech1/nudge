import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'core/theme.dart';
import 'screens/contacts_screen.dart';
import 'screens/login_screen.dart';
import 'services/chat_service.dart';
import 'services/notification_service.dart';
import 'services/push_service.dart';
import 'services/tor_connection.dart';
import 'screens/tor_boot_screen.dart';
import 'screens/lock_screen.dart';
import 'services/app_lock_service.dart';
import 'services/two_factor_service.dart';
import 'screens/two_factor_screen.dart';

import 'package:firebase_messaging/firebase_messaging.dart';

import 'features/nudge_space/secure_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  PushService.instance.attachMainIsolate();

  // Modo protegido: primero Tor, y solo después cualquier conexión. Sin
  // Firebase: el aviso push lo entrega Google y vería la IP real.
  if (await TorConnection.instance.mode() != TorMode.off) {
    runApp(const TorBootApp());
    return;
  }

  // Avisos con la app cerrada (solo si se compiló con los datos de Firebase).
  if (await initFirebaseIfConfigured()) {
    FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
  }
  await startNudge();
}

/// Conecta con Supabase y abre la app. En modo protegido se llama cuando Tor
/// ya está listo, y entonces todo (consultas, archivos y Realtime) va por él.
Future<void> startNudge() async {
  final tor = TorConnection.instance.isActive;
  await Supabase.initialize(
    url: const String.fromEnvironment('SUPABASE_URL'),
    anonKey: const String.fromEnvironment('SUPABASE_ANON_KEY'),
    realtimeClientOptions: tor ? const RealtimeClientOptions(transport: torWebSocket) : const RealtimeClientOptions(),
  );

  await NotificationService.instance.init();
  await AppLockService.instance.init();
  runApp(const NudgeApp());
}

class NudgeApp extends StatefulWidget {
  const NudgeApp({super.key});

  @override
  State<NudgeApp> createState() => _NudgeAppState();
}

class _NudgeAppState extends State<NudgeApp> with WidgetsBindingObserver {
  ThemeMode _themeMode = ThemeMode.dark;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      AppLockService.instance.onPaused();
    } else if (state == AppLifecycleState.resumed) {
      AppLockService.instance.onResumed();
    }
    if (Supabase.instance.client.auth.currentSession == null) return;
    if (TwoFactorService.instance.needsCode) return;
    if (state == AppLifecycleState.resumed) {
      ChatService.instance.startListening();
    } else if (state == AppLifecycleState.paused) {
      ChatService.instance.pauseForegroundSync();
    }
  }

  void _toggleTheme() {
    setState(() {
      _themeMode = _themeMode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    });
  }

  @override
  Widget build(BuildContext context) {
    final hasSession = Supabase.instance.client.auth.currentSession != null;
    // Sesión abierta con contraseña pero sin el código de 2FA todavía.
    final needsCode = hasSession && TwoFactorService.instance.needsCode;

    return MaterialApp(
      title: 'Nudge',
      debugShowCheckedModeBanner: false,
      themeMode: _themeMode,
      theme: NudgeTheme.light,
      darkTheme: NudgeTheme.dark,
      // El candado va encima de todo, también de los diálogos abiertos.
      builder: (context, child) => ListenableBuilder(
        listenable: AppLockService.instance,
        // SecureBaseTheme guarda el tema de la app para las pantallas de
        // seguridad (ver SecureTheme): ningún tema de contacto las alcanza.
        builder: (context, _) => SecureBaseTheme(
          data: Theme.of(context),
          child: Stack(
            children: [
              ?child,
              if (AppLockService.instance.isLocked)
                Positioned.fill(
                  child: Overlay(initialEntries: [OverlayEntry(builder: (_) => const LockScreen())]),
                ),
            ],
          ),
        ),
      ),
      home: needsCode
          ? TwoFactorScreen(onVerified: () => setState(() {}), onSignOut: () => setState(() {}))
          : hasSession
          ? ContactsScreen(onToggleTheme: _toggleTheme)
          : LoginScreen(onToggleTheme: _toggleTheme),
    );
  }
}

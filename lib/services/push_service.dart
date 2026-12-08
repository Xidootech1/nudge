import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/widgets.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'chat_service.dart';
import 'notification_service.dart';

/// Datos públicos del proyecto de Firebase, leídos al compilar con
/// `--dart-define` (no son secretos, pero así no quedan en el repositorio).
class FirebaseConfig {
  static const apiKey = String.fromEnvironment('FIREBASE_API_KEY');
  static const appId = String.fromEnvironment('FIREBASE_APP_ID');
  static const senderId = String.fromEnvironment('FIREBASE_SENDER_ID');
  static const projectId = String.fromEnvironment('FIREBASE_PROJECT_ID');

  static bool get isConfigured =>
      apiKey.isNotEmpty && appId.isNotEmpty && senderId.isNotEmpty && projectId.isNotEmpty;

  static FirebaseOptions get options => const FirebaseOptions(
        apiKey: apiKey,
        appId: appId,
        messagingSenderId: senderId,
        projectId: projectId,
      );
}

/// Inicializa Firebase si la app se compiló con sus datos. Sin ellos, Nudge
/// funciona igual pero sin avisos con la app cerrada.
Future<bool> initFirebaseIfConfigured() async {
  if (!FirebaseConfig.isConfigured) return false;
  if (Firebase.apps.isEmpty) {
    await Firebase.initializeApp(options: FirebaseConfig.options);
  }
  return true;
}

// Regla 5 de CLAUDE.md: nunca dos descifrados de Signal a la vez. El aviso
// push corre en otro isolate, así que solo uno procesa el buzón:
// - si la app sigue viva (minimizada), el aviso le pide a ella que sincronice;
// - si estaba cerrada, lo hace el isolate del aviso, y la app al abrirse
//   espera a que termine.
const _mainPortName = 'nudge_main_sync';
const _bgBusyName = 'nudge_bg_busy';

/// Pide a la app viva que sincronice. Devuelve false si no contesta.
Future<bool> _askMainIsolateToSync() async {
  final main = IsolateNameServer.lookupPortByName(_mainPortName);
  if (main == null) return false;
  final reply = ReceivePort();
  try {
    main.send(reply.sendPort);
    await reply.first.timeout(const Duration(seconds: 2));
    return true;
  } on TimeoutException {
    // Registro viejo de una app que ya se cerró.
    IsolateNameServer.removePortNameMapping(_mainPortName);
    return false;
  } finally {
    reply.close();
  }
}

/// Corre en un isolate aparte cuando llega un aviso con la app minimizada o
/// cerrada (Android da unos 20 segundos). El aviso no trae nada del mensaje:
/// el sobre se descarga de Supabase, se descifra en el teléfono y se muestra
/// la notificación con el nombre y el texto.
@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  if (message.data['type'] != 'sync') return;

  WidgetsFlutterBinding.ensureInitialized();
  if (await _askMainIsolateToSync()) return;

  final busy = ReceivePort();
  IsolateNameServer.removePortNameMapping(_bgBusyName);
  IsolateNameServer.registerPortWithName(busy.sendPort, _bgBusyName);
  try {
    await _syncInBackground();
  } finally {
    IsolateNameServer.removePortNameMapping(_bgBusyName);
    busy.close();
  }
}

Future<void> _syncInBackground() async {
  await initFirebaseIfConfigured();
  await NotificationService.instance.init(requestPermission: false);

  try {
    await Supabase.initialize(
      url: const String.fromEnvironment('SUPABASE_URL'),
      anonKey: const String.fromEnvironment('SUPABASE_ANON_KEY'),
    );
  } catch (_) {
    // Ya estaba inicializado en este isolate.
  }

  final client = Supabase.instance.client;
  final user = client.auth.currentUser;
  if (user == null) return; // sesión cerrada: no se avisa de nada

  try {
    await ChatService.instance
        .syncPendingMessages()
        .timeout(const Duration(seconds: 18));

    // Si quedó algo sin procesar (sin red, error), al menos un aviso genérico.
    final left = await client
        .from('pending_messages')
        .select('id')
        .eq('recipient_id', user.id)
        .limit(1);
    if (left.isNotEmpty) await NotificationService.instance.showGenericWake();
  } catch (e) {
    debugPrint('Push en segundo plano: $e');
    await NotificationService.instance.showGenericWake();
  }
}

// firebase_messaging 17 marca getToken/onTokenRefresh/deleteToken como
// obsoletos en favor de la nueva API de "direct send" por FID. El token
// clásico sigue siendo el destino que acepta FCM HTTP v1, así que se usa ese.
// ignore_for_file: deprecated_member_use

/// Registra el token FCM de este teléfono en Supabase.
class PushService {
  PushService._();
  static final PushService instance = PushService._();

  ReceivePort? _mainPort;

  /// Llamar una vez en main(): deja que el aviso push le pida a la app viva
  /// que sincronice, en vez de descifrar en paralelo.
  void attachMainIsolate() {
    if (_mainPort != null) return;
    final port = ReceivePort();
    IsolateNameServer.removePortNameMapping(_mainPortName);
    IsolateNameServer.registerPortWithName(port.sendPort, _mainPortName);
    port.listen((msg) {
      if (msg is SendPort) msg.send(true);
      ChatService.instance.syncPendingMessages();
    });
    _mainPort = port;
  }

  /// La app recién abierta espera (máximo 20 s) a que termine un aviso que
  /// se estaba procesando con la app cerrada.
  Future<void> waitForBackgroundWork() async {
    for (var i = 0; i < 40; i++) {
      if (IsolateNameServer.lookupPortByName(_bgBusyName) == null) return;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
  }

  StreamSubscription<String>? _refreshSub;
  StreamSubscription<RemoteMessage>? _foregroundSub;

  SupabaseClient get _db => Supabase.instance.client;
  bool get _enabled => FirebaseConfig.isConfigured && Firebase.apps.isNotEmpty;

  /// Llamar con la sesión iniciada. El permiso de notificaciones ya lo pide
  /// NotificationService.init().
  Future<void> register() async {
    if (!_enabled) return;
    try {
      final fcm = FirebaseMessaging.instance;
      final token = await fcm.getToken();
      if (token != null) await _save(token);
      _refreshSub ??= fcm.onTokenRefresh.listen(_save);

      // Con la app abierta, Realtime ya trae el sobre; esto es un refuerzo.
      _foregroundSub ??= FirebaseMessaging.onMessage.listen((m) {
        if (m.data['type'] == 'sync') ChatService.instance.syncPendingMessages();
      });
    } catch (e) {
      debugPrint('No se pudo registrar el push: $e');
    }
  }

  Future<void> _save(String token) => _db.rpc('register_device_token', params: {
        'p_token': token,
        'p_platform': Platform.isIOS ? 'ios' : 'android',
      });

  /// Llamar ANTES de cerrar sesión, mientras la sesión sigue válida.
  Future<void> unregister() async {
    if (!_enabled) return;
    try {
      final fcm = FirebaseMessaging.instance;
      final token = await fcm.getToken();
      if (token != null) await _db.from('device_tokens').delete().eq('token', token);
      await fcm.deleteToken();
    } catch (e) {
      debugPrint('No se pudo borrar el token de push: $e');
    }
    await _refreshSub?.cancel();
    await _foregroundSub?.cancel();
    _refreshSub = null;
    _foregroundSub = null;
  }
}

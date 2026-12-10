import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:vibration/vibration.dart';

import 'app_lock_service.dart';

class NotificationService {
  NotificationService._();
  static final NotificationService instance = NotificationService._();

  final _plugin = FlutterLocalNotificationsPlugin();
  bool _initialized = false;

  /// En segundo plano no hay pantalla para pedir permiso: [requestPermission] = false.
  Future<void> init({bool requestPermission = true}) async {
    if (_initialized) return;

    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
    const initSettings = InitializationSettings(android: androidInit);

    await _plugin.initialize(settings: initSettings);

    if (requestPermission) {
      final androidImpl = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      await androidImpl?.requestNotificationsPermission();
    }

    _initialized = true;
  }

  /// Notifica si la app está minimizada O si el usuario está fuera del chat del remitente.
  Future<void> notifyIncoming({
    required String senderName,
    required String body,
    required bool isNudge,
    required bool isInsideActiveChat,
  }) async {
    final isAppResumed =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

    // Si ya estás viendo ese chat abierto en pantalla, no dupliques alerta
    if (isAppResumed && isInsideActiveChat) return;

    await init(requestPermission: false);

    const androidDetails = AndroidNotificationDetails(
      'nudge_messages_channel',
      'Mensajes y Nudges',
      channelDescription: 'Alertas cifradas de Nudge',
      importance: Importance.max,
      priority: Priority.high,
      enableVibration: true,
    );

    // Con "ocultar contenido" la notificación no dice quién ni qué.
    final hide = (await AppLockService.readSettings()).hidePreviews;

    await _plugin.show(
      id: DateTime.now().millisecondsSinceEpoch.remainder(100000),
      title: hide ? 'Nudge' : (isNudge ? '⚡ ¡Nudge de $senderName!' : senderName),
      body: hide ? (isNudge ? 'Recibiste un zumbido' : 'Mensaje nuevo') : body,
      notificationDetails: const NotificationDetails(android: androidDetails),
    );

    if (isNudge && isAppResumed && await Vibration.hasVibrator()) {
      Vibration.vibrate(pattern: [0, 90, 50, 140, 50, 200]);
    }
  }

  /// Aviso de seguridad (p. ej. inicio de sesión en un dispositivo nuevo).
  Future<void> showSecurityAlert(String title, String body) async {
    await init(requestPermission: false);
    const androidDetails = AndroidNotificationDetails(
      'nudge_security_channel',
      'Seguridad de la cuenta',
      channelDescription: 'Inicios de sesión en dispositivos nuevos',
      importance: Importance.max,
      priority: Priority.high,
    );
    await _plugin.show(
      id: 1,
      title: title,
      body: body,
      notificationDetails: const NotificationDetails(android: androidDetails),
    );
  }

  /// Aviso genérico cuando un mensaje llegó pero no se pudo descifrar en
  /// segundo plano. Se procesa al abrir la app.
  Future<void> showGenericWake() async {
    await init(requestPermission: false);
    const androidDetails = AndroidNotificationDetails(
      'nudge_messages_channel',
      'Mensajes y Nudges',
      channelDescription: 'Alertas cifradas de Nudge',
      importance: Importance.max,
      priority: Priority.high,
    );
    await _plugin.show(
      id: 0, // siempre el mismo: no se apilan
      title: 'Nudge',
      body: 'Tienes mensajes nuevos',
      notificationDetails: const NotificationDetails(android: androidDetails),
    );
  }
}

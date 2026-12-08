import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:vibration/vibration.dart';

class NotificationService {
  NotificationService._();
  static final NotificationService instance = NotificationService._();

  final _plugin = FlutterLocalNotificationsPlugin();
  bool _initialized = false;

  Future<void> init() async {
    if (_initialized) return;

    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
    const initSettings = InitializationSettings(android: androidInit);

    await _plugin.initialize(settings: initSettings);

    final androidImpl = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    await androidImpl?.requestNotificationsPermission();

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

    await init();

    const androidDetails = AndroidNotificationDetails(
      'nudge_messages_channel',
      'Mensajes y Nudges',
      channelDescription: 'Alertas cifradas de Nudge',
      importance: Importance.max,
      priority: Priority.high,
      enableVibration: true,
    );

    await _plugin.show(
      id: DateTime.now().millisecondsSinceEpoch.remainder(100000),
      title: isNudge ? '⚡ ¡Nudge de $senderName!' : senderName,
      body: body,
      notificationDetails: const NotificationDetails(android: androidDetails),
    );

    if (isNudge && isAppResumed && ((await Vibration.hasVibrator()) ?? false)) {
      Vibration.vibrate(pattern: [0, 90, 50, 140, 50, 200]);
    }
  }
}
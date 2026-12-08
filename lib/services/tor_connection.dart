import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' show ClientException;
import 'package:socks5_proxy/socks_client.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthRetryableFetchException;
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// Cómo se conecta Nudge a internet.
enum TorMode {
  /// Conexión normal (más rápida; tu IP la ven Supabase y tu proveedor).
  off,

  /// Tor sin puentes: oculta tu IP donde Tor no está bloqueado.
  direct,

  /// Tor por Snowflake: el tráfico parece una videollamada. Funciona en la
  /// mayoría de los países que bloquean Tor.
  snowflake,

  /// Tor con puentes que pega el usuario (obfs4, WebTunnel…), conseguidos por
  /// ejemplo en https://bridges.torproject.org o el bot de Telegram.
  custom,
}

/// Modo protegido: Nudge habla con Supabase solo a través de Tor, así ni
/// Supabase, ni nosotros, ni la red local ven la IP del usuario. Tor corre
/// dentro de la app (tor-android + IPtProxy, ver TorBridge.kt).
class TorConnection {
  TorConnection._();
  static final TorConnection instance = TorConnection._();

  static const _channel = MethodChannel('nudge/tor');
  static const _modeKey = 'nudge_tor_mode';
  static const _bridgesKey = 'nudge_tor_bridges';
  final _storage = const FlutterSecureStorage();

  /// Puerto SOCKS local de Tor cuando ya está conectado.
  int? socksPort;

  bool get isActive => socksPort != null;

  Future<TorMode> mode() async {
    final raw = await _storage.read(key: _modeKey);
    return TorMode.values.firstWhere((m) => m.name == raw, orElse: () => TorMode.off);
  }

  Future<List<String>> customBridges() async {
    final raw = await _storage.read(key: _bridgesKey);
    return raw == null ? const [] : parseBridges(raw);
  }

  Future<void> save(TorMode mode, {String? bridgesText}) async {
    await _storage.write(key: _modeKey, value: mode.name);
    if (bridgesText != null) {
      await _storage.write(key: _bridgesKey, value: parseBridges(bridgesText).join('\n'));
    }
  }

  /// Una línea por puente; acepta el prefijo "Bridge " que traen algunas fuentes.
  static List<String> parseBridges(String text) => [
        for (final line in text.split(RegExp(r'[\r\n]+')))
          if (line.trim().isNotEmpty) line.trim().replaceFirst(RegExp(r'^[Bb]ridge\s+'), ''),
      ];

  /// Arranca Tor, espera a que pueda llevar tráfico y desde ese momento
  /// manda por Tor todo lo que la app abra con dart:io (Supabase, Realtime,
  /// archivos). [onProgress] va de 0 a 100. [fresh] reinicia Tor desde cero
  /// (botón Reintentar).
  Future<int> connect({
    void Function(int progress)? onProgress,
    bool fresh = false,
    Duration timeout = const Duration(minutes: 3),
  }) async {
    final m = await mode();
    await _channel.invokeMethod<void>('start', {
      'mode': m.name,
      'bridges': m == TorMode.custom ? await customBridges() : const <String>[],
      'fresh': fresh,
    });
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final status = await _channel.invokeMapMethod<String, Object?>('status') ?? const {};
      final progress = (status['progress'] as int?) ?? 0;
      final port = (status['socksPort'] as int?) ?? 0;
      final error = status['error'] as String?;
      onProgress?.call(progress);
      if (port > 0) {
        HttpOverrides.global = TorHttpOverrides(port);
        return socksPort = port;
      }
      if (error != null) throw TorException(error);
      await Future<void>.delayed(const Duration(milliseconds: 700));
    }
    throw const TorException('Tor tardó demasiado en conectarse.');
  }

  /// Cambiar de modo exige reiniciar: todas las conexiones se crean al abrir.
  Future<void> restartApp() => _channel.invokeMethod<void>('restartApp');
}

/// Hace que todo HttpClient de dart:io (también el de los WebSocket de
/// Realtime) salga por el SOCKS de Tor. El nombre del servidor viaja dentro de
/// Tor y lo resuelve el nodo de salida: no hay consultas DNS locales que
/// delaten a qué se conecta el teléfono. El certificado TLS se valida igual
/// que sin Tor.
class TorHttpOverrides extends HttpOverrides {
  TorHttpOverrides(this.port);
  final int port;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context)
      ..connectionTimeout = const Duration(seconds: 60);
    SocksTCPClient.assignToHttpClient(client, [ProxySettings(InternetAddress.loopbackIPv4, port)]);
    return client;
  }
}

/// Conexión de Realtime por Tor. Se le da su propio HttpClient: el que
/// dart:io usa por defecto para los WebSocket es uno compartido que pudo
/// crearse antes de activar Tor.
WebSocketChannel torWebSocket(String url, Map<String, String> headers) =>
    IOWebSocketChannel.connect(Uri.parse(url), headers: headers, customClient: HttpClient());

/// ¿El error es de red (servidor inalcanzable, bloqueado) y no de la cuenta?
bool isNetworkError(Object e) =>
    e is SocketException ||
    e is HandshakeException ||
    e is TimeoutException ||
    e is ClientException ||
    e is AuthRetryableFetchException;

class TorException implements Exception {
  const TorException(this.message);
  final String message;
  @override
  String toString() => message;
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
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

  @visibleForTesting
  static Directory? debugDir;

  /// El modo se guarda en un archivo propio de la app y se espera a que
  /// llegue al disco: la app se reinicia justo después de guardar, y
  /// flutter_secure_storage escribe en diferido (se perdía el cambio).
  Future<File> _file() async =>
      File('${(debugDir ?? await getApplicationSupportDirectory()).path}/nudge_connection.json');

  Future<Map<String, Object?>> _read() async {
    try {
      final f = await _file();
      if (!await f.exists()) return const {};
      return (jsonDecode(await f.readAsString()) as Map).cast<String, Object?>();
    } catch (_) {
      // Existe pero está dañado: mejor abrir protegido que mostrar la IP.
      // La pantalla de Tor deja volver a lo normal.
      return const {'mode': 'snowflake'};
    }
  }

  /// Puerto SOCKS local de Tor cuando ya está conectado.
  int? socksPort;

  bool get isActive => socksPort != null;

  Future<TorMode> mode() async {
    final raw = (await _read())['mode'];
    return TorMode.values.firstWhere((m) => m.name == raw, orElse: () => TorMode.off);
  }

  Future<List<String>> customBridges() async =>
      ((await _read())['bridges'] as List?)?.cast<String>() ?? const [];

  /// Guarda y no vuelve hasta que el archivo está en disco (se escribe en uno
  /// temporal y se renombra, así nunca queda a medias).
  Future<void> save(TorMode mode, {String? bridgesText}) async {
    final f = await _file();
    final data = {
      'mode': mode.name,
      'bridges': bridgesText != null ? parseBridges(bridgesText) : await customBridges(),
    };
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode(data), flush: true);
    await tmp.rename(f.path);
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
/// El puerto va explícito: sin él, wss:// llega a Tor como puerto 0 y lo rechaza.
WebSocketChannel torWebSocket(String url, Map<String, String> headers) {
  var uri = Uri.parse(url);
  if (!uri.hasPort || uri.port == 0) uri = uri.replace(port: uri.isScheme('wss') ? 443 : 80);
  return IOWebSocketChannel.connect(uri, headers: headers, customClient: HttpClient());
}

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

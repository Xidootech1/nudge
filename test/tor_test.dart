import 'dart:async';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter_test/flutter_test.dart';
import 'package:nudge/services/tor_connection.dart';

/// Servidor SOCKS5 mínimo que anota a qué destino le piden ir y responde
/// "conexión rechazada": basta para ver qué sale del teléfono hacia Tor.
class _FakeTor {
  late final ServerSocket server;
  final requests = <String>[];

  Future<void> start() async {
    server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((socket) {
      final buf = BytesBuilder();
      var greeted = false;
      socket.listen((data) {
        buf.add(data);
        final b = buf.toBytes();
        if (!greeted) {
          if (b.length < 2 || b.length < 2 + b[1]) return;
          greeted = true;
          buf.clear();
          buf.add(b.sublist(2 + b[1]));
          socket.add([5, 0]); // sin contraseña
          return;
        }
        if (b.length < 5) return;
        final atyp = b[3];
        if (atyp == 3) {
          final len = b[4];
          if (b.length < 5 + len + 2) return;
          final port = (b[5 + len] << 8) | b[6 + len];
          requests.add('name:${String.fromCharCodes(b.sublist(5, 5 + len))}:$port');
        } else {
          requests.add('ip:${b.sublist(4, atyp == 1 ? 8 : 20).join('.')}');
        }
        socket.add([5, 5, 0, 1, 0, 0, 0, 0, 0, 0]); // rechazada
        socket.destroy();
      }, onError: (_) {});
    });
  }
}

void main() {
  late _FakeTor tor;
  setUp(() async {
    tor = _FakeTor();
    await tor.start();
  });
  tearDown(() => tor.server.close());

  test('las consultas HTTP van por Tor con el nombre, sin DNS local', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      final client = HttpClient();
      await expectLater(
        client.getUrl(Uri.parse('https://nudge-prueba.supabase.co/rest/v1/')),
        throwsA(anything),
      );
      client.close(force: true);
    }, TorHttpOverrides(tor.server.port));
    expect(tor.requests, ['name:nudge-prueba.supabase.co:443']);
  });

  test('Realtime (WebSocket) también va por Tor', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      final channel = torWebSocket(
        'wss://nudge-prueba.supabase.co/realtime/v1/websocket',
        const {},
      );
      await expectLater(channel.ready, throwsA(anything));
    }, TorHttpOverrides(tor.server.port));
    expect(tor.requests, ['name:nudge-prueba.supabase.co:443']);
  });

  test('puentes pegados: una línea por puente, sin el prefijo "Bridge"', () {
    expect(
      TorConnection.parseBridges(
        'Bridge obfs4 1.2.3.4:443 ABC cert=x iat-mode=0\r\n\n  webtunnel [2001:db8::1]:443 DEF url=https://a.b/c  \n',
      ),
      [
        'obfs4 1.2.3.4:443 ABC cert=x iat-mode=0',
        'webtunnel [2001:db8::1]:443 DEF url=https://a.b/c',
      ],
    );
  });

  test('el modo elegido queda en disco antes de reiniciar', () async {
    final dir = await Directory.systemTemp.createTemp('nudge_tor');
    TorConnection.debugDir = dir;
    addTearDown(() {
      TorConnection.debugDir = null;
      dir.deleteSync(recursive: true);
    });
    final tor = TorConnection.instance;
    expect(await tor.mode(), TorMode.off);

    await tor.save(TorMode.custom, bridgesText: 'Bridge obfs4 1.2.3.4:443 ABC cert=x');
    expect(await tor.mode(), TorMode.custom);
    expect(await tor.customBridges(), ['obfs4 1.2.3.4:443 ABC cert=x']);

    // Volver a lo normal no borra los puentes guardados.
    await tor.save(TorMode.off);
    expect(await tor.mode(), TorMode.off);
    expect(await tor.customBridges(), ['obfs4 1.2.3.4:443 ABC cert=x']);
    expect(File('${dir.path}/nudge_connection.json.tmp').existsSync(), isFalse);

    // Un archivo dañado no debe abrir la app sin Tor.
    File('${dir.path}/nudge_connection.json').writeAsStringSync('{roto');
    expect(await tor.mode(), TorMode.snowflake);
  });

  test('los errores de red se distinguen de los de la cuenta', () {
    expect(isNetworkError(const SocketException('sin red')), isTrue);
    expect(isNetworkError(TimeoutException('lento')), isTrue);
    expect(isNetworkError(StateError('otra cosa')), isFalse);
  });
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:libsignal/libsignal.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'signal/signal_store.dart';

/// Esta sesión se cerró desde otro dispositivo de la cuenta.
class DeviceRemovedException implements Exception {
  const DeviceRemovedException();
  @override
  String toString() => 'Esta sesión se cerró desde otro dispositivo.';
}

/// Un dispositivo nuevo aún no puede hacer cambios de seguridad.
class DeviceNotTrustedException implements Exception {
  const DeviceNotTrustedException(this.until);
  final DateTime until;
  @override
  String toString() => 'Este dispositivo es nuevo: podrá hacer cambios de seguridad después de 24 horas.';
}

class DeviceInfo {
  final int deviceId;
  final String name;
  final String? platform;
  final DateTime createdAt;
  final DateTime trustedAt;
  final DateTime lastSeenOn;
  final bool isThis;

  const DeviceInfo({
    required this.deviceId,
    required this.name,
    required this.platform,
    required this.createdAt,
    required this.trustedAt,
    required this.lastSeenOn,
    required this.isThis,
  });

  bool get isTrusted => !trustedAt.isAfter(DateTime.now());
}

/// Registro de este dispositivo en la cuenta (varios dispositivos a la vez).
///
/// Cada dispositivo guarda un secreto aleatorio en el llavero del sistema; el
/// servidor solo guarda su hash. Con él, volver a iniciar sesión en el mismo
/// teléfono conserva su número de dispositivo, su llave Signal y su confianza.
class DeviceService {
  DeviceService._();
  static final DeviceService instance = DeviceService._();

  final _storage = const FlutterSecureStorage();
  SupabaseClient get _supabase => Supabase.instance.client;

  int? _deviceId;
  String? _idFor; // cuenta de _deviceId
  String? _boundTo; // "cuenta/sesión" ya unida a este dispositivo
  DateTime? _trustedAt;
  Future<int>? _registering;

  String? get _uid => _supabase.auth.currentUser?.id;
  static String _secretKey(String uid) => 'nudge_device_secret_$uid';
  static String _idKey(String uid) => 'nudge_device_id_$uid';
  static String _knownKey(String uid) => 'nudge_known_devices_$uid';

  /// Número de este dispositivo. Sin red: sirve también en segundo plano
  /// (aviso push). Null si nunca se registró en esta cuenta.
  Future<int?> myDeviceId() async {
    final uid = _uid;
    if (uid == null) return null;
    if (_idFor == uid && _deviceId != null) return _deviceId;
    final raw = await _storage.read(key: _idKey(uid));
    final id = raw == null ? null : int.tryParse(raw);
    if (id != null) {
      _deviceId = id;
      _idFor = uid;
    }
    return id;
  }

  DateTime? get trustedAt => _idFor == _uid ? _trustedAt : null;

  /// Si este dispositivo ya puede hacer cambios de seguridad.
  bool get isTrusted {
    final t = trustedAt;
    return t != null && !t.isAfter(DateTime.now());
  }

  /// Lanza [DeviceNotTrustedException] si aún no pasaron las 24 h.
  void requireTrusted() {
    final t = trustedAt;
    if (t == null || t.isAfter(DateTime.now())) {
      throw DeviceNotTrustedException(t ?? DateTime.now().add(const Duration(hours: 24)));
    }
  }

  /// Registra este dispositivo (o lo une a la sesión actual). Hay que
  /// llamarlo después de iniciar sesión y antes de leer cualquier dato: el
  /// servidor no deja leer nada a una sesión sin dispositivo.
  Future<int> ensureRegistered() {
    final uid = _uid;
    if (uid == null) return Future.error(StateError('No hay sesión iniciada.'));
    if (_boundTo == '$uid/${_sessionId()}' && _idFor == uid && _deviceId != null) {
      return Future.value(_deviceId!);
    }
    return _registering ??= _register(uid).whenComplete(() => _registering = null);
  }

  String? _sessionId() {
    final token = _supabase.auth.currentSession?.accessToken;
    if (token == null) return null;
    try {
      final part = token.split('.')[1];
      final json = utf8.decode(base64Url.decode(base64Url.normalize(part)));
      return (jsonDecode(json) as Map<String, dynamic>)['session_id'] as String?;
    } catch (_) {
      return null;
    }
  }

  /// ¿Sigue activo este dispositivo? Si la sesión cambió, lo vuelve a unir;
  /// si lo cerraron desde otro, lanza [DeviceRemovedException].
  Future<void> verify() async {
    final active = await _supabase.rpc('nudge_my_device');
    if (active == null) {
      _boundTo = null;
      await ensureRegistered();
    }
  }

  Future<int> _register(String uid) async {
    // La llave Signal que este teléfono ya tenía de la versión de un solo
    // dispositivo: así conserva el número 1 y sus contactos no ven cambios.
    // Se llama antes que SignalService (al abrir la app o tras el login), y
    // leer la llave necesita la librería cargada. No hace nada si ya lo está.
    await LibSignal.init();
    final store = SignalStore.instance;
    final legacyIdentityKey = await store.hasLocalIdentity()
        ? base64Encode((await store.getIdentityKeyPair()).publicKey)
        : null;
    var secret = await _storage.read(key: _secretKey(uid));
    if (secret == null) {
      final rnd = Random.secure();
      secret = base64UrlEncode(List<int>.generate(32, (_) => rnd.nextInt(256)));
      await _storage.write(key: _secretKey(uid), value: secret);
    }
    final res = await _supabase.rpc(
      'register_device',
      params: {
        'p_secret': secret,
        'p_name': await _defaultName(),
        'p_platform': Platform.isIOS ? 'ios' : (Platform.isAndroid ? 'android' : Platform.operatingSystem),
        'p_identity_key': legacyIdentityKey,
      },
    ) as Map<String, dynamic>;

    if (res['status'] == 'removed') throw const DeviceRemovedException();

    final id = res['device_id'] as int;
    await _storage.write(key: _idKey(uid), value: '$id');
    _deviceId = id;
    _idFor = uid;
    _trustedAt = DateTime.tryParse(res['trusted_at'] as String? ?? '');
    // Otra sesión (nuevo inicio de sesión) hay que volver a unirla.
    _boundTo = '$uid/${_sessionId()}';
    return id;
  }

  /// Tras un cierre remoto: este teléfono olvida su registro en la cuenta.
  Future<void> forget(String uid) async {
    await _storage.delete(key: _secretKey(uid));
    await _storage.delete(key: _idKey(uid));
    await _storage.delete(key: _knownKey(uid));
    _deviceId = null;
    _idFor = null;
    _boundTo = null;
    _trustedAt = null;
  }

  static Future<String> _defaultName() async {
    try {
      final info = DeviceInfoPlugin();
      if (Platform.isAndroid) {
        final a = await info.androidInfo;
        final brand = a.manufacturer.isEmpty ? '' : '${a.manufacturer[0].toUpperCase()}${a.manufacturer.substring(1)} ';
        return '$brand${a.model}'.trim();
      }
      if (Platform.isIOS) return (await info.iosInfo).model;
    } catch (_) {}
    return 'Dispositivo';
  }

  Future<List<DeviceInfo>> list() async {
    final mine = await myDeviceId();
    final rows = await _supabase
        .from('devices')
        .select('device_id, name, platform, created_at, trusted_at, last_seen_on')
        .isFilter('removed_at', null)
        .order('device_id');
    return [
      for (final r in rows)
        DeviceInfo(
          deviceId: r['device_id'] as int,
          name: r['name'] as String,
          platform: r['platform'] as String?,
          createdAt: DateTime.parse(r['created_at'] as String),
          trustedAt: DateTime.parse(r['trusted_at'] as String),
          lastSeenOn: DateTime.parse(r['last_seen_on'] as String),
          isThis: r['device_id'] == mine,
        ),
    ];
  }

  Future<void> remove(int deviceId) async {
    if (deviceId != await myDeviceId()) requireTrusted();
    await _supabase.rpc('remove_device', params: {'p_device_id': deviceId});
  }

  Future<void> rename(int deviceId, String name) =>
      _supabase.rpc('rename_device', params: {'p_device_id': deviceId, 'p_name': name.trim()});

  /// Dispositivos que aparecieron desde la última vez (para avisar de un
  /// inicio de sesión nuevo). La primera vez solo los recuerda.
  Future<List<DeviceInfo>> newSinceLastCheck() async {
    final uid = _uid;
    if (uid == null) return const [];
    try {
      final devices = await list();
      final raw = await _storage.read(key: _knownKey(uid));
      final known = raw == null ? null : (jsonDecode(raw) as List).cast<int>().toSet();
      await _storage.write(key: _knownKey(uid), value: jsonEncode([for (final d in devices) d.deviceId]));
      if (known == null) return const [];
      return [
        for (final d in devices)
          if (!d.isThis && !known.contains(d.deviceId)) d,
      ];
    } catch (e) {
      debugPrint('No se pudo revisar la lista de dispositivos: $e');
      return const [];
    }
  }
}

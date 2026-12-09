import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

enum LockKind { pin, password }

/// Ajustes del candado. Se guardan en un archivo (no en el llavero) para que
/// el aviso push en segundo plano también sepa si debe ocultar el contenido.
class LockSettings {
  final bool enabled;
  final LockKind kind;
  final bool biometrics;

  /// Segundos fuera de la app antes de volver a pedir el candado.
  final int lockAfterSeconds;

  /// Las notificaciones dicen solo "Mensaje nuevo", sin quién ni qué.
  final bool hidePreviews;
  final int failedAttempts;
  final int lockedUntilMs;

  const LockSettings({
    this.enabled = false,
    this.kind = LockKind.pin,
    this.biometrics = false,
    this.lockAfterSeconds = 60,
    this.hidePreviews = false,
    this.failedAttempts = 0,
    this.lockedUntilMs = 0,
  });

  LockSettings copyWith({
    bool? enabled,
    LockKind? kind,
    bool? biometrics,
    int? lockAfterSeconds,
    bool? hidePreviews,
    int? failedAttempts,
    int? lockedUntilMs,
  }) => LockSettings(
    enabled: enabled ?? this.enabled,
    kind: kind ?? this.kind,
    biometrics: biometrics ?? this.biometrics,
    lockAfterSeconds: lockAfterSeconds ?? this.lockAfterSeconds,
    hidePreviews: hidePreviews ?? this.hidePreviews,
    failedAttempts: failedAttempts ?? this.failedAttempts,
    lockedUntilMs: lockedUntilMs ?? this.lockedUntilMs,
  );

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'kind': kind.name,
    'biometrics': biometrics,
    'lockAfterSeconds': lockAfterSeconds,
    'hidePreviews': hidePreviews,
    'failedAttempts': failedAttempts,
    'lockedUntilMs': lockedUntilMs,
  };

  factory LockSettings.fromJson(Map<String, dynamic> j) => LockSettings(
    enabled: j['enabled'] == true,
    kind: j['kind'] == 'password' ? LockKind.password : LockKind.pin,
    biometrics: j['biometrics'] == true,
    lockAfterSeconds: (j['lockAfterSeconds'] as num?)?.toInt() ?? 60,
    hidePreviews: j['hidePreviews'] == true,
    failedAttempts: (j['failedAttempts'] as num?)?.toInt() ?? 0,
    lockedUntilMs: (j['lockedUntilMs'] as num?)?.toInt() ?? 0,
  );
}

/// Candado de la app (PIN, contraseña o huella/rostro) y bloqueo de capturas.
///
/// El PIN nunca se guarda: solo su derivación Argon2id con sal aleatoria,
/// dentro del llavero del sistema (flutter_secure_storage).
class AppLockService extends ChangeNotifier {
  AppLockService._();
  static final AppLockService instance = AppLockService._();

  static const _secretKey = 'nudge_app_lock_v1';
  static const _secure = MethodChannel('nudge/secure');
  static const maxFreeAttempts = 5;

  final _storage = const FlutterSecureStorage();
  final _auth = LocalAuthentication();

  LockSettings _settings = const LockSettings();
  LockSettings get settings => _settings;

  bool _locked = false;
  bool get isLocked => _locked;

  DateTime? _wentAwayAt;
  int _externalDepth = 0;

  static Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, 'nudge_security.json'));
  }

  /// Lee los ajustes. Funciona también desde el isolate de segundo plano.
  static Future<LockSettings> readSettings() async {
    try {
      final f = await _file();
      if (!await f.exists()) return const LockSettings();
      return LockSettings.fromJson(jsonDecode(await f.readAsString()) as Map<String, dynamic>);
    } catch (_) {
      // Archivo dañado: se trata como sin candado, pero sin perder el PIN.
      return const LockSettings();
    }
  }

  Future<void> _save(LockSettings s) async {
    _settings = s;
    final f = await _file();
    await f.writeAsString(jsonEncode(s.toJson()), flush: true);
    notifyListeners();
  }

  /// Se llama al arrancar: si hay candado, la app abre bloqueada.
  Future<void> init() async {
    _settings = await readSettings();
    if (_settings.enabled && await _storage.read(key: _secretKey) == null) {
      // Sin PIN guardado no hay forma de abrir: se desactiva en vez de
      // dejar al usuario fuera para siempre.
      await _save(_settings.copyWith(enabled: false, biometrics: false));
    }
    _locked = _settings.enabled && _hasSession;
  }

  // Sin sesión no hay chats que proteger (la bóveda no se abre), y así un
  // PIN olvidado nunca deja a nadie fuera de la pantalla de inicio de sesión.
  bool get _hasSession => Supabase.instance.client.auth.currentSession != null;

  // ───────────── Ciclo de vida ─────────────

  void onPaused() {
    if (_externalDepth > 0) return;
    _wentAwayAt ??= DateTime.now();
  }

  void onResumed() {
    final away = _wentAwayAt;
    _wentAwayAt = null;
    if (!_settings.enabled || away == null || _locked || !_hasSession) return;
    if (DateTime.now().difference(away).inSeconds >= _settings.lockAfterSeconds) {
      _locked = true;
      notifyListeners();
    }
  }

  /// Para abrir el selector de archivos, compartir, etc. sin que la app se
  /// bloquee al volver.
  Future<T> whileAway<T>(Future<T> Function() action) async {
    _externalDepth++;
    try {
      return await action();
    } finally {
      _externalDepth--;
      _wentAwayAt = null;
    }
  }

  // ───────────── PIN / contraseña ─────────────

  static String? validateSecret(LockKind kind, String secret) {
    if (kind == LockKind.pin) {
      if (!RegExp(r'^\d{4,8}$').hasMatch(secret)) return 'El PIN debe tener de 4 a 8 números.';
    } else if (secret.length < 6) {
      return 'La contraseña debe tener al menos 6 caracteres.';
    }
    return null;
  }

  static Future<List<int>> _derive(String secret, List<int> salt) => Isolate.run(() async {
    final key = await Argon2id(
      parallelism: 1,
      memory: 8192,
      iterations: 2,
      hashLength: 32,
    ).deriveKey(secretKey: SecretKey(utf8.encode(secret)), nonce: salt);
    return key.extractBytes();
  });

  /// Activa el candado (o cambia el PIN).
  Future<void> setSecret(LockKind kind, String secret) async {
    final invalid = validateSecret(kind, secret);
    if (invalid != null) throw ArgumentError(invalid);
    final rnd = Random.secure();
    final salt = List<int>.generate(16, (_) => rnd.nextInt(256));
    final hash = await _derive(secret, salt);
    await _storage.write(
      key: _secretKey,
      value: jsonEncode({'v': 1, 's': base64Encode(salt), 'h': base64Encode(hash)}),
    );
    await _save(
      _settings.copyWith(
        enabled: true,
        kind: kind,
        failedAttempts: 0,
        lockedUntilMs: 0,
        // Con candado, por defecto las notificaciones no muestran el contenido.
        hidePreviews: _settings.enabled ? _settings.hidePreviews : true,
      ),
    );
  }

  Future<void> disable() async {
    await _storage.delete(key: _secretKey);
    await _save(_settings.copyWith(enabled: false, biometrics: false, failedAttempts: 0, lockedUntilMs: 0));
    _locked = false;
    notifyListeners();
  }

  /// Cuánto falta para poder volver a intentarlo (cero si ya se puede).
  Duration get waitBeforeNextTry {
    final ms = _settings.lockedUntilMs - DateTime.now().millisecondsSinceEpoch;
    return ms > 0 ? Duration(milliseconds: ms) : Duration.zero;
  }

  /// Comprueba el PIN. Tras 5 fallos hay esperas que se duplican (30 s, 1 min,
  /// 2 min… hasta 1 h), y se mantienen aunque se cierre la app.
  Future<bool> verify(String secret) async {
    if (waitBeforeNextTry > Duration.zero) return false;
    final raw = await _storage.read(key: _secretKey);
    if (raw == null) return false;
    final stored = jsonDecode(raw) as Map<String, dynamic>;
    final hash = await _derive(secret, base64Decode(stored['s'] as String));
    final expected = base64Decode(stored['h'] as String);
    var diff = hash.length ^ expected.length;
    for (var i = 0; i < min(hash.length, expected.length); i++) {
      diff |= hash[i] ^ expected[i];
    }
    if (diff == 0) {
      await _unlock();
      return true;
    }
    final fails = _settings.failedAttempts + 1;
    var until = 0;
    if (fails >= maxFreeAttempts) {
      final seconds = min(3600, 30 * pow(2, fails - maxFreeAttempts).toInt());
      until = DateTime.now().millisecondsSinceEpoch + seconds * 1000;
    }
    await _save(_settings.copyWith(failedAttempts: fails, lockedUntilMs: until));
    return false;
  }

  Future<void> _unlock() async {
    if (_settings.failedAttempts != 0 || _settings.lockedUntilMs != 0) {
      await _save(_settings.copyWith(failedAttempts: 0, lockedUntilMs: 0));
    }
    _locked = false;
    notifyListeners();
  }

  // ───────────── Huella / rostro ─────────────

  Future<bool> biometricsAvailable() async {
    try {
      return await _auth.canCheckBiometrics && (await _auth.getAvailableBiometrics()).isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _askBiometrics(String reason) async {
    try {
      return await whileAway(
        () => _auth.authenticate(localizedReason: reason, biometricOnly: true, persistAcrossBackgrounding: true),
      );
    } catch (e) {
      debugPrint('Huella no disponible: $e');
      return false;
    }
  }

  /// Desbloqueo con huella/rostro (no cuenta como intento fallido si se cancela).
  Future<bool> unlockWithBiometrics() async {
    if (!_settings.biometrics || waitBeforeNextTry > Duration.zero) return false;
    final ok = await _askBiometrics('Desbloquea Nudge');
    if (ok) await _unlock();
    return ok;
  }

  /// Activa la huella solo después de comprobarla una vez.
  Future<bool> setBiometrics(bool on) async {
    if (on && !await _askBiometrics('Confirma tu huella o rostro para Nudge')) return false;
    await _save(_settings.copyWith(biometrics: on));
    return true;
  }

  Future<void> setLockAfter(int seconds) => _save(_settings.copyWith(lockAfterSeconds: seconds));

  Future<void> setHidePreviews(bool on) => _save(_settings.copyWith(hidePreviews: on));

  /// "Olvidé mi PIN": tras comprobar la contraseña de la cuenta se quita el
  /// candado para que el usuario elija uno nuevo.
  Future<void> resetAfterAccountCheck() => disable();

  // ───────────── Capturas de pantalla ─────────────

  Future<bool> screenshotsBlocked() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _secure.invokeMethod<bool>('getBlockScreenshots') ?? true;
    } catch (_) {
      return true;
    }
  }

  /// Bloquea capturas mientras se ve algo protegido, aunque estén permitidas.
  Future<void> forceSecure(bool on) async {
    if (!Platform.isAndroid) return;
    try {
      await _secure.invokeMethod('forceSecure', on);
    } catch (_) {}
  }

  Future<void> setScreenshotsBlocked(bool on) async {
    if (!Platform.isAndroid) return;
    await _secure.invokeMethod('setBlockScreenshots', on);
    notifyListeners();
  }
}

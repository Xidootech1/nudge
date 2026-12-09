import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' show Sha512;
import 'package:libsignal/libsignal.dart';
import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:sqflite_sqlcipher/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../device_service.dart';
import 'signal_store.dart';

export '../device_service.dart' show DeviceRemovedException;

/// Un mensaje cifrado con Signal, listo para viajar en `pending_messages`.
class SignalEnvelope {
  const SignalEnvelope({required this.type, required this.body});

  /// 2 = mensaje normal, 3 = mensaje que inicia sesión (pre-key).
  final int type;
  final Uint8List body;

  /// Marca que se guarda en la columna `nonce` para distinguir estos mensajes
  /// de los del cifrado anterior.
  String get marker => '$prefix$type';
  static const prefix = 'sig:';

  static bool isSignal(String? nonce) => nonce != null && nonce.startsWith(prefix);
  static int typeFrom(String nonce) => int.parse(nonce.substring(prefix.length));
}

/// El contacto presentó una llave de identidad distinta a la que conocíamos.
/// Puede ser que reinstaló la app… o que alguien intenta suplantarlo.
class IdentityChangedException implements Exception {
  const IdentityChangedException(this.peerId);
  final String peerId;
  @override
  String toString() => 'El número de seguridad de este contacto cambió.';
}

/// Un sobre cifrado para un dispositivo concreto de una cuenta.
class DeviceEnvelope {
  const DeviceEnvelope(this.userId, this.deviceId, this.envelope);
  final String userId;
  final int deviceId;
  final SignalEnvelope envelope;
}

/// Protocolo Signal (X3DH/PQXDH + Double Ratchet) sobre Supabase.
///
/// Cada conversación tiene su propia sesión con secreto hacia adelante: si una
/// llave se filtra hoy, los mensajes anteriores siguen protegidos.
class SignalService {
  SignalService._();
  static final SignalService instance = SignalService._();

  static const _minServerPreKeys = 20;
  static const _preKeyBatch = 100;
  static const _signedPreKeyMaxAge = Duration(days: 30);

  final _store = SignalStore.instance;
  final _devices = DeviceService.instance;
  final _locks = <String, Future<void>>{};
  Future<void>? _readyFuture;
  String? _readyFor;

  /// Emite el id del contacto que empezó a usar un dispositivo nuevo.
  final _newDeviceController = StreamController<String>.broadcast();
  Stream<String> get onNewPeerDevice => _newDeviceController.stream;

  SupabaseClient get _supabase => Supabase.instance.client;
  String get _myId => _supabase.auth.currentUser!.id;

  int? _myDevice;

  /// Número de este dispositivo en la cuenta (ver DeviceService).
  Future<int> myDevice() async {
    final id = _myDevice ?? await _devices.myDeviceId();
    if (id == null) throw StateError('Este dispositivo no está registrado.');
    return _myDevice = id;
  }

  Future<SessionCipher> _cipher() async => SessionCipher(
        localAddress: ProtocolAddress(name: _myId, deviceId: await myDevice()),
        sessionStore: _store,
        identityKeyStore: _store,
        preKeyStore: _store,
        signedPreKeyStore: _store,
        kyberPreKeyStore: _store,
      );

  /// Registra este dispositivo, prepara su identidad y publica sus llaves
  /// públicas. Se puede llamar muchas veces; solo trabaja la primera por sesión.
  Future<void> ensureReady() {
    final me = _myId;
    if (_readyFor != me || _readyFuture == null) {
      _readyFor = me;
      _readyFuture = _prepare(me).catchError((Object e) {
        _readyFuture = null;
        throw e;
      });
    }
    return _readyFuture!;
  }

  bool _libReady = false;

  /// Lo mínimo para descifrar: la librería cargada, la identidad y el número
  /// de este dispositivo. Sin llamadas de red si ya existen.
  Future<void> _ensureLocalOnly() async {
    if (_readyFuture != null && _readyFor == _myId) return _readyFuture!;
    if (!_libReady) {
      await LibSignal.init();
      _libReady = true;
    }
    if (!await _store.hasLocalIdentity() || await _devices.myDeviceId() == null) await ensureReady();
  }

  /// La llave de identidad publicada para un dispositivo.
  Future<String?> _publishedIdentity(String userId, int deviceId) async {
    final row = await _supabase
        .from('signal_identities')
        .select('identity_key')
        .eq('user_id', userId)
        .eq('device_id', deviceId)
        .maybeSingle();
    return row?['identity_key'] as String?;
  }

  /// Dispositivos activos de una cuenta con su llave pública publicada.
  Future<Map<int, Uint8List>> _activeDevices(String userId) async {
    final rows = await _supabase.rpc<List<dynamic>>('active_devices', params: {'p_user': userId});
    return {
      for (final r in rows.cast<Map<String, dynamic>>())
        r['device_id'] as int: base64Decode(r['identity_key'] as String),
    };
  }

  Future<void> _prepare(String me) async {
    await LibSignal.init();
    _libReady = true;
    _myDevice = null;

    // La llave de la versión de un solo dispositivo, si este teléfono la tenía:
    // así conserva el número 1 y sus contactos no ven ningún cambio.
    final hadIdentity = await _store.hasLocalIdentity();
    final legacyKey = hadIdentity ? base64Encode((await _store.getIdentityKeyPair()).publicKey) : null;
    final device = await _devices.ensureRegistered();
    _myDevice = device;

    var needsFullPublish = false;
    if (!hadIdentity) {
      await _store.createLocalIdentity();
      needsFullPublish = true;
    } else {
      final remote = await _publishedIdentity(me, device);
      // Sin llaves publicadas para este número (dispositivo nuevo), o con
      // otras: este dispositivo es el dueño de su número y las publica.
      needsFullPublish = remote != legacyKey;
    }

    if (needsFullPublish) {
      await _publishBundle(replaceOneTimeKeys: true);
    } else {
      await _rotateIfOld();
      await _refillOneTimePreKeys();
    }
  }

  /// Genera pre-llave firmada + Kyber nuevas y las publica.
  Future<void> _publishBundle({required bool replaceOneTimeKeys}) async {
    final identity = await _store.getIdentityKeyPair();
    final device = await myDevice();
    final now = BigInt.from(DateTime.now().millisecondsSinceEpoch);
    final rnd = Random.secure();

    final signedId = rnd.nextInt(0xFFFFFE) + 1;
    final signedPriv = PrivateKey.generate();
    final signedPub = signedPriv.getPublicKey();
    final signedSig = identity.sign(message: signedPub.serialize());
    await _store.storeSignedPreKey(
      signedId,
      SignedPreKeyRecord(
        id: signedId,
        timestamp: now,
        publicKey: signedPub,
        privateKey: signedPriv,
        signature: signedSig,
      ),
    );

    final kyberId = rnd.nextInt(0xFFFFFE) + 1;
    final kyberPair = KyberKeyPair.generate();
    final kyberPub = kyberPair.getPublicKey().serialize();
    final kyberSig = identity.sign(message: kyberPub);
    await _store.storeKyberPreKey(
      kyberId,
      KyberPreKeyRecord.create(id: kyberId, timestamp: now, keyPair: kyberPair, signature: kyberSig),
    );

    await _supabase.from('signal_identities').upsert({
      'user_id': _myId,
      'registration_id': await _store.getLocalRegistrationId(),
      'device_id': device,
      'identity_key': base64Encode(identity.publicKey),
      'signed_prekey_id': signedId,
      'signed_prekey': base64Encode(signedPub.serialize()),
      'signed_prekey_sig': base64Encode(signedSig),
      'kyber_prekey_id': kyberId,
      'kyber_prekey': base64Encode(kyberPub),
      'kyber_prekey_sig': base64Encode(kyberSig),
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    }, onConflict: 'user_id,device_id');

    await _pruneOldSignedKeys(keepSignedId: signedId, keepKyberId: kyberId);

    if (replaceOneTimeKeys) {
      await _supabase
          .from('signal_one_time_prekeys')
          .delete()
          .eq('user_id', _myId)
          .eq('device_id', device);
      await _uploadOneTimePreKeys(_preKeyBatch);
    }
  }

  Future<void> _rotateIfOld() async {
    final db = await _storeDb();
    final rows = await db.rawQuery('SELECT MAX(created_at) AS newest FROM signal_signed_prekeys');
    final newest = (rows.first['newest'] as int?) ?? 0;
    final age = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(newest));
    if (age > _signedPreKeyMaxAge) {
      await _publishBundle(replaceOneTimeKeys: false);
    }
  }

  /// Conserva llaves viejas 30 días más para descifrar mensajes que ya venían en camino.
  Future<void> _pruneOldSignedKeys({required int keepSignedId, required int keepKyberId}) async {
    final db = await _storeDb();
    final cutoff = DateTime.now().subtract(_signedPreKeyMaxAge * 2).millisecondsSinceEpoch;
    await db.delete('signal_signed_prekeys',
        where: 'id != ? AND created_at < ?', whereArgs: [keepSignedId, cutoff]);
    final kyberIds = await _store.getAllKyberPreKeyIds();
    if (kyberIds.length > 3) {
      for (final id in kyberIds.where((id) => id != keepKyberId).take(kyberIds.length - 3)) {
        await _store.removeKyberPreKey(id);
      }
    }
  }

  Future<void> _refillOneTimePreKeys() async {
    final rows = await _supabase
        .from('signal_one_time_prekeys')
        .select('key_id')
        .eq('user_id', _myId)
        .eq('device_id', await myDevice());
    if (rows.length < _minServerPreKeys) {
      await _uploadOneTimePreKeys(_preKeyBatch);
    }
  }

  Future<void> _uploadOneTimePreKeys(int count) async {
    final device = await myDevice();
    final existing = await _store.getAllPreKeyIds();
    var nextId = existing.isEmpty
        ? Random.secure().nextInt(0xFFFFFF - count) + 1
        : (existing.reduce(max) % (0xFFFFFF - count)) + 1;

    final payload = <Map<String, dynamic>>[];
    for (var i = 0; i < count; i++) {
      final id = nextId++;
      final priv = PrivateKey.generate();
      final pub = priv.getPublicKey();
      await _store.storePreKey(id, PreKeyRecord(id: id, publicKey: pub, privateKey: priv));
      payload.add({
        'user_id': _myId,
        'device_id': device,
        'key_id': id,
        'public_key': base64Encode(pub.serialize()),
      });
    }
    await _supabase.from('signal_one_time_prekeys').upsert(payload, onConflict: 'user_id,device_id,key_id');
  }

  // ───────────────────────── Cifrar / descifrar ───────────────────────

  /// Cifra [plaintext] para cada dispositivo activo de [userId] (sin contar
  /// este). Con [userId] = uno mismo, son las copias para tus otros
  /// dispositivos. Lanza [IdentityChangedException] si un dispositivo de un
  /// contacto cambió de llave.
  Future<List<DeviceEnvelope>> encryptForUser(String userId, Uint8List plaintext) async {
    await ensureReady();
    final me = _myId;
    final mine = await myDevice();
    final devices = await _activeDevices(userId);
    final known = await _store.knownIdentities(userId);
    final out = <DeviceEnvelope>[];
    for (final entry in devices.entries) {
      final deviceId = entry.key;
      if (userId == me && deviceId == mine) continue;
      try {
        final env = await _serialized('$userId.$deviceId', () async {
          final address = ProtocolAddress(name: userId, deviceId: deviceId);
          if (await _store.hasIdentityChange(userId, deviceId: deviceId)) throw IdentityChangedException(userId);
          final stored = known[deviceId];
          if (stored != null && !_equals(stored, entry.value)) {
            await _store.markIdentityChanged(userId, deviceId, entry.value);
            throw IdentityChangedException(userId);
          }
          if (!await _store.containsSession(address)) {
            await _startSession(userId, deviceId, entry.value);
            // Un contacto con dispositivos conocidos que suma uno nuevo: se avisa
            // en el chat (así un dispositivo falso no pasa desapercibido).
            if (userId != me && known.isNotEmpty && stored == null) _newDeviceController.add(userId);
          }
          final msg = await (await _cipher()).encrypt(address, plaintext);
          return SignalEnvelope(type: msg.type.value, body: msg.ciphertext);
        });
        out.add(DeviceEnvelope(userId, deviceId, env));
      } on IdentityChangedException {
        // Uno de mis propios dispositivos con otra llave: no se le envía nada.
        if (userId != me) rethrow;
      } on PostgrestException catch (e) {
        // Dispositivo sin llaves todavía: se intenta en el próximo mensaje.
        debugPrint('Sin llaves para $deviceId: ${e.message}');
      }
    }
    return out;
  }

  Future<Uint8List> decrypt(String senderId, int senderDevice, int type, Uint8List body) async {
    // Puede correr en segundo plano (aviso push): sin llamadas de red extra.
    await _ensureLocalOnly();
    final address = ProtocolAddress(name: senderId, deviceId: senderDevice);
    return _serialized('$senderId.$senderDevice', () async {
      final hadIdentity = (await _store.getIdentity(address)) != null;
      try {
        final clear = await (await _cipher()).decrypt(
          address,
          CiphertextMessage.fromRaw(messageType: type, ciphertext: body),
        );
        if (!hadIdentity && senderId != _myId && (await _store.knownIdentities(senderId)).length > 1) {
          _newDeviceController.add(senderId);
        }
        return clear;
      } on LibSignalException catch (e) {
        if (e.code == LibSignalErrorCode.untrustedIdentity) {
          // La llave nueva viene en el mensaje que inicia sesión.
          final presented = type == CiphertextMessageType.preKey.value
              ? PreKeySignalMessage.deserialize(data: body).identityKey()
              : null;
          final fallback = presented == null ? await _publishedIdentity(senderId, senderDevice) : null;
          final key = presented ?? (fallback == null ? null : base64Decode(fallback));
          if (key != null) await _store.markIdentityChanged(senderId, senderDevice, Uint8List.fromList(key));
          throw IdentityChangedException(senderId);
        }
        rethrow;
      }
    });
  }

  Future<void> _startSession(String userId, int deviceId, Uint8List publishedKey) async {
    final raw = await _supabase.rpc<Map<String, dynamic>>(
      'claim_device_bundle',
      params: {'p_user': userId, 'p_device': deviceId},
    );
    final identityKey = base64Decode(raw['identity_key'] as String);
    if (!_equals(identityKey, publishedKey)) throw IdentityChangedException(userId);

    final preKey = raw['prekey'] as String?;
    final bundle = PreKeyBundle(
      registrationId: raw['registration_id'] as int,
      deviceId: raw['device_id'] as int,
      preKeyId: raw['prekey_id'] as int?,
      preKeyPublic: preKey == null ? null : base64Decode(preKey),
      signedPreKeyId: raw['signed_prekey_id'] as int,
      signedPreKeyPublic: base64Decode(raw['signed_prekey'] as String),
      signedPreKeySignature: base64Decode(raw['signed_prekey_sig'] as String),
      identityKey: identityKey,
      kyberPreKeyId: raw['kyber_prekey_id'] as int,
      kyberPreKeyPublic: base64Decode(raw['kyber_prekey'] as String),
      kyberPreKeySignature: base64Decode(raw['kyber_prekey_sig'] as String),
    );
    await SessionBuilder(
      localAddress: ProtocolAddress(name: _myId, deviceId: await myDevice()),
      sessionStore: _store,
      identityKeyStore: _store,
    ).processPreKeyBundle(ProtocolAddress(name: userId, deviceId: deviceId), bundle);
  }

  // ───────────────────────── Verificación ─────────────────────────────

  Future<bool> hasIdentityChange(String peerId) => _store.hasIdentityChange(peerId);

  /// El usuario acepta las llaves nuevas del contacto (idealmente tras
  /// comparar el número de seguridad en persona).
  Future<void> acceptIdentityChange(String peerId) => _store.acceptIdentityChange(peerId);

  /// Número de seguridad de 60 dígitos, igual en los teléfonos de ambos si
  /// nadie está interceptando. Cubre TODOS los dispositivos de cada uno: si el
  /// servidor agregara un dispositivo falso, el número dejaría de coincidir.
  /// `null` si el contacto aún no tiene dispositivos con llaves.
  Future<String?> safetyNumber(String peerId) async {
    await ensureReady();
    final mine = await _activeDevices(_myId);
    final theirs = await _activeDevices(peerId);
    if (theirs.isEmpty || mine.isEmpty) return null;
    return combinedSafetyNumber(_myId, mine.values, peerId, theirs.values);
  }

  /// El mismo número sale en los dos teléfonos: las mitades van ordenadas.
  @visibleForTesting
  static Future<String> combinedSafetyNumber(
      String myId, Iterable<Uint8List> myKeys, String peerId, Iterable<Uint8List> peerKeys) async {
    final local = await _fingerprintHalf(myId, myKeys);
    final remote = await _fingerprintHalf(peerId, peerKeys);
    return local.compareTo(remote) <= 0 ? local + remote : remote + local;
  }

  /// Mitad del número (30 dígitos), como en Signal pero con las llaves de
  /// todos los dispositivos ordenadas y concatenadas.
  static Future<String> _fingerprintHalf(String userId, Iterable<Uint8List> keys) async {
    final sorted = keys.toList()..sort(_compareBytes);
    final allKeys = [for (final k in sorted) ...k];
    final sha = Sha512();
    var digest = (await sha.hash([0, 3, ...allKeys, ...utf8.encode(userId)])).bytes;
    for (var i = 0; i < 5200; i++) {
      digest = (await sha.hash([...digest, ...allKeys])).bytes;
    }
    final out = StringBuffer();
    for (var chunk = 0; chunk < 6; chunk++) {
      var value = 0;
      for (var b = 0; b < 5; b++) {
        value = value * 256 + digest[chunk * 5 + b];
      }
      out.write((value % 100000).toString().padLeft(5, '0'));
    }
    return out.toString();
  }

  static int _compareBytes(List<int> a, List<int> b) {
    for (var i = 0; i < min(a.length, b.length); i++) {
      if (a[i] != b[i]) return a[i] - b[i];
    }
    return a.length - b.length;
  }

  /// Al cerrar sesión: se conserva la identidad de la cuenta en este teléfono.
  void forgetSessionCache() {
    _readyFuture = null;
    _readyFor = null;
    _myDevice = null;
  }

  /// Al borrar la cuenta, o si otro dispositivo la tomó: el próximo inicio de
  /// sesión aquí crea una identidad nueva.
  Future<void> reset() async {
    await _store.forgetLocalIdentity();
    forgetSessionCache();
  }

  // ───────────────────────── Utilidades ───────────────────────────────

  /// Nunca dos operaciones a la vez con el mismo dispositivo: el estado del
  /// Double Ratchet se lee, avanza y se guarda en un solo paso.
  Future<T> _serialized<T>(String address, Future<T> Function() action) {
    final previous = _locks[address] ?? Future<void>.value();
    final completer = Completer<void>();
    final current = completer.future;
    _locks[address] = current;
    return previous.then((_) => action()).whenComplete(() {
      completer.complete();
      if (identical(_locks[address], current)) _locks.remove(address);
    });
  }

  Future<Database> _storeDb() => _store.database;

  static bool _equals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:libsignal/libsignal.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'signal_store.dart';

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

/// La cuenta se abrió en otro dispositivo, que publicó su propia llave.
/// Este dispositivo deja de leer el buzón para no borrar mensajes ajenos.
class AccountMovedException implements Exception {
  const AccountMovedException();
  @override
  String toString() => 'Tu cuenta se abrió en otro dispositivo.';
}

/// Protocolo Signal (X3DH/PQXDH + Double Ratchet) sobre Supabase.
///
/// Cada conversación tiene su propia sesión con secreto hacia adelante: si una
/// llave se filtra hoy, los mensajes anteriores siguen protegidos.
class SignalService {
  SignalService._();
  static final SignalService instance = SignalService._();

  static const deviceId = 1;
  static const _minServerPreKeys = 20;
  static const _preKeyBatch = 100;
  static const _signedPreKeyMaxAge = Duration(days: 30);

  final _store = SignalStore.instance;
  final _locks = <String, Future<void>>{};
  Future<void>? _readyFuture;
  String? _readyFor;

  SupabaseClient get _supabase => Supabase.instance.client;
  String get _myId => _supabase.auth.currentUser!.id;

  ProtocolAddress get _local => ProtocolAddress(name: _myId, deviceId: deviceId);
  static ProtocolAddress _peer(String id) => ProtocolAddress(name: id, deviceId: deviceId);

  SessionCipher get _cipher => SessionCipher(
        localAddress: _local,
        sessionStore: _store,
        identityKeyStore: _store,
        preKeyStore: _store,
        signedPreKeyStore: _store,
        kyberPreKeyStore: _store,
      );

  /// Prepara la identidad de este teléfono y publica sus llaves públicas.
  /// Se puede llamar muchas veces; solo trabaja la primera por sesión.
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

  /// Lo mínimo para descifrar: la librería cargada y la identidad de esta
  /// cuenta en este teléfono. Sin llamadas de red si ya existe.
  Future<void> _ensureLocalOnly() async {
    if (_readyFuture != null && _readyFor == _myId) return _readyFuture!;
    if (!_libReady) {
      await LibSignal.init();
      _libReady = true;
    }
    if (!await _store.hasLocalIdentity()) await ensureReady();
  }

  /// La llave de identidad que el servidor tiene publicada para [userId].
  Future<String?> _publishedIdentity(String userId) async {
    final row = await _supabase
        .from('signal_identities')
        .select('identity_key')
        .eq('user_id', userId)
        .maybeSingle();
    return row?['identity_key'] as String?;
  }

  /// `false` si otro dispositivo publicó su llave para esta cuenta.
  Future<bool> ownsAccount() async {
    if (!await _store.hasLocalIdentity()) return false;
    final remote = await _publishedIdentity(_myId);
    final localPub = base64Encode((await _store.getIdentityKeyPair()).publicKey);
    return remote == null || remote == localPub;
  }

  Future<void> _prepare(String me) async {
    await LibSignal.init();

    var needsFullPublish = false;
    if (!await _store.hasLocalIdentity()) {
      // Primera vez de esta cuenta en este teléfono: este pasa a ser su
      // dispositivo (si había otro, se entera al abrir y cierra sesión).
      await _store.createLocalIdentity();
      needsFullPublish = true;
    } else {
      final remote = await _publishedIdentity(me);
      final localPub = base64Encode((await _store.getIdentityKeyPair()).publicKey);
      if (remote != null && remote != localPub) throw const AccountMovedException();
      needsFullPublish = remote == null;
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
      'device_id': deviceId,
      'identity_key': base64Encode(identity.publicKey),
      'signed_prekey_id': signedId,
      'signed_prekey': base64Encode(signedPub.serialize()),
      'signed_prekey_sig': base64Encode(signedSig),
      'kyber_prekey_id': kyberId,
      'kyber_prekey': base64Encode(kyberPub),
      'kyber_prekey_sig': base64Encode(kyberSig),
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    });

    await _pruneOldSignedKeys(keepSignedId: signedId, keepKyberId: kyberId);

    if (replaceOneTimeKeys) {
      await _supabase.from('signal_one_time_prekeys').delete().eq('user_id', _myId);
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
        .eq('user_id', _myId);
    if (rows.length < _minServerPreKeys) {
      await _uploadOneTimePreKeys(_preKeyBatch);
    }
  }

  Future<void> _uploadOneTimePreKeys(int count) async {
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
      payload.add({'user_id': _myId, 'key_id': id, 'public_key': base64Encode(pub.serialize())});
    }
    await _supabase.from('signal_one_time_prekeys').upsert(payload);
  }

  // ───────────────────────── Cifrar / descifrar ───────────────────────

  Future<SignalEnvelope> encrypt(String peerId, Uint8List plaintext) async {
    await ensureReady();
    return _serialized(peerId, () async {
      final peer = _peer(peerId);
      if (await _store.hasIdentityChange(peerId)) throw IdentityChangedException(peerId);
      if (!await _store.containsSession(peer)) {
        await _startSession(peerId);
      } else {
        await _checkPeerStillSame(peerId);
      }
      final msg = await _cipher.encrypt(peer, plaintext);
      return SignalEnvelope(type: msg.type.value, body: msg.ciphertext);
    });
  }

  Future<Uint8List> decrypt(String peerId, int type, Uint8List body) async {
    // Puede correr en segundo plano (aviso push): sin llamadas de red extra.
    await _ensureLocalOnly();
    return _serialized(peerId, () async {
      try {
        return await _cipher.decrypt(
          _peer(peerId),
          CiphertextMessage.fromRaw(messageType: type, ciphertext: body),
        );
      } on LibSignalException catch (e) {
        if (e.code == LibSignalErrorCode.untrustedIdentity) {
          // La llave nueva viene en el mensaje que inicia sesión.
          final presented = type == CiphertextMessageType.preKey.value
              ? PreKeySignalMessage.deserialize(data: body).identityKey()
              : null;
          final fallback = await _publishedIdentity(peerId);
          final key = presented ?? (fallback == null ? null : base64Decode(fallback));
          if (key != null) await _store.markIdentityChanged(peerId, Uint8List.fromList(key));
          throw IdentityChangedException(peerId);
        }
        rethrow;
      }
    });
  }

  Future<void> _startSession(String peerId) async {
    final raw = await _supabase.rpc<Map<String, dynamic>>(
      'claim_prekey_bundle',
      params: {'p_user': peerId},
    );
    final identityKey = base64Decode(raw['identity_key'] as String);

    final known = await _store.getIdentity(_peer(peerId));
    if (known != null && !_equals(known.serialize(), identityKey)) {
      await _store.markIdentityChanged(peerId, identityKey);
      throw IdentityChangedException(peerId);
    }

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
    await SessionBuilder(localAddress: _local, sessionStore: _store, identityKeyStore: _store)
        .processPreKeyBundle(_peer(peerId), bundle);
  }

  /// Si el contacto reinstaló, su sesión vieja ya no sirve: sus mensajes se
  /// perderían. Se compara la llave publicada con la guardada antes de enviar.
  Future<void> _checkPeerStillSame(String peerId) async {
    final published = await _publishedIdentity(peerId);
    if (published == null) return;
    final known = await _store.getIdentity(_peer(peerId));
    final publishedBytes = base64Decode(published);
    if (known != null && !_equals(known.serialize(), publishedBytes)) {
      await _store.markIdentityChanged(peerId, publishedBytes);
      throw IdentityChangedException(peerId);
    }
  }

  // ───────────────────────── Verificación ─────────────────────────────

  Future<bool> hasIdentityChange(String peerId) => _store.hasIdentityChange(peerId);

  /// El usuario acepta la nueva llave del contacto (idealmente tras comparar
  /// el número de seguridad en persona).
  Future<void> acceptIdentityChange(String peerId) =>
      _serialized(peerId, () => _store.acceptIdentityChange(peerId));

  /// Número de seguridad de 60 dígitos, igual en ambos teléfonos si nadie
  /// está interceptando la conversación. `null` si aún no hay sesión.
  Future<String?> safetyNumber(String peerId) async {
    await ensureReady();
    // Si la llave cambió, se muestra el número de la NUEVA: es la que hay que
    // comparar con el otro teléfono antes de aceptarla.
    final remote = await _store.pendingIdentity(peerId) ?? await _store.getIdentity(_peer(peerId));
    if (remote == null) return null;
    final identity = await _store.getIdentityKeyPair();
    return Fingerprint(
      iterations: 5200,
      version: 2,
      localIdentifier: utf8.encode(_myId),
      localPublicKey: identity.publicKey,
      remoteIdentifier: utf8.encode(peerId),
      remotePublicKey: remote.serialize(),
    ).displayString();
  }

  /// Al cerrar sesión: se conserva la identidad de la cuenta en este teléfono.
  void forgetSessionCache() {
    _readyFuture = null;
    _readyFor = null;
  }

  /// Al borrar la cuenta, o si otro dispositivo la tomó: el próximo inicio de
  /// sesión aquí crea una identidad nueva.
  Future<void> reset() async {
    await _store.forgetLocalIdentity();
    forgetSessionCache();
  }

  // ───────────────────────── Utilidades ───────────────────────────────

  /// Nunca dos operaciones a la vez con el mismo contacto: el estado del
  /// Double Ratchet se lee, avanza y se guarda en un solo paso.
  Future<T> _serialized<T>(String peerId, Future<T> Function() action) {
    final previous = _locks[peerId] ?? Future<void>.value();
    final completer = Completer<void>();
    final current = completer.future;
    _locks[peerId] = current;
    return previous.then((_) => action()).whenComplete(() {
      completer.complete();
      if (identical(_locks[peerId], current)) _locks.remove(peerId);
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

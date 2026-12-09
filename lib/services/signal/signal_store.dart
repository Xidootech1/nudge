import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:libsignal/libsignal.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../local_db_service.dart';

/// Guarda el estado del protocolo Signal de forma persistente.
///
/// - La identidad propia (llave privada de largo plazo) vive en
///   `flutter_secure_storage` (Keystore / Keychain).
/// - Sesiones, pre-llaves e identidades de contactos viven en la bóveda
///   SQLCipher, con `synchronous = FULL` para que cada escritura quede en disco
///   antes de enviar o mostrar un mensaje (requisito de libsignal).
class SignalStore
    implements
        SessionStore,
        IdentityKeyStore,
        PreKeyStore,
        SignedPreKeyStore,
        KyberPreKeyStore {
  SignalStore._();
  static final SignalStore instance = SignalStore._();

  // Cada cuenta del teléfono tiene su propia identidad.
  static const _legacyIdentityKey = 'nudge_signal_identity_v1';
  static const _legacyRegistrationKey = 'nudge_signal_registration_id_v1';
  static const _legacyOwnerKey = 'nudge_signal_owner_v1';
  final _secure = const FlutterSecureStorage();

  IdentityKeyPair? _identity;
  int? _registrationId;
  String? _cachedFor;

  /// Solo para pruebas: cuenta fija sin Supabase.
  static String? debugUserId;

  String get _uid {
    final id = debugUserId ?? Supabase.instance.client.auth.currentUser?.id;
    if (id == null) throw StateError('No hay sesión iniciada.');
    if (_cachedFor != id) {
      _identity = null;
      _registrationId = null;
      _cachedFor = id;
    }
    return id;
  }

  String get _identityKey => '${_legacyIdentityKey}_$_uid';
  String get _registrationKey => '${_legacyRegistrationKey}_$_uid';

  /// La identidad de versiones anteriores (una por teléfono) pasa a la cuenta
  /// que la creó.
  Future<void> _adoptLegacyIdentity() async {
    if (await _secure.read(key: _identityKey) != null) return;
    final legacy = await _secure.read(key: _legacyIdentityKey);
    if (legacy == null || await _secure.read(key: _legacyOwnerKey) != _uid) return;
    final reg = await _secure.read(key: _legacyRegistrationKey);
    await _secure.write(key: _identityKey, value: legacy);
    if (reg != null) await _secure.write(key: _registrationKey, value: reg);
    for (final k in [_legacyIdentityKey, _legacyRegistrationKey, _legacyOwnerKey]) {
      await _secure.delete(key: k);
    }
  }

  Future<Database> get _db => LocalDbService.instance.database;

  /// La bóveda donde viven las tablas de Signal.
  Future<Database> get database => _db;

  static String addressKey(ProtocolAddress a) => '${a.name()}.${a.deviceId()}';

  // ───────────────────────── Identidad propia ─────────────────────────

  /// `true` si este teléfono ya tiene identidad Signal.
  Future<bool> hasLocalIdentity() async {
    await _adoptLegacyIdentity();
    return (await _secure.read(key: _identityKey)) != null;
  }

  /// Crea una identidad nueva. Borra sesiones y pre-llaves anteriores,
  /// porque ya no corresponden a la nueva llave.
  Future<void> createLocalIdentity() async {
    final identity = IdentityKeyPair.generate();
    // Signal usa ids de registro de 14 bits (1..16380).
    final registrationId = Random.secure().nextInt(16380) + 1;
    await _secure.write(key: _identityKey, value: base64Encode(identity.serialize()));
    await _secure.write(key: _registrationKey, value: '$registrationId');
    _identity = identity;
    _registrationId = registrationId;

    final db = await _db;
    await db.transaction((txn) async {
      for (final table in [
        'signal_sessions',
        'signal_prekeys',
        'signal_signed_prekeys',
        'signal_kyber_prekeys',
        'signal_kyber_used',
      ]) {
        await txn.delete(table);
      }
    });
  }

  Future<void> forgetLocalIdentity() async {
    await _secure.delete(key: _identityKey);
    await _secure.delete(key: _registrationKey);
    _identity = null;
    _registrationId = null;
  }

  @override
  Future<IdentityKeyPair> getIdentityKeyPair() async {
    final key = _identityKey; // cambia el caché si cambió la cuenta
    if (_identity != null) return _identity!;
    final raw = await _secure.read(key: key);
    if (raw == null) throw StateError('Este teléfono no tiene identidad Signal.');
    return _identity = IdentityKeyPair.deserialize(bytes: base64Decode(raw));
  }

  @override
  Future<int> getLocalRegistrationId() async {
    final key = _registrationKey;
    if (_registrationId != null) return _registrationId!;
    final raw = await _secure.read(key: key);
    if (raw == null) throw StateError('Este teléfono no tiene identidad Signal.');
    return _registrationId = int.parse(raw);
  }

  // ───────────────────────── Identidades de contactos ─────────────────

  @override
  Future<PublicKey?> getIdentity(ProtocolAddress address) async {
    final rows = await (await _db).query(
      'signal_identities',
      columns: ['identity'],
      where: 'address = ?',
      whereArgs: [addressKey(address)],
    );
    if (rows.isEmpty) return null;
    return PublicKey.deserialize(bytes: rows.first['identity'] as Uint8List);
  }

  @override
  Future<bool> saveIdentity(ProtocolAddress address, PublicKey identityKey) async {
    final key = addressKey(address);
    final bytes = identityKey.serialize();
    final db = await _db;
    final rows = await db.query('signal_identities',
        columns: ['identity'], where: 'address = ?', whereArgs: [key]);
    if (rows.isNotEmpty && _sameBytes(rows.first['identity'] as Uint8List, bytes)) {
      return false;
    }
    await db.insert(
      'signal_identities',
      {'address': key, 'identity': bytes, 'pending': null, 'pending_identity': null},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    return true;
  }

  /// Los cifradores de este paquete no llaman a este método (ver docs de
  /// libsignal); la confianza se aplica con [getIdentity].
  @override
  Future<bool> isTrustedIdentity(
    ProtocolAddress address,
    PublicKey identityKey,
    Direction direction,
  ) async {
    final stored = await getIdentity(address);
    return stored == null || _sameBytes(stored.serialize(), identityKey.serialize());
  }

  /// Registra que un dispositivo de [userId] presentó [newIdentity], distinta
  /// a la guardada. No se confía en ella hasta que el usuario la acepte.
  Future<void> markIdentityChanged(String userId, int deviceId, Uint8List newIdentity) async {
    await (await _db).update(
      'signal_identities',
      {'pending': 1, 'pending_identity': newIdentity},
      where: 'address = ?',
      whereArgs: ['$userId.$deviceId'],
    );
  }

  /// Llaves guardadas de los dispositivos de [userId] (las aceptadas).
  Future<Map<int, Uint8List>> knownIdentities(String userId) async {
    final rows = await (await _db).query('signal_identities',
        columns: ['address', 'identity'], where: 'address LIKE ?', whereArgs: ['$userId.%']);
    return {
      for (final r in rows)
        int.parse((r['address'] as String).split('.').last): r['identity'] as Uint8List,
    };
  }

  /// Llaves nuevas que esperan aceptación, por dispositivo.
  Future<Map<int, Uint8List>> pendingIdentities(String userId) async {
    final rows = await (await _db).query('signal_identities',
        columns: ['address', 'pending_identity'],
        where: 'address LIKE ? AND pending = 1 AND pending_identity IS NOT NULL',
        whereArgs: ['$userId.%']);
    return {
      for (final r in rows)
        int.parse((r['address'] as String).split('.').last): r['pending_identity'] as Uint8List,
    };
  }

  /// Si algún dispositivo de [userId] cambió de llave y espera aceptación.
  Future<bool> hasIdentityChange(String userId, {int? deviceId}) async {
    final rows = await (await _db).query('signal_identities',
        columns: ['pending'],
        where: 'address LIKE ? AND pending = 1',
        whereArgs: [deviceId == null ? '$userId.%' : '$userId.$deviceId']);
    return rows.isNotEmpty;
  }

  /// El usuario aceptó las llaves nuevas: se confía exactamente en esas (las
  /// que vio en el número de seguridad) y se olvidan las sesiones anteriores
  /// de esos dispositivos.
  Future<void> acceptIdentityChange(String userId) async {
    final db = await _db;
    await db.transaction((txn) async {
      final rows = await txn.query('signal_identities',
          columns: ['address', 'pending_identity'],
          where: 'address LIKE ? AND pending = 1',
          whereArgs: ['$userId.%']);
      for (final r in rows) {
        final address = r['address'] as String;
        final pending = r['pending_identity'] as Uint8List?;
        if (pending == null) {
          await txn.delete('signal_identities', where: 'address = ?', whereArgs: [address]);
        } else {
          await txn.update('signal_identities',
              {'identity': pending, 'pending': null, 'pending_identity': null},
              where: 'address = ?', whereArgs: [address]);
        }
        await txn.delete('signal_sessions', where: 'address = ?', whereArgs: [address]);
      }
    });
  }

  // ───────────────────────── Sesiones ─────────────────────────────────

  @override
  Future<SessionRecord?> loadSession(ProtocolAddress address) async {
    final rows = await (await _db).query('signal_sessions',
        columns: ['record'], where: 'address = ?', whereArgs: [addressKey(address)]);
    if (rows.isEmpty) return null;
    return SessionRecord.deserialize(bytes: rows.first['record'] as Uint8List);
  }

  @override
  Future<void> storeSession(ProtocolAddress address, SessionRecord record) async {
    await (await _db).insert(
      'signal_sessions',
      {'address': addressKey(address), 'record': record.serialize()},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  @override
  Future<bool> containsSession(ProtocolAddress address) async =>
      (await loadSession(address)) != null;

  @override
  Future<void> deleteSession(ProtocolAddress address) async {
    await (await _db).delete('signal_sessions',
        where: 'address = ?', whereArgs: [addressKey(address)]);
  }

  @override
  Future<void> deleteAllSessions(String name) async {
    await (await _db).delete('signal_sessions', where: 'address LIKE ?', whereArgs: ['$name.%']);
  }

  @override
  Future<List<int>> getSubDeviceSessions(String name) async {
    final rows = await (await _db).query('signal_sessions',
        columns: ['address'], where: 'address LIKE ?', whereArgs: ['$name.%']);
    return rows
        .map((r) => int.parse((r['address'] as String).split('.').last))
        .where((id) => id != 1)
        .toList();
  }

  // ───────────────────────── Pre-llaves de un solo uso ────────────────

  @override
  Future<PreKeyRecord?> loadPreKey(int preKeyId) async {
    final rows = await (await _db).query('signal_prekeys',
        columns: ['record'], where: 'id = ?', whereArgs: [preKeyId]);
    if (rows.isEmpty) return null;
    return PreKeyRecord.deserialize(bytes: rows.first['record'] as Uint8List);
  }

  @override
  Future<void> storePreKey(int preKeyId, PreKeyRecord record) async {
    await (await _db).insert('signal_prekeys', {'id': preKeyId, 'record': record.serialize()},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  @override
  Future<bool> containsPreKey(int preKeyId) async => (await loadPreKey(preKeyId)) != null;

  @override
  Future<void> removePreKey(int preKeyId) async {
    await (await _db).delete('signal_prekeys', where: 'id = ?', whereArgs: [preKeyId]);
  }

  @override
  Future<List<int>> getAllPreKeyIds() async {
    final rows = await (await _db).query('signal_prekeys', columns: ['id']);
    return rows.map((r) => r['id'] as int).toList();
  }

  // ───────────────────────── Pre-llaves firmadas ──────────────────────

  @override
  Future<SignedPreKeyRecord?> loadSignedPreKey(int signedPreKeyId) async {
    final rows = await (await _db).query('signal_signed_prekeys',
        columns: ['record'], where: 'id = ?', whereArgs: [signedPreKeyId]);
    if (rows.isEmpty) return null;
    return SignedPreKeyRecord.deserialize(bytes: rows.first['record'] as Uint8List);
  }

  @override
  Future<void> storeSignedPreKey(int signedPreKeyId, SignedPreKeyRecord record) async {
    await (await _db).insert(
      'signal_signed_prekeys',
      {
        'id': signedPreKeyId,
        'record': record.serialize(),
        'created_at': DateTime.now().millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  @override
  Future<bool> containsSignedPreKey(int signedPreKeyId) async =>
      (await loadSignedPreKey(signedPreKeyId)) != null;

  @override
  Future<void> removeSignedPreKey(int signedPreKeyId) async {
    await (await _db).delete('signal_signed_prekeys', where: 'id = ?', whereArgs: [signedPreKeyId]);
  }

  @override
  Future<List<int>> getAllSignedPreKeyIds() async {
    final rows = await (await _db).query('signal_signed_prekeys', columns: ['id']);
    return rows.map((r) => r['id'] as int).toList();
  }

  // ───────────────────────── Pre-llaves Kyber (post-cuánticas) ────────
  // Nudge usa solo llaves Kyber de "último recurso" (reutilizables). La tabla
  // signal_kyber_used registra cada acuerdo para rechazar repeticiones.

  @override
  Future<KyberPreKeyRecord?> loadKyberPreKey(int kyberPreKeyId) async {
    final rows = await (await _db).query('signal_kyber_prekeys',
        columns: ['record'], where: 'id = ?', whereArgs: [kyberPreKeyId]);
    if (rows.isEmpty) return null;
    return KyberPreKeyRecord.deserialize(bytes: rows.first['record'] as Uint8List);
  }

  @override
  Future<void> storeKyberPreKey(int kyberPreKeyId, KyberPreKeyRecord record) async {
    await (await _db).insert(
      'signal_kyber_prekeys',
      {'id': kyberPreKeyId, 'record': record.serialize(), 'last_resort': 1},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  @override
  Future<bool> containsKyberPreKey(int kyberPreKeyId) async =>
      (await loadKyberPreKey(kyberPreKeyId)) != null;

  @override
  Future<bool> markKyberPreKeyUsed(
    int kyberPreKeyId,
    int signedPreKeyId,
    PublicKey baseKey,
  ) async {
    final db = await _db;
    final baseKeyBytes = baseKey.serialize();
    // Si ese acuerdo ya se registró, es una repetición: se rechaza.
    return db.transaction((txn) async {
      final seen = await txn.query(
        'signal_kyber_used',
        where: 'kyber_id = ? AND signed_id = ? AND base_key = ?',
        whereArgs: [kyberPreKeyId, signedPreKeyId, baseKeyBytes],
      );
      if (seen.isNotEmpty) return false;
      await txn.insert('signal_kyber_used', {
        'kyber_id': kyberPreKeyId,
        'signed_id': signedPreKeyId,
        'base_key': baseKeyBytes,
      });
      return true;
    });
  }

  @override
  Future<void> removeKyberPreKey(int kyberPreKeyId) async {
    await (await _db).delete('signal_kyber_prekeys', where: 'id = ?', whereArgs: [kyberPreKeyId]);
  }

  @override
  Future<List<int>> getAllKyberPreKeyIds() async {
    final rows = await (await _db).query('signal_kyber_prekeys', columns: ['id']);
    return rows.map((r) => r['id'] as int).toList();
  }

  static bool _sameBytes(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}

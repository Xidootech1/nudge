import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:libsignal/libsignal.dart';
import 'package:nudge/services/local_db_service.dart';
import 'package:nudge/services/signal/signal_service.dart';
import 'package:nudge/services/signal/signal_store.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Varios dispositivos por cuenta: llaves por dispositivo y número de
/// seguridad que cubre a todos.
void main() {
  late Database db;

  setUpAll(() async {
    sqfliteFfiInit();
    await LibSignal.init();
  });

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false));
    await LocalDbService.createSchema(db);
    LocalDbService.debugUserId = 'ana';
    SignalStore.debugUserId = 'ana';
    LocalDbService.instance.debugUseDatabase(db, 'ana');
  });
  tearDown(() => db.close());

  Uint8List key() => Uint8List.fromList(IdentityKeyPair.generate().publicKey);

  test('una llave cambiada en el dispositivo 2 de Beto no toca la del 1', () async {
    final store = SignalStore.instance;
    final k1 = key(), k2 = key(), k2b = key();
    await store.saveIdentity(ProtocolAddress(name: 'beto', deviceId: 1), PublicKey.deserialize(bytes: k1));
    await store.saveIdentity(ProtocolAddress(name: 'beto', deviceId: 2), PublicKey.deserialize(bytes: k2));
    expect((await store.knownIdentities('beto')).keys.toSet(), {1, 2});

    await store.markIdentityChanged('beto', 2, k2b);
    expect(await store.hasIdentityChange('beto'), isTrue);
    expect(await store.hasIdentityChange('beto', deviceId: 1), isFalse);
    expect(await store.hasIdentityChange('beto', deviceId: 2), isTrue);
    expect((await store.pendingIdentities('beto')).keys, [2]);

    await store.acceptIdentityChange('beto');
    final known = await store.knownIdentities('beto');
    expect(known[1], k1);
    expect(known[2], k2b);
    expect(await store.hasIdentityChange('beto'), isFalse);
  });

  test('el número de seguridad es igual en ambos lados y cambia si aparece un dispositivo', () async {
    final ana = [key(), key()];
    final beto = [key()];
    final fromAna = await SignalService.combinedSafetyNumber('ana', ana, 'beto', beto);
    // Beto ve las llaves de Ana en otro orden: da igual.
    final fromBeto = await SignalService.combinedSafetyNumber('beto', beto, 'ana', ana.reversed);
    expect(fromAna, fromBeto);
    expect(fromAna, matches(RegExp(r'^\d{60}$')));

    // El servidor "agrega" un dispositivo falso a Beto: el número ya no coincide.
    final withFake = await SignalService.combinedSafetyNumber('ana', ana, 'beto', [...beto, key()]);
    expect(withFake, isNot(fromAna));
  });

  test('las sesiones van por dispositivo: 2 dispositivos de Beto, 2 sesiones', () async {
    final store = SignalStore.instance;
    await store.createLocalIdentity();
    final anaId = await store.getIdentityKeyPair();
    final anaAddr = ProtocolAddress(name: 'ana', deviceId: 1);
    final now = BigInt.from(DateTime.now().millisecondsSinceEpoch);
    final sPriv = PrivateKey.generate();
    final sPub = sPriv.getPublicKey();
    final sSig = anaId.sign(message: sPub.serialize());
    await store.storeSignedPreKey(
        7, SignedPreKeyRecord(id: 7, timestamp: now, publicKey: sPub, privateKey: sPriv, signature: sSig));
    final kp = KyberKeyPair.generate();
    final kSig = anaId.sign(message: kp.getPublicKey().serialize());
    await store.storeKyberPreKey(9, KyberPreKeyRecord.create(id: 9, timestamp: now, keyPair: kp, signature: kSig));

    Future<CiphertextMessage> betoDeviceSays(int device, String text) async {
      final betoAddr = ProtocolAddress(name: 'beto', deviceId: device);
      final sessions = InMemorySessionStore();
      final identity = InMemoryIdentityKeyStore(IdentityKeyPair.generate(), 200 + device);
      await SessionBuilder(localAddress: betoAddr, sessionStore: sessions, identityKeyStore: identity)
          .processPreKeyBundle(
              anaAddr,
              PreKeyBundle(
                registrationId: 111, deviceId: 1, preKeyId: null, preKeyPublic: null,
                signedPreKeyId: 7, signedPreKeyPublic: sPub.serialize(), signedPreKeySignature: sSig,
                identityKey: anaId.publicKey,
                kyberPreKeyId: 9, kyberPreKeyPublic: kp.getPublicKey().serialize(), kyberPreKeySignature: kSig,
              ));
      return SessionCipher(
        localAddress: betoAddr, sessionStore: sessions, identityKeyStore: identity,
        preKeyStore: InMemoryPreKeyStore(), signedPreKeyStore: InMemorySignedPreKeyStore(),
        kyberPreKeyStore: InMemoryKyberPreKeyStore(),
      ).encrypt(anaAddr, Uint8List.fromList(utf8.encode(text)));
    }

    final cipher = SessionCipher(
      localAddress: anaAddr, sessionStore: store, identityKeyStore: store,
      preKeyStore: store, signedPreKeyStore: store, kyberPreKeyStore: store,
    );
    // Cada dispositivo de Beto tiene su propia llave: ninguno "cambia" la del otro.
    final fromPhone = await betoDeviceSays(1, 'desde el teléfono');
    final fromTablet = await betoDeviceSays(2, 'desde la tablet');
    expect(utf8.decode(await cipher.decrypt(ProtocolAddress(name: 'beto', deviceId: 1), fromPhone)),
        'desde el teléfono');
    expect(utf8.decode(await cipher.decrypt(ProtocolAddress(name: 'beto', deviceId: 2), fromTablet)),
        'desde la tablet');
    expect((await store.knownIdentities('beto')).length, 2);
    expect(await store.hasIdentityChange('beto'), isFalse);
  });
}

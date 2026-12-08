import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:libsignal/libsignal.dart';
import 'package:nudge/services/local_db_service.dart';
import 'package:nudge/services/signal/signal_store.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Pruebas del código de Nudge (no solo de la librería): bóveda local,
/// cambio de llave de un contacto que reinstaló, dibujos pendientes y fechas.
void main() {
  late Database db;

  setUpAll(() async {
    sqfliteFfiInit();
    await LibSignal.init();
  });

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await LocalDbService.createSchema(db);
    LocalDbService.debugUserId = 'ana';
    SignalStore.debugUserId = 'ana';
    LocalDbService.instance.debugUseDatabase(db, 'ana');
  });

  tearDown(() async => db.close());

  group('fechas', () {
    test('hora local y UTC quedan en el mismo formato y ordenan bien', () {
      // Beto escribió a las 15:00 de México; Ana contestó a las 15:01.
      final received = normalizeStamp('2026-12-08T21:00:00.123456+00:00');
      final mine = normalizeStamp('2026-12-08T15:01:00.000-06:00');
      expect(received, '2026-12-08T21:00:00.123456Z');
      expect(mine.compareTo(received), greaterThan(0));
      expect(utcStamp(DateTime.utc(2026, 1, 2, 3, 4, 5)), '2026-01-02T03:04:05.000000Z');
    });

    test('la migración a v4 normaliza fechas viejas y agrega columnas', () async {
      final old = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
          options: OpenDatabaseOptions(singleInstance: false));
      await old.execute('CREATE TABLE messages (id TEXT PRIMARY KEY, peer_id TEXT NOT NULL, '
          'sender_id TEXT NOT NULL, msg_type TEXT NOT NULL, content TEXT NOT NULL, '
          'local_media_path TEXT, is_mine INTEGER NOT NULL, is_read INTEGER NOT NULL DEFAULT 1, '
          'created_at TEXT NOT NULL)');
      await old.execute('CREATE TABLE signal_identities (address TEXT PRIMARY KEY, '
          'identity BLOB NOT NULL, pending INTEGER)');
      await old.insert('messages', {
        'id': 'm1', 'peer_id': 'beto', 'sender_id': 'beto', 'msg_type': 'text',
        'content': 'hola', 'is_mine': 0, 'created_at': '2026-12-08T21:00:00.5+00:00',
      });
      await LocalDbService.upgradeSchema(old, 3, 4);
      final row = (await old.query('messages')).single;
      expect(row['created_at'], '2026-12-08T21:00:00.500000Z');
      expect(row.containsKey('media_remote'), isTrue);
      await old.insert('media', {'message_id': 'm1', 'data': Uint8List(1)});
      await old.close();
    });
  });

  group('dibujos', () {
    test('un dibujo pendiente sobrevive hasta descargarse', () async {
      final vault = LocalDbService.instance;
      await vault.saveMessage(
        id: 'd1', peerId: 'beto', senderId: 'beto', msgType: 'drawing',
        content: '[Dibujo]', isMine: false, createdAt: utcStamp(DateTime.now()),
        pendingMedia: const PendingMedia('d1', 'ana/beto/1.enc', 'k', 'n'),
      );
      // Se cortó la red: el mensaje ya está guardado y el dibujo queda en cola.
      expect((await vault.getMessages('beto')).single.mediaPending, isTrue);
      expect((await vault.getPendingMedia()).single.remotePath, 'ana/beto/1.enc');

      await vault.completeMedia('d1', Uint8List.fromList([1, 2, 3]));
      expect(await vault.getMedia('d1'), [1, 2, 3]);
      expect(await vault.getPendingMedia(), isEmpty);
      expect(await vault.isMediaPending('d1'), isFalse);
    });

    test('un dibujo perdido deja de reintentarse', () async {
      final vault = LocalDbService.instance;
      await vault.saveMessage(
        id: 'd2', peerId: 'beto', senderId: 'beto', msgType: 'drawing',
        content: '[Dibujo]', isMine: false, createdAt: utcStamp(DateTime.now()),
        pendingMedia: const PendingMedia('d2', 'x', 'k', 'n'),
      );
      await vault.completeMedia('d2', null);
      expect(await vault.getPendingMedia(), isEmpty);
      expect(await vault.getMedia('d2'), isNull);
    });
  });

  test('Beto reinstala: su llave nueva espera aprobación y el número de seguridad usa la nueva',
      () async {
    final store = SignalStore.instance;
    await store.createLocalIdentity();
    final anaAddr = ProtocolAddress(name: 'ana', deviceId: 1);
    final betoAddr = ProtocolAddress(name: 'beto', deviceId: 1);
    final anaId = await store.getIdentityKeyPair();

    // Llaves públicas de Ana, como las publicaría en Supabase.
    final now = BigInt.from(DateTime.now().millisecondsSinceEpoch);
    final sPriv = PrivateKey.generate();
    final sPub = sPriv.getPublicKey();
    final sSig = anaId.sign(message: sPub.serialize());
    await store.storeSignedPreKey(7, SignedPreKeyRecord(
        id: 7, timestamp: now, publicKey: sPub, privateKey: sPriv, signature: sSig));
    final kp = KyberKeyPair.generate();
    final kSig = anaId.sign(message: kp.getPublicKey().serialize());
    await store.storeKyberPreKey(9, KyberPreKeyRecord.create(id: 9, timestamp: now, keyPair: kp, signature: kSig));

    PreKeyBundle bundle() => PreKeyBundle(
          registrationId: 111, deviceId: 1, preKeyId: null, preKeyPublic: null,
          signedPreKeyId: 7, signedPreKeyPublic: sPub.serialize(), signedPreKeySignature: sSig,
          identityKey: anaId.publicKey,
          kyberPreKeyId: 9, kyberPreKeyPublic: kp.getPublicKey().serialize(), kyberPreKeySignature: kSig,
        );

    Future<CiphertextMessage> betoSays(IdentityKeyPair betoId, String text) async {
      final sessions = InMemorySessionStore();
      final identity = InMemoryIdentityKeyStore(betoId, 222);
      await SessionBuilder(localAddress: betoAddr, sessionStore: sessions, identityKeyStore: identity)
          .processPreKeyBundle(anaAddr, bundle());
      return SessionCipher(
        localAddress: betoAddr, sessionStore: sessions, identityKeyStore: identity,
        preKeyStore: InMemoryPreKeyStore(), signedPreKeyStore: InMemorySignedPreKeyStore(),
        kyberPreKeyStore: InMemoryKyberPreKeyStore(),
      ).encrypt(anaAddr, Uint8List.fromList(utf8.encode(text)));
    }

    final anaCipher = SessionCipher(
      localAddress: anaAddr, sessionStore: store, identityKeyStore: store,
      preKeyStore: store, signedPreKeyStore: store, kyberPreKeyStore: store,
    );

    final beto1 = IdentityKeyPair.generate();
    final first = await betoSays(beto1, 'hola');
    expect(utf8.decode(await anaCipher.decrypt(betoAddr, first)), 'hola');

    // Beto reinstala: llave nueva. La bóveda de Ana debe rechazarla…
    final beto2 = IdentityKeyPair.generate();
    final second = await betoSays(beto2, 'soy yo otra vez');
    await expectLater(
      anaCipher.decrypt(betoAddr, second),
      throwsA(isA<LibSignalException>()
          .having((e) => e.code, 'code', LibSignalErrorCode.untrustedIdentity)),
    );

    // …y guardar como pendiente exactamente la llave que vino en el mensaje.
    final presented = PreKeySignalMessage.deserialize(data: second.ciphertext).identityKey();
    expect(presented, beto2.publicKey);
    await store.markIdentityChanged('beto', Uint8List.fromList(presented));
    expect(await store.hasIdentityChange('beto'), isTrue);
    expect((await store.getIdentity(betoAddr))!.serialize(), beto1.publicKey);
    expect((await store.pendingIdentity('beto'))!.serialize(), beto2.publicKey);

    // Al aceptar se confía en esa llave y el mensaje que esperaba ya se abre.
    await store.acceptIdentityChange('beto');
    expect(await store.hasIdentityChange('beto'), isFalse);
    expect((await store.getIdentity(betoAddr))!.serialize(), beto2.publicKey);
    expect(utf8.decode(await anaCipher.decrypt(betoAddr, second)), 'soy yo otra vez');

    // Otra llave distinta (un intruso) vuelve a quedar bloqueada.
    final intruder = await betoSays(IdentityKeyPair.generate(), 'falso');
    await expectLater(anaCipher.decrypt(betoAddr, intruder), throwsA(isA<LibSignalException>()));
  });

  test('cada cuenta tiene su propia identidad Signal', () async {
    final store = SignalStore.instance;
    await store.createLocalIdentity();
    final anaKey = (await store.getIdentityKeyPair()).publicKey;
    SignalStore.debugUserId = 'carla';
    expect(await store.hasLocalIdentity(), isFalse);
    await store.createLocalIdentity();
    expect((await store.getIdentityKeyPair()).publicKey, isNot(anaKey));
    SignalStore.debugUserId = 'ana';
    expect((await store.getIdentityKeyPair()).publicKey, anaKey);
  });
}

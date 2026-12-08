import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:libsignal/libsignal.dart';

/// Reproduce el flujo de SignalService con almacenes en memoria: publicar
/// llaves como base64 (igual que en Supabase), armar el paquete y conversar.
void main() {
  setUpAll(() async => LibSignal.init());

  Map<String, dynamic> publish(IdentityKeyPair id, int regId, InMemorySignedPreKeyStore spks,
      InMemoryKyberPreKeyStore kpks, InMemoryPreKeyStore pks) {
    final now = BigInt.from(DateTime.now().millisecondsSinceEpoch);
    final sPriv = PrivateKey.generate();
    final sPub = sPriv.getPublicKey();
    final sSig = id.sign(message: sPub.serialize());
    spks.storeSignedPreKey(7, SignedPreKeyRecord(id: 7, timestamp: now, publicKey: sPub, privateKey: sPriv, signature: sSig));
    final kp = KyberKeyPair.generate();
    final kPub = kp.getPublicKey().serialize();
    final kSig = id.sign(message: kPub);
    kpks.storeKyberPreKey(9, KyberPreKeyRecord.create(id: 9, timestamp: now, keyPair: kp, signature: kSig));
    final pPriv = PrivateKey.generate();
    final pPub = pPriv.getPublicKey();
    pks.storePreKey(11, PreKeyRecord(id: 11, publicKey: pPub, privateKey: pPriv));
    return {
      'registration_id': regId,
      'device_id': 1,
      'identity_key': base64Encode(id.publicKey),
      'signed_prekey_id': 7,
      'signed_prekey': base64Encode(sPub.serialize()),
      'signed_prekey_sig': base64Encode(sSig),
      'kyber_prekey_id': 9,
      'kyber_prekey': base64Encode(kPub),
      'kyber_prekey_sig': base64Encode(kSig),
      'prekey_id': 11,
      'prekey': base64Encode(pPub.serialize()),
    };
  }

  test('Ana y Beto conversan con Signal usando el paquete publicado en base64', () async {
    final anaAddr = ProtocolAddress(name: 'ana', deviceId: 1);
    final betoAddr = ProtocolAddress(name: 'beto', deviceId: 1);

    final anaId = IdentityKeyPair.generate();
    final anaSessions = InMemorySessionStore();
    final anaIdentity = InMemoryIdentityKeyStore(anaId, 111);

    final betoId = IdentityKeyPair.generate();
    final betoSessions = InMemorySessionStore();
    final betoIdentity = InMemoryIdentityKeyStore(betoId, 222);
    final betoSpk = InMemorySignedPreKeyStore();
    final betoKpk = InMemoryKyberPreKeyStore();
    final betoPk = InMemoryPreKeyStore();
    final raw = publish(betoId, 222, betoSpk, betoKpk, betoPk);

    final bundle = PreKeyBundle(
      registrationId: raw['registration_id'] as int,
      deviceId: raw['device_id'] as int,
      preKeyId: raw['prekey_id'] as int?,
      preKeyPublic: base64Decode(raw['prekey'] as String),
      signedPreKeyId: raw['signed_prekey_id'] as int,
      signedPreKeyPublic: base64Decode(raw['signed_prekey'] as String),
      signedPreKeySignature: base64Decode(raw['signed_prekey_sig'] as String),
      identityKey: base64Decode(raw['identity_key'] as String),
      kyberPreKeyId: raw['kyber_prekey_id'] as int,
      kyberPreKeyPublic: base64Decode(raw['kyber_prekey'] as String),
      kyberPreKeySignature: base64Decode(raw['kyber_prekey_sig'] as String),
    );
    await SessionBuilder(localAddress: anaAddr, sessionStore: anaSessions, identityKeyStore: anaIdentity)
        .processPreKeyBundle(betoAddr, bundle);

    final anaCipher = SessionCipher(
      localAddress: anaAddr, sessionStore: anaSessions, identityKeyStore: anaIdentity,
      preKeyStore: InMemoryPreKeyStore(), signedPreKeyStore: InMemorySignedPreKeyStore(),
      kyberPreKeyStore: InMemoryKyberPreKeyStore(),
    );
    final betoCipher = SessionCipher(
      localAddress: betoAddr, sessionStore: betoSessions, identityKeyStore: betoIdentity,
      preKeyStore: betoPk, signedPreKeyStore: betoSpk, kyberPreKeyStore: betoKpk,
    );

    final first = await anaCipher.encrypt(betoAddr, Uint8List.fromList(utf8.encode('{"b":"hola"}')));
    expect(first.type.value, 3);
    // Viaja como base64 + marca 'sig:3', igual que en pending_messages.
    final wire = base64Encode(first.ciphertext);
    final clear = await betoCipher.decrypt(
      anaAddr, CiphertextMessage.fromRaw(messageType: 3, ciphertext: base64Decode(wire)));
    expect(utf8.decode(clear), '{"b":"hola"}');

    final reply = await betoCipher.encrypt(anaAddr, Uint8List.fromList(utf8.encode('{"b":"qué tal"}')));
    expect(reply.type.value, 2);
    final clear2 = await anaCipher.decrypt(betoAddr, reply);
    expect(utf8.decode(clear2), '{"b":"qué tal"}');

    // Repetir un mensaje se rechaza.
    await expectLater(
      betoCipher.decrypt(anaAddr, CiphertextMessage.fromRaw(messageType: 3, ciphertext: base64Decode(wire))),
      throwsA(isA<LibSignalException>()),
    );

    final fp = Fingerprint(
      iterations: 5200, version: 2,
      localIdentifier: utf8.encode('ana'), localPublicKey: anaId.publicKey,
      remoteIdentifier: utf8.encode('beto'), remotePublicKey: betoId.publicKey,
    ).displayString();
    final fp2 = Fingerprint(
      iterations: 5200, version: 2,
      localIdentifier: utf8.encode('beto'), localPublicKey: betoId.publicKey,
      remoteIdentifier: utf8.encode('ana'), remotePublicKey: anaId.publicKey,
    ).displayString();
    expect(fp, fp2);
    expect(fp.replaceAll(RegExp(r'\D'), '').length, 60);
  });
}

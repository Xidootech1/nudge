import 'dart:convert';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class EncryptedTextPayload {
  final String ciphertext;
  final String nonce;

  const EncryptedTextPayload({
    required this.ciphertext,
    required this.nonce,
  });
}

class EncryptedBytesPayload {
  final Uint8List bytes;
  final String nonce;

  const EncryptedBytesPayload({
    required this.bytes,
    required this.nonce,
  });
}

/// Archivo cifrado con una llave de un solo uso.
class EncryptedFile {
  final Uint8List bytes;
  final String keyBase64;
  final String nonceBase64;

  const EncryptedFile({required this.bytes, required this.keyBase64, required this.nonceBase64});
}

/// Cifrado heredado (X25519 estático). Los mensajes nuevos usan Signal
/// (`signal/signal_service.dart`); esto queda para leer mensajes antiguos y
/// para cifrar archivos con llaves aleatorias.
class CryptoService {
  static const _privKeyStorage = 'nudge_x25519_private_key';
  final _storage = const FlutterSecureStorage();
  final _keyExchange = X25519();
  final _cipher = Chacha20.poly1305Aead();

  Future<String> getOrCreatePublicKey() async {
    final existing = await _storage.read(key: _privKeyStorage);
    SimpleKeyPair keyPair;

    if (existing != null) {
      keyPair = await _keyExchange.newKeyPairFromSeed(base64Decode(existing));
    } else {
      keyPair = await _keyExchange.newKeyPair();
      final privBytes = await keyPair.extractPrivateKeyBytes();
      await _storage.write(
        key: _privKeyStorage,
        value: base64Encode(privBytes),
      );
    }

    final pubKey = await keyPair.extractPublicKey();
    return base64Encode(pubKey.bytes);
  }

  Future<SecretKey> _deriveSharedKey(String remotePublicKeyBase64) async {
    final privBase64 = await _storage.read(key: _privKeyStorage);
    if (privBase64 == null) {
      throw StateError('No existe llave privada en este dispositivo.');
    }

    final myKeyPair = await _keyExchange.newKeyPairFromSeed(
      base64Decode(privBase64),
    );
    final remotePubKey = SimplePublicKey(
      base64Decode(remotePublicKeyBase64),
      type: KeyPairType.x25519,
    );

    return _keyExchange.sharedSecretKey(
      keyPair: myKeyPair,
      remotePublicKey: remotePubKey,
    );
  }

  Future<EncryptedTextPayload> encryptText({
    required String plainText,
    required String remotePublicKeyBase64,
  }) async {
    final secretKey = await _deriveSharedKey(remotePublicKeyBase64);
    final secretBox = await _cipher.encrypt(
      utf8.encode(plainText),
      secretKey: secretKey,
    );

    final combined = Uint8List.fromList([
      ...secretBox.cipherText,
      ...secretBox.mac.bytes,
    ]);

    return EncryptedTextPayload(
      ciphertext: base64Encode(combined),
      nonce: base64Encode(secretBox.nonce),
    );
  }

  Future<String> decryptText({
    required String ciphertextBase64,
    required String nonceBase64,
    required String senderPublicKeyBase64,
  }) async {
    final secretKey = await _deriveSharedKey(senderPublicKeyBase64);
    final combined = base64Decode(ciphertextBase64);
    final nonce = base64Decode(nonceBase64);

    final cipherBytes = combined.sublist(0, combined.length - 16);
    final macBytes = combined.sublist(combined.length - 16);

    final secretBox = SecretBox(cipherBytes, nonce: nonce, mac: Mac(macBytes));
    final clearBytes = await _cipher.decrypt(secretBox, secretKey: secretKey);
    return utf8.decode(clearBytes);
  }

  Future<EncryptedBytesPayload> encryptBytes({
    required Uint8List data,
    required String remotePublicKeyBase64,
  }) async {
    final secretKey = await _deriveSharedKey(remotePublicKeyBase64);
    final secretBox = await _cipher.encrypt(data, secretKey: secretKey);

    return EncryptedBytesPayload(
      bytes: Uint8List.fromList([...secretBox.cipherText, ...secretBox.mac.bytes]),
      nonce: base64Encode(secretBox.nonce),
    );
  }

  Future<Uint8List> decryptBytes({
    required Uint8List encryptedData,
    required String nonceBase64,
    required String senderPublicKeyBase64,
  }) async {
    final secretKey = await _deriveSharedKey(senderPublicKeyBase64);
    final cipherBytes = encryptedData.sublist(0, encryptedData.length - 16);
    final macBytes = encryptedData.sublist(encryptedData.length - 16);

    final secretBox = SecretBox(
      cipherBytes,
      nonce: base64Decode(nonceBase64),
      mac: Mac(macBytes),
    );
    final clearBytes = await _cipher.decrypt(secretBox, secretKey: secretKey);
    return Uint8List.fromList(clearBytes);
  }

  /// Cifra un archivo con una llave aleatoria nueva (ChaCha20-Poly1305).
  Future<EncryptedFile> encryptWithRandomKey(Uint8List data) async {
    final secretKey = await _cipher.newSecretKey();
    final secretBox = await _cipher.encrypt(data, secretKey: secretKey);
    return EncryptedFile(
      bytes: Uint8List.fromList([...secretBox.cipherText, ...secretBox.mac.bytes]),
      keyBase64: base64Encode(await secretKey.extractBytes()),
      nonceBase64: base64Encode(secretBox.nonce),
    );
  }

  Future<Uint8List> decryptWithKey({
    required Uint8List encryptedData,
    required String keyBase64,
    required String nonceBase64,
  }) async {
    final cipherBytes = encryptedData.sublist(0, encryptedData.length - 16);
    final macBytes = encryptedData.sublist(encryptedData.length - 16);
    final clear = await _cipher.decrypt(
      SecretBox(cipherBytes, nonce: base64Decode(nonceBase64), mac: Mac(macBytes)),
      secretKey: SecretKey(base64Decode(keyBase64)),
    );
    return Uint8List.fromList(clear);
  }
}

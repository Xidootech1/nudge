import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Archivo cifrado con una llave de un solo uso.
class EncryptedFile {
  final Uint8List bytes;
  final String keyBase64;
  final String nonceBase64;

  const EncryptedFile({
    required this.bytes,
    required this.keyBase64,
    required this.nonceBase64,
  });
}

/// Cifrado de archivos (dibujos, fotos). La llave de cada archivo viaja dentro
/// del mensaje de Signal, así que solo el destinatario puede abrirlo.
class CryptoService {
  final _cipher = Chacha20.poly1305Aead();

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
    if (encryptedData.length < 16) throw const FormatException('Archivo incompleto');
    final cipherBytes = encryptedData.sublist(0, encryptedData.length - 16);
    final macBytes = encryptedData.sublist(encryptedData.length - 16);
    final clear = await _cipher.decrypt(
      SecretBox(cipherBytes, nonce: base64Decode(nonceBase64), mac: Mac(macBytes)),
      secretKey: SecretKey(base64Decode(keyBase64)),
    );
    return Uint8List.fromList(clear);
  }
}

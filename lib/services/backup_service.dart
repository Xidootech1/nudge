import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:cryptography/cryptography.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';
import 'local_db_service.dart';

class BackupService {
  BackupService._();
  static final BackupService instance = BackupService._();

  static const _privKeyStorage = 'nudge_x25519_private_key';
  final _secureStorage = const FlutterSecureStorage();
  final _cipher = Chacha20.poly1305Aead();

  Future<SecretKey> _derivePasswordKey(String password, List<int> salt) async {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: 100000,
      bits: 256,
    );
    return pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode(password)),
      nonce: salt,
    );
  }

  /// Exporta mensajes + llave privada cifrados con contraseña y abre el selector nativo.
  Future<void> exportEncryptedBackup(String password) async {
    if (password.length < 6) {
      throw Exception('Usa una contraseña de al menos 6 caracteres para proteger tu respaldo.');
    }

    final db = await LocalDbService.instance.database;
    final rows = await db.query('messages', orderBy: 'created_at ASC');
    final privKey = await _secureStorage.read(key: _privKeyStorage);

    final payload = jsonEncode({
      'app': 'nudge',
      'exported_at': DateTime.now().toIso8601String(),
      'private_key': privKey,
      'messages': rows,
    });

    final random = Random.secure();
    final salt = List<int>.generate(16, (_) => random.nextInt(256));
    final secretKey = await _derivePasswordKey(password, salt);

    final secretBox = await _cipher.encrypt(
      utf8.encode(payload),
      secretKey: secretKey,
    );

    final combined = Uint8List.fromList([
      ...secretBox.cipherText,
      ...secretBox.mac.bytes,
    ]);

    final envelope = jsonEncode({
      'version': 1,
      'salt': base64Encode(salt),
      'nonce': base64Encode(secretBox.nonce),
      'ciphertext': base64Encode(combined),
    });

    final tempDir = await getTemporaryDirectory();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final filePath = p.join(tempDir.path, 'respaldo_$stamp.nudgebackup');
    await File(filePath).writeAsString(envelope);

    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(filePath)],
        text: 'Copia de seguridad cifrada de Nudge',
      ),
    );
  }

 /// Selecciona un archivo .nudgebackup, lo descifra con la contraseña y restaura todo.
  Future<int> importEncryptedBackup(String password) async {
    final result = await FilePicker.pickFiles(type: FileType.any);
    if (result == null || result.isEmpty || result.single.path == null) {
      return -1; // Cancelado por el usuario
    }

    final filePath = result.single.path!;
    if (!filePath.toLowerCase().endsWith('.nudgebackup')) {
      throw Exception('Selecciona un archivo válido con extensión .nudgebackup');
    }

    final raw = await File(filePath).readAsString();
    final envelope = jsonDecode(raw) as Map<String, dynamic>;

    final salt = base64Decode(envelope['salt'] as String);
    final nonce = base64Decode(envelope['nonce'] as String);
    final combined = base64Decode(envelope['ciphertext'] as String);

    final cipherBytes = combined.sublist(0, combined.length - 16);
    final macBytes = combined.sublist(combined.length - 16);

    final secretKey = await _derivePasswordKey(password, salt);
    final secretBox = SecretBox(cipherBytes, nonce: nonce, mac: Mac(macBytes));

    final clearBytes = await _cipher.decrypt(secretBox, secretKey: secretKey);
    final data = jsonDecode(utf8.decode(clearBytes)) as Map<String, dynamic>;

    final savedPrivKey = data['private_key'] as String?;
    if (savedPrivKey != null && savedPrivKey.isNotEmpty) {
      await _secureStorage.write(key: _privKeyStorage, value: savedPrivKey);
    }

    final db = await LocalDbService.instance.database;
    final messages = (data['messages'] as List<dynamic>);

    for (final item in messages) {
      final row = item as Map<String, dynamic>;
      await db.insert(
        'messages',
        {
          'id': row['id'],
          'peer_id': row['peer_id'],
          'sender_id': row['sender_id'],
          'msg_type': row['msg_type'],
          'content': row['content'],
          'local_media_path': row['local_media_path'],
          'is_mine': row['is_mine'],
          'created_at': row['created_at'],
        },
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }

    return messages.length;
  }
}
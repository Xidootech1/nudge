import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';
import 'local_db_service.dart';
import 'app_lock_service.dart';

/// Cómo se protege un respaldo.
enum BackupProtection { recoveryKey, password }

/// Dónde se deja el respaldo: un archivo en una carpeta que elige la persona
/// (sobrevive a desinstalar la app) o en otra app (Drive, correo…).
enum BackupDestination { file, share }

/// El respaldo es de otra cuenta de Nudge: no se mezcla con esta.
class WrongAccountBackupException implements Exception {
  const WrongAccountBackupException();
  @override
  String toString() =>
      'Este respaldo es de otra cuenta de Nudge. Inicia sesión con esa cuenta para restaurarlo.';
}

/// Qué pasó con el respaldo. [cancelled]: no quedó guardado en ningún lado.
enum BackupExportResult { saved, cancelled }

/// Respaldos cifrados `.nudgebackup`.
///
/// Versión 2 (actual):
/// - **Clave de recuperación** (recomendado): 256 bits aleatorios generados por
///   la app. Imposible de adivinar por fuerza bruta. Se deriva con HKDF-SHA256.
/// - **Contraseña**: se deriva con Argon2id (memoria alta, resistente a GPUs).
/// - Solo contiene mensajes. Las llaves de Signal NO se respaldan: restaurar
///   una sesión vieja reutilizaría llaves ya usadas. Tras restaurar en otro
///   teléfono, tus contactos verán que tu número de seguridad cambió.
///
/// Versión 1 (heredada): PBKDF2 con 100,000 iteraciones. Solo se lee.
class BackupService {
  BackupService._();
  static final BackupService instance = BackupService._();

  static const _minPasswordLength = 12;
  final _cipher = Chacha20.poly1305Aead();

  // ───────────── Clave de recuperación ─────────────

  static const _alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

  /// Genera una clave nueva: 52 caracteres en grupos de 4 (256 bits).
  String generateRecoveryKey() {
    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    final encoded = _base32(bytes);
    return [
      for (var i = 0; i < encoded.length; i += 4) encoded.substring(i, min(i + 4, encoded.length)),
    ].join('-');
  }

  static String _base32(List<int> bytes) {
    final out = StringBuffer();
    var buffer = 0;
    var bits = 0;
    for (final b in bytes) {
      buffer = (buffer << 8) | b;
      bits += 8;
      while (bits >= 5) {
        out.write(_alphabet[(buffer >> (bits - 5)) & 31]);
        bits -= 5;
      }
    }
    if (bits > 0) out.write(_alphabet[(buffer << (5 - bits)) & 31]);
    return out.toString();
  }

  static List<int>? _decodeRecoveryKey(String input) {
    final clean = input.toUpperCase().replaceAll(RegExp('[^A-Z2-7]'), '');
    if (clean.length != 52) return null;
    final out = <int>[];
    var buffer = 0;
    var bits = 0;
    for (final ch in clean.split('')) {
      buffer = (buffer << 5) | _alphabet.indexOf(ch);
      bits += 5;
      if (bits >= 8) {
        out.add((buffer >> (bits - 8)) & 0xFF);
        bits -= 8;
      }
    }
    return out.length >= 32 ? out.sublist(0, 32) : null;
  }

  /// `true` si el texto tiene forma de clave de recuperación.
  bool looksLikeRecoveryKey(String input) => _decodeRecoveryKey(input) != null;

  // ───────────── Derivación de llaves ─────────────

  Future<SecretKey> _keyFromRecoveryKey(List<int> raw, List<int> salt) {
    return Hkdf(hmac: Hmac.sha256(), outputLength: 32).deriveKey(
      secretKey: SecretKey(raw),
      nonce: salt,
      info: utf8.encode('nudge-backup-v2'),
    );
  }

  /// Argon2id con parámetros recomendados por OWASP (19 MiB, 2 pasadas).
  /// Corre en otro isolate para no congelar la pantalla.
  static Future<SecretKey> _keyFromPassword(String password, List<int> salt) async {
    final bytes = await Isolate.run(() async {
      final key = await Argon2id(
        parallelism: 1,
        memory: 19456,
        iterations: 2,
        hashLength: 32,
      ).deriveKey(secretKey: SecretKey(utf8.encode(password)), nonce: salt);
      return key.extractBytes();
    });
    return SecretKey(bytes);
  }

  Future<SecretKey> _legacyPbkdf2(String password, List<int> salt) {
    return Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: 100000, bits: 256)
        .deriveKey(secretKey: SecretKey(utf8.encode(password)), nonce: salt);
  }

  // ───────────── Exportar ─────────────

  /// [secret] es la clave de recuperación (de [generateRecoveryKey]) o una
  /// contraseña de al menos 12 caracteres.
  Future<BackupExportResult> exportEncryptedBackup({
    required BackupProtection protection,
    required String secret,
    required BackupDestination destination,
  }) async {
    final envelope = await buildEnvelope(protection: protection, secret: secret);
    return _deliver(envelope, destination);
  }

  /// El respaldo cifrado, como texto. Separado de [exportEncryptedBackup]
  /// para poder probarlo.
  @visibleForTesting
  Future<String> buildEnvelope({
    required BackupProtection protection,
    required String secret,
    @visibleForTesting bool includeOwner = true, // falso = como las versiones anteriores
  }) async {
    final random = Random.secure();
    final salt = List<int>.generate(16, (_) => random.nextInt(256));

    final SecretKey secretKey;
    final String kdf;
    if (protection == BackupProtection.recoveryKey) {
      final raw = _decodeRecoveryKey(secret);
      if (raw == null) throw Exception('Clave de recuperación no válida.');
      secretKey = await _keyFromRecoveryKey(raw, salt);
      kdf = 'hkdf-recovery-key';
    } else {
      if (secret.length < _minPasswordLength) {
        throw Exception('Usa una contraseña de al menos $_minPasswordLength caracteres.');
      }
      secretKey = await _keyFromPassword(secret, salt);
      kdf = 'argon2id-19m-2';
    }

    final db = await LocalDbService.instance.database;
    // Lo temporal (mensajes con temporizador y fotos de una vez) nunca entra
    // en un respaldo: si no, sobreviviría a su borrado.
    const keep = 'expire_secs IS NULL AND view_secs IS NULL';
    final rows = await db.query('messages', where: keep, orderBy: 'created_at ASC');
    // Los dibujos viajan dentro del respaldo (cifrado), no como rutas.
    final media = await db.rawQuery(
        'SELECT media.* FROM media JOIN messages ON messages.id = media.message_id WHERE $keep');
    final payload = jsonEncode({
      'app': 'nudge',
      // De quién es: restaurarlo en otra cuenta mezclaría conversaciones ajenas.
      if (includeOwner) 'owner': LocalDbService.instance.currentUserId,
      'exported_at': DateTime.now().toUtc().toIso8601String(),
      'messages': rows,
      'media': [
        for (final m in media)
          {'id': m['message_id'], 'data': base64Encode(m['data'] as List<int>)},
      ],
    });

    final secretBox = await _cipher.encrypt(utf8.encode(payload), secretKey: secretKey);
    return jsonEncode({
      'version': 2,
      'kdf': kdf,
      'salt': base64Encode(salt),
      'nonce': base64Encode(secretBox.nonce),
      'ciphertext': base64Encode([...secretBox.cipherText, ...secretBox.mac.bytes]),
    });
  }

  Future<BackupExportResult> _deliver(String envelope, BackupDestination destination) async {
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final name = 'respaldo_nudge_${now.year}-${two(now.month)}-${two(now.day)}_${two(now.hour)}${two(now.minute)}.nudgebackup';

    if (destination == BackupDestination.file) {
      final uri = await AppLockService.instance.whileAway(() => FilePicker.saveFile(
        fileName: name,
        bytes: Uint8List.fromList(utf8.encode(envelope)),
        dialogTitle: 'Guardar respaldo de Nudge',
      ));
      return uri == null ? BackupExportResult.cancelled : BackupExportResult.saved;
    }

    final tempDir = await getTemporaryDirectory();
    final file = File(p.join(tempDir.path, name));
    await file.writeAsString(envelope);
    try {
      final result = await AppLockService.instance.whileAway(() => SharePlus.instance.share(
        ShareParams(files: [XFile(file.path)], text: 'Copia de seguridad cifrada de Nudge'),
      ));
      // Cerrar el menú sin elegir una app no guarda nada: hay que decirlo.
      return result.status == ShareResultStatus.dismissed
          ? BackupExportResult.cancelled
          : BackupExportResult.saved;
    } finally {
      // No dejar copias sueltas en la carpeta temporal.
      if (await file.exists()) await file.delete();
    }
  }

  // ───────────── Importar ─────────────

  /// Devuelve cuántos mensajes se restauraron, o -1 si se canceló.
  Future<int> importEncryptedBackup(String secret) async {
    final result = await AppLockService.instance.whileAway(() => FilePicker.pickFiles(type: FileType.any));
    if (result.isEmpty || result.single.path == null) {
      return -1;
    }

    final filePath = result.single.path!;
    if (!filePath.toLowerCase().endsWith('.nudgebackup')) {
      throw Exception('Selecciona un archivo válido con extensión .nudgebackup');
    }

    return restoreEnvelope(await File(filePath).readAsString(), secret);
  }

  /// Descifra y restaura un respaldo. Solo en la cuenta que lo creó.
  @visibleForTesting
  Future<int> restoreEnvelope(String envelopeText, String secret) async {
    final envelope = jsonDecode(envelopeText) as Map<String, dynamic>;
    final version = (envelope['version'] as int?) ?? 1;
    final salt = base64Decode(envelope['salt'] as String);
    final nonce = base64Decode(envelope['nonce'] as String);
    final combined = base64Decode(envelope['ciphertext'] as String);

    final SecretKey secretKey;
    if (version == 1) {
      secretKey = await _legacyPbkdf2(secret, salt);
    } else if (envelope['kdf'] == 'hkdf-recovery-key') {
      final raw = _decodeRecoveryKey(secret);
      if (raw == null) throw Exception('Clave de recuperación no válida.');
      secretKey = await _keyFromRecoveryKey(raw, salt);
    } else if (envelope['kdf'] == 'argon2id-19m-2') {
      secretKey = await _keyFromPassword(secret, salt);
    } else {
      throw Exception('Este respaldo viene de una versión más nueva de Nudge.');
    }

    final secretBox = SecretBox(
      combined.sublist(0, combined.length - 16),
      nonce: nonce,
      mac: Mac(combined.sublist(combined.length - 16)),
    );
    final clearBytes = await _cipher.decrypt(secretBox, secretKey: secretKey);
    final data = jsonDecode(utf8.decode(clearBytes)) as Map<String, dynamic>;

    final messages = data['messages'] as List<dynamic>;
    final media = (data['media'] as List<dynamic>?) ?? const [];
    final me = LocalDbService.instance.currentUserId;
    // Respaldos sin 'owner' (anteriores): el dueño es quien envió los mensajes
    // propios. Si salió de una bóveda ya mezclada puede haber varios: vale si
    // esta cuenta es uno de ellos, y entonces se omiten los ajenos.
    final owner = data['owner'] as String?;
    final senders = {
      for (final m in messages.cast<Map<String, dynamic>>())
        if (m['is_mine'] == 1) m['sender_id'] as String?,
    };
    if (owner != null ? owner != me : senders.isNotEmpty && !senders.contains(me)) {
      throw const WrongAccountBackupException();
    }
    bool foreign(Map<String, dynamic> m) =>
        (m['is_mine'] == 1 && m['sender_id'] != me) || m['peer_id'] == me;

    final db = await LocalDbService.instance.database;
    await db.transaction((txn) async {
      for (final item in messages) {
        final row = item as Map<String, dynamic>;
        if (foreign(row)) continue;
        await txn.insert(
          'messages',
          {
            'id': row['id'],
            'peer_id': row['peer_id'],
            'sender_id': row['sender_id'],
            'msg_type': row['msg_type'],
            'content': row['content'],
            'is_mine': row['is_mine'],
            'is_read': row['is_read'] ?? 1,
            // Respaldos viejos guardaban horas locales mezcladas con UTC.
            'created_at': normalizeStamp(row['created_at'] as String),
            'media_remote': row['media_remote'],
            'media_key': row['media_key'],
            'media_nonce': row['media_nonce'],
            'ref': row['ref'],
            'blur': row['blur'] ?? 0,
            'can_save': row['can_save'] ?? 0,
          },
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }
      for (final item in media) {
        final m = item as Map<String, dynamic>;
        await txn.insert(
          'media',
          {'message_id': m['id'], 'data': base64Decode(m['data'] as String)},
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }
    });

    return messages.cast<Map<String, dynamic>>().where((m) => !foreign(m)).length;
  }
}

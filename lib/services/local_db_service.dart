import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_sqlcipher/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Fecha en UTC con formato fijo (6 decimales), para que ordenar el texto
/// sea lo mismo que ordenar por tiempo.
String utcStamp(DateTime time) {
  final u = time.toUtc();
  String two(int n) => n.toString().padLeft(2, '0');
  final micros = (u.millisecond * 1000 + u.microsecond).toString().padLeft(6, '0');
  return '${u.year.toString().padLeft(4, '0')}-${two(u.month)}-${two(u.day)}'
      'T${two(u.hour)}:${two(u.minute)}:${two(u.second)}.${micros}Z';
}

/// Convierte cualquier fecha guardada (hora local sin zona, o con zona) a [utcStamp].
String normalizeStamp(String raw) {
  final parsed = DateTime.tryParse(raw);
  return parsed == null ? raw : utcStamp(parsed);
}

class LocalMessage {
  final String id;
  final String peerId;
  final String senderId;
  final String msgType;
  final String content;
  final bool isMine;
  final bool isRead;
  final String createdAt;

  /// El dibujo aún se está descargando.
  final bool mediaPending;

  /// Identificador común del mensaje en los dos teléfonos (para "borrar para
  /// ambos"). Los mensajes de versiones anteriores no lo tienen.
  final String? ref;

  /// Segundos de vida tras verse (mensaje temporal) y cuándo se borra.
  final int? expireSecs;
  final String? expiresAt;

  /// Foto temporal: segundos que se puede ver, una sola vez.
  final int? viewSecs;

  /// Foto con miniatura desenfocada en el chat.
  final bool blur;

  /// Quien la envió permite guardarla en el teléfono.
  final bool canSave;

  const LocalMessage({
    required this.id,
    required this.peerId,
    required this.senderId,
    required this.msgType,
    required this.content,
    required this.isMine,
    this.isRead = true,
    required this.createdAt,
    this.mediaPending = false,
    this.ref,
    this.expireSecs,
    this.expiresAt,
    this.viewSecs,
    this.blur = false,
    this.canSave = false,
  });

  bool get isNotice => msgType == 'notice';

  factory LocalMessage.fromRow(Map<String, Object?> row) {
    return LocalMessage(
      id: row['id'] as String,
      peerId: row['peer_id'] as String,
      senderId: row['sender_id'] as String,
      msgType: row['msg_type'] as String,
      content: row['content'] as String,
      isMine: (row['is_mine'] as int) == 1,
      isRead: ((row['is_read'] as int?) ?? 1) == 1,
      createdAt: row['created_at'] as String,
      mediaPending: row['media_remote'] != null,
      ref: row['ref'] as String?,
      expireSecs: row['expire_secs'] as int?,
      expiresAt: row['expires_at'] as String?,
      viewSecs: row['view_secs'] as int?,
      blur: ((row['blur'] as int?) ?? 0) == 1,
      canSave: ((row['can_save'] as int?) ?? 0) == 1,
    );
  }
}

class UnreadCount {
  final String peerId;
  final int count;

  const UnreadCount({required this.peerId, required this.count});
}

/// Dibujo que llegó pero todavía no se pudo descargar.
class PendingMedia {
  final String messageId;
  final String remotePath;
  final String keyBase64;
  final String nonceBase64;

  const PendingMedia(this.messageId, this.remotePath, this.keyBase64, this.nonceBase64);
}

/// Bóveda SQLCipher local. Cada cuenta tiene su propio archivo y su propia
/// llave, así que otra cuenta en el mismo teléfono no ve tus chats.
class LocalDbService {
  LocalDbService._();
  static final LocalDbService instance = LocalDbService._();

  static const schemaVersion = 5;
  static const _legacyDbName = 'nudge_vault.db';
  static const _legacyPassKey = 'nudge_sqlcipher_master_key';
  static const _legacyOwnerKey = 'nudge_signal_owner_v1';

  final _storage = const FlutterSecureStorage();
  Database? _db;
  String? _dbFor;
  Future<Database>? _opening;

  /// Solo para pruebas: cuenta fija sin Supabase.
  @visibleForTesting
  static String? debugUserId;

  String get _uid {
    final id = debugUserId ?? Supabase.instance.client.auth.currentUser?.id;
    if (id == null) throw StateError('No hay sesión iniciada.');
    return id;
  }

  /// La cuenta dueña de la bóveda abierta.
  String get currentUserId => _uid;

  static String _dbName(String uid) => 'nudge_vault_$uid.db';
  static String _passKey(String uid) => 'nudge_sqlcipher_master_key_$uid';

  Future<Database> get database async {
    final uid = _uid;
    if (_db != null && _dbFor == uid) return _db!;
    if (_opening != null && _dbFor == uid) return _opening!;
    await close();
    _dbFor = uid;
    _opening = _open(uid).then((db) {
      _db = db;
      return db;
    }).whenComplete(() => _opening = null);
    return _opening!;
  }

  /// Al cerrar sesión: la próxima cuenta abre su propia bóveda.
  Future<void> close() async {
    final db = _db;
    _db = null;
    _dbFor = null;
    await db?.close();
  }

  @visibleForTesting
  void debugUseDatabase(Database db, String uid) {
    _db = db;
    _dbFor = uid;
  }

  Future<Database> _open(String uid) async {
    final dir = await getDatabasesPath();
    final path = p.join(dir, _dbName(uid));
    await _adoptLegacyVault(dir, path, uid);

    var password = await _storage.read(key: _passKey(uid));
    if (password == null) {
      final random = Random.secure();
      password = base64UrlEncode(List<int>.generate(32, (_) => random.nextInt(256)));
      await _storage.write(key: _passKey(uid), value: password);
    }

    final db = await openDatabase(
      path,
      password: password,
      version: schemaVersion,
      onOpen: (db) async {
        // Cada escritura queda en disco antes de continuar (requisito de Signal).
        await db.rawQuery('PRAGMA synchronous = FULL');
        // Lo borrado (mensajes temporales, fotos vistas) se sobrescribe con
        // ceros en vez de quedar en páginas libres del archivo.
        await db.rawQuery('PRAGMA secure_delete = ON');
      },
      onCreate: (db, _) => createSchema(db),
      onUpgrade: upgradeSchema,
    );
    await _importDrawingFiles(db);
    await purgeForeignMessages(db, uid);
    return db;
  }

  /// Antes se podía restaurar el respaldo de otra cuenta y sus mensajes
  /// quedaban mezclados aquí. Se borra solo lo que seguro es ajeno: mensajes
  /// "propios" que no envió esta cuenta, y conversaciones "con uno mismo"
  /// (las del otro respaldo con esta cuenta). Los mensajes recibidos de un
  /// contacto no se tocan: podrían ser legítimos. Devuelve cuántos se borraron.
  @visibleForTesting
  static Future<int> purgeForeignMessages(Database db, String uid) {
    return db.transaction((txn) async {
      final removed = await txn.delete('messages',
          where: '(is_mine = 1 AND sender_id != ?) OR peer_id = ?', whereArgs: [uid, uid]);
      if (removed > 0) {
        await txn.execute('DELETE FROM media WHERE message_id NOT IN (SELECT id FROM messages)');
      }
      return removed;
    });
  }

  /// La bóveda única de versiones anteriores pasa a la cuenta que la creó.
  Future<void> _adoptLegacyVault(String dir, String path, String uid) async {
    final legacy = File(p.join(dir, _legacyDbName));
    if (await File(path).exists() || !await legacy.exists()) return;
    final owner = await _storage.read(key: _legacyOwnerKey);
    if (owner != null && owner != uid) return;
    final legacyPass = await _storage.read(key: _legacyPassKey);
    if (legacyPass == null) return;
    await _storage.write(key: _passKey(uid), value: legacyPass);
    await legacy.rename(path);
    await _storage.delete(key: _legacyPassKey);
  }

  static Future<void> createSchema(Database db) async {
    await db.execute('''
      CREATE TABLE messages (
        id TEXT PRIMARY KEY,
        peer_id TEXT NOT NULL,
        sender_id TEXT NOT NULL,
        msg_type TEXT NOT NULL,
        content TEXT NOT NULL,
        local_media_path TEXT,
        is_mine INTEGER NOT NULL,
        is_read INTEGER NOT NULL DEFAULT 1,
        created_at TEXT NOT NULL,
        media_remote TEXT,
        media_key TEXT,
        media_nonce TEXT
      )
    ''');
    await db.execute('CREATE INDEX idx_messages_peer ON messages (peer_id, created_at)');
    await _createMediaTable(db);
    await _createSignalTables(db);
    await db.execute('ALTER TABLE signal_identities ADD COLUMN pending_identity BLOB');
    await _addEphemeralColumns(db);
  }

  /// Versión 5: mensajes temporales, fotos temporales y "borrar para ambos".
  static Future<void> _addEphemeralColumns(Database db) async {
    for (final col in const [
      'ref TEXT',
      'expire_secs INTEGER',
      'expires_at TEXT',
      'view_secs INTEGER',
      'blur INTEGER NOT NULL DEFAULT 0',
      'can_save INTEGER NOT NULL DEFAULT 0',
    ]) {
      await db.execute('ALTER TABLE messages ADD COLUMN $col');
    }
    await db.execute('CREATE INDEX IF NOT EXISTS idx_messages_ref ON messages (peer_id, ref)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_messages_expiry ON messages (expires_at)');
    await db.execute(
        'CREATE TABLE IF NOT EXISTS chat_settings (peer_id TEXT PRIMARY KEY, expire_secs INTEGER)');
  }

  static Future<void> upgradeSchema(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await db.execute('ALTER TABLE messages ADD COLUMN is_read INTEGER NOT NULL DEFAULT 1');
    }
    if (oldVersion < 3) {
      await _createSignalTables(db);
    }
    if (oldVersion < 4) {
      await db.execute('ALTER TABLE messages ADD COLUMN media_remote TEXT');
      await db.execute('ALTER TABLE messages ADD COLUMN media_key TEXT');
      await db.execute('ALTER TABLE messages ADD COLUMN media_nonce TEXT');
      await db.execute('ALTER TABLE signal_identities ADD COLUMN pending_identity BLOB');
      await _createMediaTable(db);
      // Antes se guardaba la hora local en los enviados y UTC en los recibidos.
      final rows = await db.query('messages', columns: ['id', 'created_at']);
      final batch = db.batch();
      for (final row in rows) {
        batch.update('messages', {'created_at': normalizeStamp(row['created_at'] as String)},
            where: 'id = ?', whereArgs: [row['id']]);
      }
      await batch.commit(noResult: true);
    }
    if (oldVersion < 5) {
      await _addEphemeralColumns(db);
    }
  }

  static Future<void> _createMediaTable(Database db) => db.execute(
      'CREATE TABLE IF NOT EXISTS media (message_id TEXT PRIMARY KEY, data BLOB NOT NULL)');

  /// Estado del protocolo Signal (sesiones, pre-llaves, identidades de contactos).
  static Future<void> _createSignalTables(Database db) async {
    const statements = [
      'CREATE TABLE IF NOT EXISTS signal_sessions (address TEXT PRIMARY KEY, record BLOB NOT NULL)',
      'CREATE TABLE IF NOT EXISTS signal_identities (address TEXT PRIMARY KEY, identity BLOB NOT NULL, pending INTEGER)',
      'CREATE TABLE IF NOT EXISTS signal_prekeys (id INTEGER PRIMARY KEY, record BLOB NOT NULL)',
      'CREATE TABLE IF NOT EXISTS signal_signed_prekeys (id INTEGER PRIMARY KEY, record BLOB NOT NULL, created_at INTEGER NOT NULL DEFAULT 0)',
      'CREATE TABLE IF NOT EXISTS signal_kyber_prekeys (id INTEGER PRIMARY KEY, record BLOB NOT NULL, last_resort INTEGER NOT NULL DEFAULT 1)',
      'CREATE TABLE IF NOT EXISTS signal_kyber_used (kyber_id INTEGER NOT NULL, signed_id INTEGER NOT NULL, base_key BLOB NOT NULL, PRIMARY KEY (kyber_id, signed_id, base_key))',
    ];
    for (final sql in statements) {
      await db.execute(sql);
    }
  }

  /// Los dibujos de versiones anteriores eran PNG sueltos sin cifrar: se pasan
  /// a la bóveda y se borran del disco.
  static Future<void> _importDrawingFiles(Database db) async {
    final rows = await db.query('messages',
        columns: ['id', 'local_media_path'], where: 'local_media_path IS NOT NULL');
    for (final row in rows) {
      final file = File(row['local_media_path'] as String);
      final bytes = await file.exists() ? await file.readAsBytes() : null;
      await db.transaction((txn) async {
        if (bytes != null) {
          await txn.insert('media', {'message_id': row['id'], 'data': bytes},
              conflictAlgorithm: ConflictAlgorithm.replace);
        }
        await txn.update('messages', {'local_media_path': null},
            where: 'id = ?', whereArgs: [row['id']]);
      });
      if (bytes != null) await file.delete();
    }
  }

  Future<void> saveMessage({
    required String id,
    required String peerId,
    required String senderId,
    required String msgType,
    required String content,
    required bool isMine,
    bool isRead = true,
    required String createdAt,
    Uint8List? media,
    PendingMedia? pendingMedia,
    String? ref,
    int? expireSecs,
    String? expiresAt,
    int? viewSecs,
    bool blur = false,
    bool canSave = false,
  }) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.insert(
        'messages',
        {
          'id': id,
          'peer_id': peerId,
          'sender_id': senderId,
          'msg_type': msgType,
          'content': content,
          'is_mine': isMine ? 1 : 0,
          'is_read': isRead ? 1 : 0,
          'created_at': createdAt,
          'media_remote': pendingMedia?.remotePath,
          'media_key': pendingMedia?.keyBase64,
          'media_nonce': pendingMedia?.nonceBase64,
          'ref': ref,
          'expire_secs': expireSecs,
          'expires_at': expiresAt,
          'view_secs': viewSecs,
          'blur': blur ? 1 : 0,
          'can_save': canSave ? 1 : 0,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      if (media != null) {
        await txn.insert('media', {'message_id': id, 'data': media},
            conflictAlgorithm: ConflictAlgorithm.replace);
      }
    });
  }

  Future<Uint8List?> getMedia(String messageId) async {
    final rows = await (await database)
        .query('media', columns: ['data'], where: 'message_id = ?', whereArgs: [messageId]);
    return rows.isEmpty ? null : rows.first['data'] as Uint8List;
  }

  Future<bool> isMediaPending(String messageId) async {
    final rows = await (await database).query('messages',
        columns: ['id'], where: 'id = ? AND media_remote IS NOT NULL', whereArgs: [messageId]);
    return rows.isNotEmpty;
  }

  Future<List<PendingMedia>> getPendingMedia() async {
    final rows = await (await database).query('messages',
        columns: ['id', 'media_remote', 'media_key', 'media_nonce'],
        where: 'media_remote IS NOT NULL');
    return [
      for (final r in rows)
        PendingMedia(r['id'] as String, r['media_remote'] as String,
            r['media_key'] as String, r['media_nonce'] as String),
    ];
  }

  /// Guarda el dibujo descargado ([data]) o, si es null, lo da por perdido.
  Future<void> completeMedia(String messageId, Uint8List? data) async {
    final db = await database;
    await db.transaction((txn) async {
      if (data != null) {
        await txn.insert('media', {'message_id': messageId, 'data': data},
            conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await txn.update(
        'messages',
        {'media_remote': null, 'media_key': null, 'media_nonce': null},
        where: 'id = ?',
        whereArgs: [messageId],
      );
    });
  }

  Future<List<LocalMessage>> getMessages(String peerId) async {
    final db = await database;
    final rows = await db.query(
      'messages',
      where: 'peer_id = ?',
      whereArgs: [peerId],
      orderBy: 'created_at ASC',
    );
    return rows.map(LocalMessage.fromRow).toList();
  }

  Future<void> markChatAsRead(String peerId) async {
    final db = await database;
    await db.update(
      'messages',
      {'is_read': 1},
      where: 'peer_id = ? AND is_read = 0',
      whereArgs: [peerId],
    );
  }

  Future<List<UnreadCount>> getUnreadList() async {
    final db = await database;
    final rows = await db.rawQuery(
      'SELECT peer_id, COUNT(*) AS cnt FROM messages WHERE is_read = 0 AND is_mine = 0 GROUP BY peer_id',
    );
    return rows
        .map((r) => UnreadCount(
              peerId: r['peer_id'] as String,
              count: (r['cnt'] as int?) ?? 0,
            ))
        .toList();
  }

  // ───────────── Temporales y borrado ─────────────

  /// Empieza la cuenta atrás de los mensajes temporales de un chat que aún
  /// no se habían visto. Devuelve si cambió alguno.
  Future<bool> startExpiry(String peerId) async {
    final db = await database;
    final rows = await db.query('messages',
        columns: ['id', 'expire_secs'],
        where: 'peer_id = ? AND expire_secs IS NOT NULL AND expires_at IS NULL',
        whereArgs: [peerId]);
    if (rows.isEmpty) return false;
    final now = DateTime.now();
    final batch = db.batch();
    for (final r in rows) {
      batch.update('messages',
          {'expires_at': utcStamp(now.add(Duration(seconds: r['expire_secs'] as int)))},
          where: 'id = ?', whereArgs: [r['id']]);
    }
    await batch.commit(noResult: true);
    return true;
  }

  /// Borra los mensajes temporales vencidos. Devuelve cuántos.
  Future<int> purgeExpired() async {
    final db = await database;
    final now = utcStamp(DateTime.now());
    return db.transaction((txn) async {
      await txn.execute(
          'DELETE FROM media WHERE message_id IN (SELECT id FROM messages WHERE expires_at IS NOT NULL AND expires_at <= ?)',
          [now]);
      return txn.delete('messages', where: 'expires_at IS NOT NULL AND expires_at <= ?', whereArgs: [now]);
    });
  }

  Future<void> deleteMessages(List<String> ids) async {
    if (ids.isEmpty) return;
    final db = await database;
    final marks = List.filled(ids.length, '?').join(',');
    await db.transaction((txn) async {
      await txn.delete('media', where: 'message_id IN ($marks)', whereArgs: ids);
      await txn.delete('messages', where: 'id IN ($marks)', whereArgs: ids);
    });
  }

  /// "Borrar para ambos" que llega del contacto: solo puede borrar mensajes
  /// que él mismo envió en el chat con él. Devuelve cuántos se borraron.
  Future<int> deleteFromPeer(String peerId, List<String> refs) => deleteByRefs(peerId, refs, mine: false);

  /// Borra por identificador común en el chat con [peerId]: los míos
  /// ([mine], orden de otro de mis dispositivos) o los del contacto.
  Future<int> deleteByRefs(String peerId, List<String> refs, {required bool mine}) async {
    if (refs.isEmpty) return 0;
    final db = await database;
    final marks = List.filled(refs.length, '?').join(',');
    final rows = await db.query('messages',
        columns: ['id'],
        where: 'peer_id = ? AND is_mine = ? AND ref IN ($marks)',
        whereArgs: [peerId, mine ? 1 : 0, ...refs]);
    await deleteMessages([for (final r in rows) r['id'] as String]);
    return rows.length;
  }

  /// Vacía la conversación con [peerId] en este teléfono.
  Future<void> clearChat(String peerId) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.execute(
          'DELETE FROM media WHERE message_id IN (SELECT id FROM messages WHERE peer_id = ?)', [peerId]);
      await txn.delete('messages', where: 'peer_id = ?', whereArgs: [peerId]);
    });
  }

  /// La foto temporal ya se vio: se borra y queda solo un aviso.
  Future<void> consumePhoto(String messageId) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('media', where: 'message_id = ?', whereArgs: [messageId]);
      await txn.update(
          'messages', {'msg_type': 'notice', 'content': 'Foto temporal vista', 'view_secs': null},
          where: 'id = ?', whereArgs: [messageId]);
    });
  }

  /// Temporizador elegido para los mensajes que envías en un chat.
  Future<int?> chatTimer(String peerId) async {
    final rows = await (await database)
        .query('chat_settings', columns: ['expire_secs'], where: 'peer_id = ?', whereArgs: [peerId]);
    return rows.isEmpty ? null : rows.first['expire_secs'] as int?;
  }

  Future<void> setChatTimer(String peerId, int? seconds) async {
    await (await database).insert('chat_settings', {'peer_id': peerId, 'expire_secs': seconds},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// Borra la bóveda de la cuenta actual (al eliminar la cuenta).
  Future<void> wipeLocalVault() async {
    final uid = _uid;
    await close();
    await deleteDatabase(p.join(await getDatabasesPath(), _dbName(uid)));
    await _storage.delete(key: _passKey(uid));
  }
}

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
  });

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

  static const schemaVersion = 4;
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
      },
      onCreate: (db, _) => createSchema(db),
      onUpgrade: upgradeSchema,
    );
    await _importDrawingFiles(db);
    await purgeForeignMessages(db, uid);
    return db;
  }

  /// Antes se podía restaurar el respaldo de otra cuenta y sus mensajes
  /// quedaban mezclados aquí. Se quitan los mensajes "propios" que no envió
  /// esta cuenta y, con ellos, las conversaciones donde esta cuenta nunca
  /// escribió nada (eran del otro respaldo). Devuelve cuántos se borraron.
  @visibleForTesting
  static Future<int> purgeForeignMessages(Database db, String uid) async {
    final foreign = await db.rawQuery(
      'SELECT DISTINCT peer_id FROM messages WHERE is_mine = 1 AND sender_id != ?', [uid]);
    if (foreign.isEmpty) return 0;
    return db.transaction((txn) async {
      var removed = await txn.delete('messages', where: 'is_mine = 1 AND sender_id != ?', whereArgs: [uid]);
      for (final row in foreign) {
        final peer = row['peer_id'] as String;
        final mine = await txn.rawQuery(
            'SELECT 1 FROM messages WHERE peer_id = ? AND is_mine = 1 LIMIT 1', [peer]);
        if (mine.isEmpty) removed += await txn.delete('messages', where: 'peer_id = ?', whereArgs: [peer]);
      }
      await txn.execute('DELETE FROM media WHERE message_id NOT IN (SELECT id FROM messages)');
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

  /// Borra la bóveda de la cuenta actual (al eliminar la cuenta).
  Future<void> wipeLocalVault() async {
    final uid = _uid;
    await close();
    await deleteDatabase(p.join(await getDatabasesPath(), _dbName(uid)));
    await _storage.delete(key: _passKey(uid));
  }
}

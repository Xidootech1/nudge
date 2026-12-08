import 'dart:convert';
import 'dart:math';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_sqlcipher/sqflite.dart';

class LocalMessage {
  final String id;
  final String peerId;
  final String senderId;
  final String msgType;
  final String content;
  final String? localMediaPath;
  final bool isMine;
  final bool isRead;
  final String createdAt;

  const LocalMessage({
    required this.id,
    required this.peerId,
    required this.senderId,
    required this.msgType,
    required this.content,
    this.localMediaPath,
    required this.isMine,
    this.isRead = true,
    required this.createdAt,
  });

  factory LocalMessage.fromRow(dynamic row) {
    return LocalMessage(
      id: row['id'] as String,
      peerId: row['peer_id'] as String,
      senderId: row['sender_id'] as String,
      msgType: row['msg_type'] as String,
      content: row['content'] as String,
      localMediaPath: row['local_media_path'] as String?,
      isMine: (row['is_mine'] as int) == 1,
      isRead: ((row['is_read'] as int?) ?? 1) == 1,
      createdAt: row['created_at'] as String,
    );
  }
}

class UnreadCount {
  final String peerId;
  final int count;

  const UnreadCount({required this.peerId, required this.count});
}

class LocalDbService {
  LocalDbService._();
  static final LocalDbService instance = LocalDbService._();

  static const _dbPassKey = 'nudge_sqlcipher_master_key';
  final _storage = const FlutterSecureStorage();
  Database? _db;

  Future<Database> get database async {
    if (_db != null) return _db!;
    _db = await _initDb();
    return _db!;
  }

  Future<String> _getOrCreateDbPassword() async {
    final existing = await _storage.read(key: _dbPassKey);
    if (existing != null) return existing;

    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    final password = base64UrlEncode(bytes);
    await _storage.write(key: _dbPassKey, value: password);
    return password;
  }

  Future<Database> _initDb() async {
    final dbDir = await getDatabasesPath();
    final dbPath = p.join(dbDir, 'nudge_vault.db');
    final password = await _getOrCreateDbPassword();

    return openDatabase(
      dbPath,
      password: password,
      version: 3,
      onOpen: (db) async {
        // Cada escritura queda en disco antes de continuar (requisito de Signal).
        await db.rawQuery('PRAGMA synchronous = FULL');
      },
      onCreate: (db, version) async {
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
            created_at TEXT NOT NULL
          )
        ''');

        await db.execute('''
          CREATE INDEX idx_messages_peer ON messages (peer_id, created_at)
        ''');
        await _createSignalTables(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute(
            'ALTER TABLE messages ADD COLUMN is_read INTEGER NOT NULL DEFAULT 1',
          );
        }
        if (oldVersion < 3) {
          await _createSignalTables(db);
        }
      },
    );
  }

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

  Future<void> saveMessage({
    required String id,
    required String peerId,
    required String senderId,
    required String msgType,
    required String content,
    String? localMediaPath,
    required bool isMine,
    bool isRead = true,
    required String createdAt,
  }) async {
    final db = await database;
    await db.insert(
      'messages',
      {
        'id': id,
        'peer_id': peerId,
        'sender_id': senderId,
        'msg_type': msgType,
        'content': content,
        'local_media_path': localMediaPath,
        'is_mine': isMine ? 1 : 0,
        'is_read': isRead ? 1 : 0,
        'created_at': createdAt,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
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

  Future<void> wipeLocalVault() async {
    if (_db != null) {
      await _db!.close();
      _db = null;
    }
    final dbDir = await getDatabasesPath();
    final dbPath = p.join(dbDir, 'nudge_vault.db');
    await deleteDatabase(dbPath);
  }
}
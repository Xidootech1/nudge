import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nudge/services/backup_service.dart';
import 'package:nudge/services/local_db_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Un respaldo solo se restaura en la cuenta que lo creó.
void main() {
  late Database db;
  final backups = BackupService.instance;

  setUpAll(sqfliteFfiInit);

  Future<void> openVaultAs(String uid) async {
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false));
    await LocalDbService.createSchema(db);
    LocalDbService.debugUserId = uid;
    LocalDbService.instance.debugUseDatabase(db, uid);
  }

  Map<String, Object?> msg(String id, String peer, String sender, bool mine) => {
        'id': id, 'peer_id': peer, 'sender_id': sender, 'msg_type': 'text',
        'content': id, 'is_mine': mine ? 1 : 0, 'created_at': '2026-12-08T21:00:00.000000Z',
      };

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  tearDown(() => db.close());

  test('el respaldo de Beto no se puede restaurar en la cuenta de Ana', () async {
    await openVaultAs('beto');
    await db.insert('messages', msg('b1', 'carla', 'beto', true));
    await db.insert('messages', msg('b2', 'carla', 'carla', false));
    final key = backups.generateRecoveryKey();
    final envelope = await backups.buildEnvelope(protection: BackupProtection.recoveryKey, secret: key);
    expect(await backups.restoreEnvelope(envelope, key), 2); // en su cuenta, sí
    await db.close();

    await openVaultAs('ana');
    await expectLater(backups.restoreEnvelope(envelope, key), throwsA(isA<WrongAccountBackupException>()));
    expect(await db.query('messages'), isEmpty);
  });

  test('respaldos viejos sin dueño: se reconoce por quién envió los mensajes propios', () async {
    await openVaultAs('beto');
    await db.insert('messages', msg('b1', 'carla', 'beto', true));
    final key = backups.generateRecoveryKey();
    // Como lo hacían las versiones anteriores (sin 'owner').
    final legacy = await backups.buildEnvelope(
        protection: BackupProtection.recoveryKey, secret: key, includeOwner: false);
    await db.close();

    await openVaultAs('ana');
    await expectLater(backups.restoreEnvelope(legacy, key), throwsA(isA<WrongAccountBackupException>()));
  });

  test('se limpian los mensajes que dejó un respaldo ajeno restaurado antes', () async {
    await openVaultAs('ana');
    await db.insert('messages', msg('a1', 'prueba', 'ana', true)); // de Ana
    await db.insert('messages', msg('a2', 'prueba', 'prueba', false)); // de Ana
    await db.insert('messages', msg('b1', 'carla', 'beto', true)); // ajeno
    await db.insert('messages', msg('b2', 'carla', 'carla', false)); // ajeno
    await db.insert('media', {'message_id': 'b2', 'data': Uint8List.fromList([1, 2, 3])});

    expect(await LocalDbService.purgeForeignMessages(db, 'ana'), 2);
    expect((await db.query('messages')).map((m) => m['id']), unorderedEquals(['a1', 'a2']));
    expect(await db.query('media'), isEmpty);
    expect(await LocalDbService.purgeForeignMessages(db, 'ana'), 0);
  });
}

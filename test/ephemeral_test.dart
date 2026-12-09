import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nudge/services/backup_service.dart';
import 'package:nudge/services/chat_service.dart' show MessageOptions;
import 'package:nudge/services/local_db_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Mensajes temporales, fotos de una vez y "borrar para ambos".
void main() {
  late Database db;
  final vault = LocalDbService.instance;

  setUpAll(sqfliteFfiInit);
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false));
    await LocalDbService.createSchema(db);
    LocalDbService.debugUserId = 'ana';
    vault.debugUseDatabase(db, 'ana');
  });
  tearDown(() => db.close());

  Future<void> save(String id, {bool mine = false, String? ref, int? expire, String? expiresAt, int? view, Uint8List? media}) =>
      vault.saveMessage(
        id: id,
        peerId: 'beto',
        senderId: mine ? 'ana' : 'beto',
        msgType: media != null ? 'image' : 'text',
        content: id,
        isMine: mine,
        createdAt: utcStamp(DateTime.now()),
        ref: ref,
        expireSecs: expire,
        expiresAt: expiresAt,
        viewSecs: view,
        media: media,
      );

  test('las opciones viajan y se validan al recibir', () {
    final back = MessageOptions.fromPayload(
        const MessageOptions(ref: 'r1', expireSecs: 30, viewSecs: 10, blur: true).toPayload());
    expect(back.ref, 'r1');
    expect(back.expireSecs, 30);
    expect(back.viewSecs, 10);
    expect(back.blur, isTrue);
    // Valores fuera de rango o raros: se recortan o se ignoran.
    final weird = MessageOptions.fromPayload({'v': 99, 'e': -4, 'dl': true, 'i': 7});
    expect(weird.viewSecs, MessageOptions.maxViewSecs);
    expect(weird.expireSecs, isNull);
    expect(weird.canSave, isFalse, reason: 'una foto temporal nunca se guarda');
    expect(weird.ref, isNull);
  });

  test('la cuenta atrás empieza al ver el chat y lo vencido se borra', () async {
    await save('t1', expire: 1);
    await save('normal');
    expect(await vault.purgeExpired(), 0, reason: 'sin ver, no corre');
    await vault.startExpiry('beto');
    final m = (await vault.getMessages('beto')).firstWhere((m) => m.id == 't1');
    expect(m.expiresAt, isNotNull);
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    expect(await vault.purgeExpired(), 1);
    expect((await vault.getMessages('beto')).map((m) => m.id), ['normal']);
  });

  test('el contacto solo puede borrar lo que él envió', () async {
    await save('suyo', ref: 'x1');
    await save('mio', mine: true, ref: 'x2');
    expect(await vault.deleteFromPeer('beto', ['x1', 'x2']), 1);
    expect((await vault.getMessages('beto')).map((m) => m.id), ['mio']);
  });

  test('una foto temporal vista se borra y queda el aviso', () async {
    await save('foto', view: 5, media: Uint8List.fromList([1, 2, 3]));
    await vault.consumePhoto('foto');
    expect(await vault.getMedia('foto'), isNull);
    final m = (await vault.getMessages('beto')).single;
    expect(m.isNotice, isTrue);
  });

  test('lo temporal no entra en los respaldos', () async {
    await save('t1', expire: 60);
    await save('f1', view: 5, media: Uint8List.fromList([1]));
    await save('normal');
    final backups = BackupService.instance;
    final key = backups.generateRecoveryKey();
    final envelope = await backups.buildEnvelope(protection: BackupProtection.recoveryKey, secret: key);
    await vault.clearChat('beto');
    expect(await backups.restoreEnvelope(envelope, key), 1);
  });
}

// Caché de Nudge Space por contacto (bóveda v6) y almacén local de mi Space.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nudge/features/nudge_space/nudge_space.dart';
import 'package:nudge/services/local_db_service.dart';
import 'package:nudge/services/space_store.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/space_fixtures.dart';

void main() {
  late Database db;
  final vault = LocalDbService.instance;
  final hashA = 'a' * 64;
  final hashB = 'b' * 64;

  setUpAll(sqfliteFfiInit);

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await LocalDbService.createSchema(db);
    LocalDbService.debugUserId = 'ana';
    vault.debugUseDatabase(db, 'ana');
  });

  tearDown(() async => db.close());

  group('bóveda v6: peer_spaces', () {
    test('la migración desde v5 crea la tabla sin tocar los mensajes', () async {
      final old = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
          options: OpenDatabaseOptions(singleInstance: false));
      await old.execute('CREATE TABLE messages (id TEXT PRIMARY KEY)');
      await old.insert('messages', {'id': 'm1'});
      await LocalDbService.upgradeSchema(old, 5, 6);
      expect(await old.query('peer_spaces'), isEmpty);
      expect(await old.query('messages'), hasLength(1));
      await old.close();
      expect(LocalDbService.schemaVersion, 6);
    });

    test('primero se guarda el anuncio y luego el paquete; la rev nunca baja', () async {
      expect(await vault.getPeerSpace('beto'), isNull);
      expect(await vault.setPendingSpace(PendingSpace('beto', 2, 'p/2', 'k', 'n', hashA)), '');
      final pending = await vault.getPendingSpaces();
      expect(pending.single.rev, 2);
      expect(pending.single.remotePath, 'p/2');

      // Un anuncio igual o más viejo que el pendiente no lo reemplaza.
      expect(await vault.setPendingSpace(PendingSpace('beto', 1, 'p/1', 'k', 'n', hashA)), isNull);
      expect(await vault.setPendingSpace(PendingSpace('beto', 2, 'p/x', 'k', 'n', hashA)), isNull);

      final pkg = Uint8List.fromList([1, 2, 3]);
      expect(await vault.storePeerSpace('beto', 2, hashA, pkg), isTrue);
      final s = (await vault.getPeerSpace('beto', withPackage: true))!;
      expect(s.rev, 2);
      expect(s.hash, hashA);
      expect(s.package, pkg);
      expect(s.pending, isNull, reason: 'Guardar la rev borra su pendiente');
      expect(await vault.getPendingSpaces(), isEmpty);

      // Anti-reversión: rev vieja o igual no entra, ni como pendiente ni guardada.
      expect(await vault.setPendingSpace(PendingSpace('beto', 2, 'p', 'k', 'n', hashB)), isNull);
      expect(await vault.setPendingSpace(PendingSpace('beto', 1, 'p', 'k', 'n', hashB)), isNull);
      expect(await vault.storePeerSpace('beto', 1, hashB, Uint8List(1)), isFalse);
      expect((await vault.getPeerSpace('beto'))!.hash, hashA);

      // Una rev nueva sí.
      expect(await vault.setPendingSpace(PendingSpace('beto', 5, 'p/5', 'k', 'n', hashB)), '');
      expect(await vault.storePeerSpace('beto', 5, hashB, Uint8List(2)), isTrue);
      expect((await vault.getPeerSpace('beto'))!.rev, 5);
    });

    test('un pendiente reemplazado devuelve su ruta para borrarla del bucket', () async {
      expect(await vault.setPendingSpace(PendingSpace('beto', 3, 'ana/beto/3.enc', 'k', 'n', hashA)), '');
      expect(await vault.setPendingSpace(PendingSpace('beto', 4, 'ana/beto/4.enc', 'k', 'n', hashB)), 'ana/beto/3.enc');
      expect((await vault.getPendingSpaces()).single.remotePath, 'ana/beto/4.enc');
    });

    test('sin pedir el paquete no se lee (y con withPackage sí)', () async {
      await vault.storePeerSpace('beto', 2, hashA, Uint8List.fromList([7, 7]));
      expect((await vault.getPeerSpace('beto'))!.package, isNull);
      expect((await vault.getPeerSpace('beto', withPackage: true))!.package, [7, 7]);
    });

    test('un pendiente perdido se descarta solo si sigue siendo esa rev', () async {
      await vault.setPendingSpace(PendingSpace('beto', 3, 'p/3', 'k', 'n', hashA));
      await vault.dropPendingSpace('beto', 2);
      expect((await vault.getPeerSpace('beto'))!.pending, isNotNull);
      await vault.dropPendingSpace('beto', 3);
      expect((await vault.getPeerSpace('beto'))!.pending, isNull);
    });

    test('interruptor por contacto y borrado al bloquear', () async {
      await vault.storePeerSpace('beto', 4, hashA, Uint8List(3));
      await vault.setShowPeerDesign('beto', false);
      expect((await vault.getPeerSpace('beto'))!.showDesign, isFalse);
      await vault.deletePeerSpace('beto');
      final s = (await vault.getPeerSpace('beto'))!;
      expect(s.package, isNull);
      expect(s.rev, 0);
      expect(s.showDesign, isFalse, reason: 'La preferencia se conserva');
      // Por omisión, un contacto nuevo muestra su diseño.
      await vault.setPendingSpace(PendingSpace('caro', 1, 'p', 'k', 'n', hashA));
      expect((await vault.getPeerSpace('caro'))!.showDesign, isTrue);
    });

    test('pedidos: una vez por rev y como mucho 3 al día por contacto', () async {
      expect(await vault.claimSpaceRequest('beto', 1), isTrue);
      expect(await vault.claimSpaceRequest('beto', 1), isFalse, reason: 'Misma rev');
      expect(await vault.claimSpaceRequest('beto', 2), isTrue);
      expect(await vault.claimSpaceRequest('beto', 3), isTrue);
      expect(await vault.claimSpaceRequest('beto', 4), isFalse, reason: 'Límite diario');
      // Respuestas y pedidos se cuentan aparte, y por contacto.
      // Responder la misma rev otra vez sí se puede (otro dispositivo, un
      // desbloqueo); solo cuenta el límite diario.
      expect(await vault.claimSpaceSend('beto', 7), isTrue);
      expect(await vault.claimSpaceSend('beto', 7), isTrue);
      expect(await vault.claimSpaceSend('beto', 7), isTrue);
      expect(await vault.claimSpaceSend('beto', 7), isFalse);
      expect(await vault.claimSpaceRequest('caro', 1), isTrue);
    });
  });

  group('SpaceStore (mi Space publicado)', () {
    late Directory tmp;
    final store = SpaceStore.instance;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('space_store');
      store
        ..resetForTest()
        ..directoryOverride = (() async => tmp.path)
        ..setAccount('ana-uid');
    });

    tearDown(() async {
      store
        ..resetForTest()
        ..directoryOverride = null;
      await tmp.delete(recursive: true);
    });

    Uint8List packageWithRev(int rev) {
      final m = baseManifest()..['rev'] = rev;
      return buildPackage(manifest: m);
    }

    test('publica, persiste y solo acepta revs más nuevas', () async {
      expect(await store.published(), isNull);
      expect(await store.nextRev(), 1);
      final pkg = packageWithRev(3);
      final pub = await store.publish(pkg);
      expect(pub.rev, 3);
      expect(pub.hash, sha256Hex(pkg));

      // Releer desde disco.
      store
        ..resetForTest()
        ..setAccount('ana-uid');
      final again = (await store.published())!;
      expect(again.rev, 3);
      expect(again.bytes, pkg);
      expect(await store.nextRev(), 4);

      // Dejar de compartir no hace bajar la rev: la próxima sigue subiendo.
      await store.unpublish();
      expect(await store.published(), isNull);
      expect(await store.nextRev(), 4);
      store
        ..resetForTest()
        ..setAccount('ana-uid');
      expect(await store.nextRev(), 4);

      for (final rev in [2, 3]) {
        await expectLater(store.publish(packageWithRev(rev)),
            throwsA(isA<SpacePackageException>().having((e) => e.reason, 'reason', SpaceRejectReason.staleRevision)));
      }
      expect((await store.publish(packageWithRev(4))).rev, 4);
    });

    test('no publica un paquete inválido, y cada cuenta tiene su carpeta', () async {
      await expectLater(store.publish(Uint8List.fromList([1, 2, 3])), throwsA(isA<SpacePackageException>()));
      await store.publish(packageWithRev(1));
      store.setAccount('beto-uid');
      expect(await store.published(), isNull);
      store.setAccount('ana-uid');
      expect((await store.published())!.rev, 1);
    });

    test('un paquete dañado en disco se ignora', () async {
      await store.publish(packageWithRev(1));
      final f = File('${tmp.path}/nudge_space/ana-uid/published.nudgespace');
      final bytes = await f.readAsBytes();
      bytes[bytes.length - 1] ^= 0xFF;
      await f.writeAsBytes(bytes);
      store
        ..resetForTest()
        ..setAccount('ana-uid');
      expect(await store.published(), isNull);
      expect(await store.nextRev(), 2, reason: 'La rev más alta no depende del paquete');
    });

    test('copias locales: solo nombres simples dentro de la carpeta del tema', () async {
      await store.saveLocalAsset('tema_1', 'wallpaper.webp', Uint8List.fromList([9]));
      expect(await store.readLocalAsset('tema_1', 'wallpaper.webp'), [9]);
      for (final bad in ['../x.webp', '/etc/passwd', 'a/b.webp', 'X.WEBP']) {
        expect(() => store.saveLocalAsset('tema_1', bad, Uint8List(1)), throwsArgumentError);
      }
      for (final bad in ['../t', 'T', '', 'a/b']) {
        expect(() => store.saveLocalAsset(bad, 'x.webp', Uint8List(1)), throwsArgumentError);
      }
      await store.deleteTheme('tema_1');
      expect(await store.readLocalAsset('tema_1', 'wallpaper.webp'), isNull);
    });
  });
}

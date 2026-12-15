import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../features/nudge_space/nudge_space.dart';

/// Mi Nudge Space publicado: el paquete que se envía a los contactos.
class PublishedSpace {
  const PublishedSpace(this.rev, this.hash, this.bytes);
  final int rev;
  final String hash;
  final Uint8List bytes;
}

/// Archivos de Nudge Space en este teléfono (soporte de la app, fuera de la
/// copia de Android por `allowBackup=false`), una carpeta por cuenta:
///
/// - `nudge_space/<uid>/published.nudgespace` + `published.json`: mi paquete y su rev.
/// - `nudge_space/<uid>/themes/<id>/<archivo>`: copias locales de mis temas (fondos a
///   más resolución, música entera, fuentes propias). No viajan nunca.
///
/// Los paquetes de mis contactos van en la bóveda cifrada (`peer_spaces`), no
/// aquí. Todo se escribe con `flush` antes de seguir.
class SpaceStore {
  SpaceStore._();
  static final SpaceStore instance = SpaceStore._();

  /// Solo para pruebas: carpeta en lugar del soporte de la app.
  Future<String> Function()? directoryOverride;

  PublishedSpace? _published;
  bool _loaded = false;
  String? _account;

  static final _accountId = RegExp(r'^[A-Za-z0-9-]{1,64}$');

  /// Cuenta activa (la llama ChatService al empezar). Cambiarla olvida la caché.
  void setAccount(String uid) {
    if (!_accountId.hasMatch(uid)) throw ArgumentError.value(uid, 'uid');
    if (uid == _account) return;
    _account = uid;
    _published = null;
    _loaded = false;
  }

  static final _themeId = RegExp(r'^[a-z0-9_]{1,32}$');
  static final _fileName = RegExp(r'^[a-z0-9_]{1,40}\.[a-z0-9]{2,4}$');

  Future<Directory> _root() async {
    final base = await (directoryOverride?.call() ?? getApplicationSupportDirectory().then((d) => d.path));
    final account = _account;
    if (account == null) throw StateError('SpaceStore sin cuenta');
    final dir = Directory(p.join(base, 'nudge_space', account));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<void> _write(File f, List<int> bytes) async {
    final tmp = File('${f.path}.tmp');
    final raf = await tmp.open(mode: FileMode.write);
    try {
      await raf.writeFrom(bytes);
      await raf.flush();
    } finally {
      await raf.close();
    }
    await tmp.rename(f.path);
  }

  /// Mi paquete publicado, o null si no tengo.
  Future<PublishedSpace?> published() async {
    if (_loaded) return _published;
    _loaded = true;
    try {
      final dir = await _root();
      final meta = File(p.join(dir.path, 'published.json'));
      final pkg = File(p.join(dir.path, 'published.nudgespace'));
      if (!await meta.exists() || !await pkg.exists()) return null;
      final m = jsonDecode(await meta.readAsString()) as Map<String, dynamic>;
      final bytes = await pkg.readAsBytes();
      if (sha256Hex(bytes) != m['hash']) return null; // archivo dañado: se ignora
      _published = PublishedSpace(m['rev'] as int, m['hash'] as String, bytes);
    } catch (_) {
      _published = null;
    }
    return _published;
  }

  /// Publica un paquete armado con [NudgeSpacePackage.build]. Se vuelve a
  /// validar, y su rev tiene que ser mayor que la anterior (los contactos
  /// ignoran una rev que no sube).
  Future<PublishedSpace> publish(Uint8List bytes) async {
    final space = NudgeSpacePackage.parse(bytes);
    final last = await lastRev();
    if (space.manifest.rev <= last) {
      throw SpacePackageException(
        SpaceRejectReason.staleRevision,
        'La versión ${space.manifest.rev} no es más nueva que la última publicada ($last)',
      );
    }
    final hash = sha256Hex(bytes);
    final dir = await _root();
    // Primero la rev más alta: aunque lo demás falle o se borre, nunca baja.
    await _write(File(p.join(dir.path, 'last_rev')), utf8.encode('${space.manifest.rev}'));
    await _write(File(p.join(dir.path, 'published.nudgespace')), bytes);
    await _write(
      File(p.join(dir.path, 'published.json')),
      utf8.encode(jsonEncode({'rev': space.manifest.rev, 'hash': hash})),
    );
    return _published = PublishedSpace(space.manifest.rev, hash, bytes);
  }

  /// La rev más alta que publiqué alguna vez (0 si ninguna). Vive en su
  /// propio archivo, que ni [unpublish] ni un paquete dañado borran: los
  /// contactos rechazan una rev que no sube.
  Future<int> lastRev() async {
    var last = 0;
    try {
      final f = File(p.join((await _root()).path, 'last_rev'));
      if (await f.exists()) last = int.tryParse((await f.readAsString()).trim()) ?? 0;
    } catch (_) {}
    final pub = await published();
    return pub != null && pub.rev > last ? pub.rev : last;
  }

  /// Siguiente rev para un paquete nuevo.
  Future<int> nextRev() async => await lastRev() + 1;

  /// Deja de compartir mi Space (los contactos conservan la última versión
  /// hasta que borren su caché).
  Future<void> unpublish() async {
    final dir = await _root();
    for (final name in ['published.nudgespace', 'published.json']) {
      final f = File(p.join(dir.path, name));
      if (await f.exists()) await f.delete();
    }
    _published = null;
  }

  Future<Directory> _themeDir(String themeId) async {
    if (!_themeId.hasMatch(themeId)) throw ArgumentError.value(themeId, 'themeId');
    final dir = Directory(p.join((await _root()).path, 'themes', themeId));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// Guarda la copia local de un recurso de mi tema (solo nombres simples).
  Future<void> saveLocalAsset(String themeId, String name, Uint8List bytes) async {
    if (!_fileName.hasMatch(name)) throw ArgumentError.value(name, 'name');
    await _write(File(p.join((await _themeDir(themeId)).path, name)), bytes);
  }

  Future<Uint8List?> readLocalAsset(String themeId, String name) async {
    if (!_fileName.hasMatch(name)) throw ArgumentError.value(name, 'name');
    final f = File(p.join((await _themeDir(themeId)).path, name));
    return await f.exists() ? f.readAsBytes() : null;
  }

  Future<void> deleteTheme(String themeId) async {
    final dir = await _themeDir(themeId);
    await dir.delete(recursive: true);
  }

  /// Al borrar la cuenta.
  Future<void> wipe() async {
    final dir = await _root();
    if (await dir.exists()) await dir.delete(recursive: true);
    _published = null;
    _loaded = false;
  }

  void resetForTest() {
    _published = null;
    _loaded = false;
    _account = null;
  }
}

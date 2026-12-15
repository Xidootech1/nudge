import 'dart:typed_data';

import 'safe_zip.dart';
import 'space_exception.dart';
import 'space_limits.dart';
import 'space_manifest.dart';
import 'space_media.dart';

/// Un Space ya validado, entero en memoria.
class NudgeSpace {
  final SpaceManifest manifest;

  /// Bytes de cada archivo usado por space.json (ruta → contenido).
  final Map<String, Uint8List> files;

  /// Formato y medidas leídos de la cabecera de cada archivo.
  final Map<String, SpaceMediaInfo> media;

  const NudgeSpace(this.manifest, this.files, this.media);
}

/// Lee y valida un paquete .nudgespace (zip con space.json y sus archivos).
///
/// Funciona solo en memoria: no abre conexiones, no lee ni escribe disco y no
/// decodifica imágenes (solo mira cabeceras). Cualquier problema termina en
/// [SpacePackageException]; nada más se escapa.
class NudgeSpacePackage {
  NudgeSpacePackage._();

  static const manifestName = 'space.json';

  static NudgeSpace parse(Uint8List bytes) {
    try {
      return _parse(bytes);
    } on SpacePackageException {
      rethrow;
    } catch (e) {
      // Un caso que no previmos sigue siendo un rechazo controlado.
      throw SpacePackageException(SpaceRejectReason.badZip, 'Paquete ilegible ($e)');
    }
  }

  static NudgeSpace _parse(Uint8List bytes) {
    if (bytes.length > SpaceLimits.maxPackageBytes) {
      throw SpacePackageException(
        SpaceRejectReason.packageTooLarge,
        'El paquete pesa ${bytes.length} bytes (máximo ${SpaceLimits.maxPackageBytes})',
      );
    }
    final zip = SafeZip.open(bytes, maxEntries: SpaceLimits.maxEntries);

    final byName = <String, SafeZipEntry>{};
    for (final e in zip.entries) {
      final name = e.isDirectory ? e.name.substring(0, e.name.length - 1) : e.name;
      validatePath(name);
      if (e.isDirectory) {
        if (e.declaredSize != 0) {
          throw const SpacePackageException(SpaceRejectReason.badZip, 'Carpeta con contenido');
        }
        continue;
      }
      if (byName.containsKey(name)) {
        throw SpacePackageException(SpaceRejectReason.badZip, 'Nombre repetido: $name');
      }
      byName[name] = e;
    }

    var inflated = 0;
    Uint8List take(SafeZipEntry e, int max) {
      final data = zip.extract(e, maxBytes: max);
      inflated += data.length;
      if (inflated > SpaceLimits.maxUncompressedBytes) {
        throw SpacePackageException(
          SpaceRejectReason.zipBomb,
          'El contenido descomprimido supera el límite',
          bytesInflated: inflated,
        );
      }
      return data;
    }

    final manifestEntry = byName[manifestName];
    if (manifestEntry == null) {
      throw const SpacePackageException(SpaceRejectReason.badManifest, 'Falta space.json');
    }
    final manifest = SpaceManifest.parse(take(manifestEntry, SpaceLimits.maxManifestBytes));

    // Qué archivo cumple qué función. Primero el tipo, luego duplicados y
    // existencia: todo antes de extraer nada más.
    final roles = <String, SpaceAssetRole>{};
    void use(String? path, SpaceAssetRole role) {
      if (path == null) return;
      checkExtension(path, role);
      if (roles.containsKey(path) || path == manifestName) {
        throw SpacePackageException(SpaceRejectReason.badManifest, '$path se usa dos veces');
      }
      if (!byName.containsKey(path)) {
        throw SpacePackageException(SpaceRejectReason.missingFile, 'Falta $path en el paquete');
      }
      roles[path] = role;
    }

    use(manifest.background, SpaceAssetRole.background);
    use(manifest.audio, SpaceAssetRole.audioLoop);
    use(manifest.nudgeSound, SpaceAssetRole.nudgeSound);
    for (final s in manifest.stickers) {
      use(s, SpaceAssetRole.sticker);
    }
    for (final name in byName.keys) {
      if (name != manifestName && !roles.containsKey(name)) {
        throw SpacePackageException(SpaceRejectReason.unknownFile, '$name no lo usa space.json');
      }
    }

    final files = <String, Uint8List>{};
    final media = <String, SpaceMediaInfo>{};
    roles.forEach((path, role) {
      final data = take(byName[path]!, role.maxBytes);
      media[path] = inspectMedia(path, data, role);
      files[path] = data;
    });
    return NudgeSpace(manifest, Map.unmodifiable(files), Map.unmodifiable(media));
  }
}

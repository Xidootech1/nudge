import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/dart.dart';

import 'safe_zip.dart';
import 'space_exception.dart';
import 'space_limits.dart';
import 'space_manifest.dart';
import 'space_media.dart';

/// Un Space ya validado, entero en memoria.
class NudgeSpace {
  final SpaceManifest manifest;

  /// Bytes de cada archivo usado por space.json (nombre → contenido).
  final Map<String, Uint8List> files;

  /// Formato, medidas y duración leídos de la cabecera de cada archivo.
  final Map<String, SpaceMediaInfo> media;

  const NudgeSpace(this.manifest, this.files, this.media);
}

/// SHA-256 en hexadecimal (minúsculas).
String sha256Hex(List<int> data) {
  final bytes = const DartSha256().hashSync(data).bytes;
  final sb = StringBuffer();
  for (final b in bytes) {
    sb.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return sb.toString();
}

/// Lee, valida y arma paquetes .nudgespace (zip con space.json y sus archivos).
///
/// Funciona solo en memoria: no abre conexiones, no lee ni escribe disco y no
/// decodifica imágenes ni audio (solo mira cabeceras). Cualquier problema
/// termina en [SpacePackageException]; nada más se escapa.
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
      if (e.name != manifestName) validatePath(e.name);
      if (byName.containsKey(e.name)) {
        throw SpacePackageException(SpaceRejectReason.badZip, 'Nombre repetido: ${e.name}');
      }
      byName[e.name] = e;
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

    // Qué archivo cumple qué función. Primero el tipo, luego la existencia:
    // todo antes de extraer nada más.
    final roles = <String, SpaceAssetRole>{};
    void use(String? path, SpaceAssetRole role) {
      if (path == null) return;
      checkExtension(path, role);
      if (!byName.containsKey(path)) {
        throw SpacePackageException(SpaceRejectReason.missingFile, 'Falta $path en el paquete');
      }
      roles[path] = role;
    }

    use(manifest.wallpaper, SpaceAssetRole.wallpaper);
    use(manifest.banner, SpaceAssetRole.banner);
    for (final s in manifest.stickers) {
      use(s, SpaceAssetRole.sticker);
    }
    use(manifest.nudgeSound, SpaceAssetRole.nudgeSound);
    use(manifest.messageSound, SpaceAssetRole.messageSound);
    use(manifest.music?.file, SpaceAssetRole.profileMusic);
    for (final name in byName.keys) {
      if (name != manifestName && !roles.containsKey(name)) {
        throw SpacePackageException(SpaceRejectReason.unknownFile, '$name no lo usa space.json');
      }
    }

    final files = <String, Uint8List>{};
    final media = <String, SpaceMediaInfo>{};
    roles.forEach((path, role) {
      final data = take(byName[path]!, role.maxBytes);
      if (sha256Hex(data) != manifest.sha256[path]) {
        throw SpacePackageException(SpaceRejectReason.badHash, '$path no coincide con su huella');
      }
      media[path] = inspectMedia(path, data, role);
      files[path] = data;
    });
    return NudgeSpace(manifest, Map.unmodifiable(files), Map.unmodifiable(media));
  }

  /// Arma un paquete: calcula las huellas, escribe space.json canónico y los
  /// archivos sin comprimir, y lo vuelve a validar con [parse] antes de
  /// devolverlo (lo que sale de aquí pasa los mismos controles que lo que llega).
  static Uint8List build(SpaceManifest draft, Map<String, Uint8List> files) {
    final used = draft.files;
    final missing = used.where((f) => !files.containsKey(f)).toList();
    if (missing.isNotEmpty) {
      throw SpacePackageException(SpaceRejectReason.missingFile, 'Faltan ${missing.join(', ')}');
    }
    final manifest = SpaceManifest(
      rev: draft.rev,
      name: draft.name,
      baseTheme: draft.baseTheme,
      eInkMode: draft.eInkMode,
      headline: draft.headline,
      bio: draft.bio,
      colors: draft.colors,
      displayFont: draft.displayFont,
      bodyFont: draft.bodyFont,
      fontFellBack: false,
      wallpaper: draft.wallpaper,
      banner: draft.banner,
      stickers: draft.stickers,
      nudgeSound: draft.nudgeSound,
      messageSound: draft.messageSound,
      music: draft.music,
      sha256: {for (final f in used) f: sha256Hex(files[f]!)},
      tokensVersion: draft.tokensVersion,
    );
    final zip = writeStoredZip([
      (manifestName, Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson())))),
      for (final f in used) (f, files[f]!),
    ]);
    parse(zip);
    return zip;
  }
}

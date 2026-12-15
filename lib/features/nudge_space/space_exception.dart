/// Motivo por el que se rechazó un paquete .nudgespace.
enum SpaceRejectReason {
  /// El archivo supera el peso total permitido.
  packageTooLarge,

  /// No es un zip válido, está truncado, cifrado, alterado o repite nombres.
  badZip,

  /// Tiene más entradas de las permitidas.
  tooManyEntries,

  /// Lo descomprimido supera lo declarado o el total permitido.
  zipBomb,

  /// Un archivo supera el peso permitido para su función.
  fileTooLarge,

  /// space.json no es válido.
  badManifest,

  /// Algún texto apunta fuera del paquete (http, ws, ftp, data:, //...).
  remoteUrl,

  /// Ruta absoluta, con "..", barras invertidas o caracteres raros.
  invalidPath,

  /// space.json nombra un archivo que no está en el paquete.
  missingFile,

  /// El paquete trae un archivo que space.json no usa.
  unknownFile,

  /// Más stickers de los permitidos.
  tooManyStickers,

  /// Extensión fuera de la lista blanca o que no sirve para ese campo.
  unsupportedType,

  /// Los bytes reales no son del formato que dice la extensión.
  badMagic,

  /// Dimensiones o cuadros por encima de lo seguro.
  resolution,

  /// Un audio dura más de lo permitido para su función.
  tooLong,

  /// El archivo no coincide con su huella SHA-256 de space.json.
  badHash,

  /// space.json es de una versión más nueva de Nudge: se guarda sin aplicar.
  unsupportedVersion,

  /// El paquete es más viejo que el que ya está guardado (anti-rollback).
  staleRevision,
}

/// Rechazo controlado: nunca se lanza otra cosa desde el parser.
class SpacePackageException implements Exception {
  final SpaceRejectReason reason;
  final String message;

  /// En una bomba zip, cuántos bytes se llegaron a inflar antes de cortar.
  final int? bytesInflated;

  const SpacePackageException(this.reason, this.message, {this.bytesInflated});

  @override
  String toString() => 'SpacePackageException(${reason.name}): $message';
}

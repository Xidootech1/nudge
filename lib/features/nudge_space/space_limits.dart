/// Límites duros de un paquete Nudge Space. Se comprueban al importar y al
/// recibir: un remitente con una app modificada se salta los del editor.
///
/// KB = 1024 bytes. Los de peso los fijó Asahel; los de resolución y cuadros
/// siguen la propuesta del plan (Plan-Nudge-Space.md §5.4) para no causar
/// OOM en un Android de gama media.
class SpaceLimits {
  SpaceLimits._();

  static const int maxPackageBytes = 1536 * 1024; // 1.5 MB
  static const int maxUncompressedBytes = 1536 * 1024;
  static const int maxManifestBytes = 32 * 1024;
  static const int maxBackgroundBytes = 300 * 1024;
  static const int maxAudioLoopBytes = 250 * 1024;
  static const int maxStickerBytes = 150 * 1024;
  static const int maxNudgeSoundBytes = 32 * 1024;
  static const int maxStickers = 4;

  /// space.json + fondo + loop + sonido de Nudge + 4 stickers.
  static const int maxEntries = 8;

  /// Fondo: lado largo y lado corto (1080 x 2400, vertical u horizontal).
  static const int maxBackgroundSide = 2400;
  static const int maxBackgroundShortSide = 1080;
  static const int maxStickerSide = 320;

  static const int maxGifFrames = 60;

  /// ancho x alto x cuadros: lo que habría que decodificar en total.
  static const int maxAnimationPixels = 3000000;

  static const int maxNameLength = 40;
  static const int maxPathLength = 100;
}

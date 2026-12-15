/// Límites duros de Nudge Space. Son los de `customThemeSchema.limits` en
/// `assets/themes/theme.tokens.json` (`test/nudge_space_package_test.dart`
/// exige que coincidan). Se comprueban al importar y otra vez al recibir: un
/// remitente con una app modificada se salta los del editor.
///
/// KB = 1024 bytes.
class SpaceLimits {
  SpaceLimits._();

  // ── Paquete .nudgespace (lo que viaja por E2EE) ──
  static const int maxPackageBytes = 1572864; // 1.5 MB
  static const int maxUncompressedBytes = maxPackageBytes;
  static const int maxManifestBytes = 32 * 1024;

  /// space.json + fondo + portada + 4 stickers + 2 alertas + música.
  static const int maxEntries = 10;

  static const int maxWallpaperBytes = 307200; // 300 KB
  static const int maxBannerBytes = 307200;
  static const int maxStickerBytes = 256000; // 250 KB
  static const int maxAlertSoundBytes = 102400; // 100 KB
  static const int maxProfileMusicBytes = 409600; // 400 KB
  static const int maxStickers = 4;

  // ── Duración ──
  static const int maxAlertSoundMs = 3000;
  static const int maxProfileMusicShareMs = 30000;

  /// Margen por redondeo del último cuadro o página.
  static const int durationToleranceMs = 50;

  // ── Copias locales (themes/<id>/), antes de preparar la versión E2EE ──
  static const int maxWallpaperLocalBytes = 1048576; // 1 MB
  static const int maxStickerLocalBytes = 512000; // 500 KB
  static const int maxProfileMusicLocalBytes = 3145728; // 3 MB
  static const int maxCustomFontBytes = 2097152; // 2 MB

  // ── Resolución ──
  /// Fondo: lado largo y lado corto (1080 x 2400, vertical u horizontal).
  static const int maxWallpaperSide = 2400;
  static const int maxWallpaperShortSide = 1080;

  /// Portada del perfil: mismo tope que el fondo.
  static const int maxBannerSide = 2400;
  static const int maxBannerShortSide = 1080;
  static const int maxStickerSide = 512;
  static const int maxGifFrames = 60;

  /// ancho x alto x cuadros: lo que habría que decodificar en total (~32 MB RGBA).
  static const int maxAnimationPixels = 8000000;

  /// Lo más grande que el importador acepta decodificar de una foto original.
  static const int maxImportSide = 16384;
  static const int maxImportPixels = 50000000;

  /// Peso máximo de un archivo de imagen que se acepta para importar.
  static const int maxImportImageBytes = 32 * 1024 * 1024;

  // ── Texto ──
  static const int maxNameLength = 40;
  static const int maxHeadlineLength = 60;
  static const int maxBioLength = 280;
  static const int maxTitleLength = 60;
  static const int maxFileNameLength = 40;
}

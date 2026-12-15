import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Categorías de paquetes tipográficos OFL-1.1 empaquetados offline en Nudge.
enum NudgeFontCategory {
  systemSecurity,
  aero09,
  eInkPaper,
  nudgeSpace,
  customUser,
}

/// Metadatos de una fuente disponible en Nudge.
class NudgeFontMeta {
  const NudgeFontMeta({
    required this.family,
    required this.displayName,
    required this.category,
    required this.supportsBody,
    this.licenseAssetPath,
  });

  final String family;
  final String displayName;
  final NudgeFontCategory category;
  final bool supportsBody;
  final String? licenseAssetPath;
}

/// Excepción controlada al validar o cargar una fuente personalizada local.
class FontValidationException implements Exception {
  const FontValidationException(this.message);
  final String message;

  @override
  String toString() => 'FontValidationException: $message';
}

/// Registro central y offline de tipografías para Nudge.
///
/// Reglas de seguridad:
/// - Nunca realiza peticiones de red ni utiliza google_fonts en vivo.
/// - Protege `IBMPlexMono` como fuente inmutable para códigos 2FA y números
///   de seguridad.
/// - Valida magic bytes reales, tamaño máximo (2 MB) y rutas locales antes de
///   registrar fuentes `.ttf`/`.otf` subidas por el usuario vía `FontLoader`.
class NudgeFontRegistry {
  NudgeFontRegistry._();

  static final NudgeFontRegistry instance = NudgeFontRegistry._();

  /// Fuente inmutable para seguridad (números de seguridad, 2FA, hashes).
  static const String securityMonoFamily = 'IBMPlexMono';

  /// Fuente base de interfaz (fallback seguro).
  static const String defaultUiFamily = 'Inter';

  /// Fuente recomendada por defecto en modo E-Ink Paper.
  static const String defaultEInkFamily = 'Literata';

  /// Límite estricto por archivo de fuente personalizada (2 MB).
  static const int maxCustomFontBytes = 2 * 1024 * 1024;

  /// Prefijo obligatorio para fuentes cargadas por el usuario.
  /// Impide sobreescribir familias reservadas del sistema.
  static const String customFamilyPrefix = 'CustomTheme_';

  /// Familias permitidas cuando E-Ink Paper o Modo Lectura están activos.
  static const Set<String> readingSafeFamilies = <String>{
    'Inter',
    'Literata',
    'AtkinsonHyperlegible',
  };

  /// Lista blanca de fuentes OFL-1.1 empaquetadas en `assets/fonts/`.
  static const List<NudgeFontMeta> bundledFonts = <NudgeFontMeta>[
    NudgeFontMeta(
      family: 'IBMPlexMono',
      displayName: 'IBM Plex Mono',
      category: NudgeFontCategory.systemSecurity,
      supportsBody: false,
      licenseAssetPath: 'assets/fonts/ibm_plex_mono/OFL.txt',
    ),
    NudgeFontMeta(
      family: 'Inter',
      displayName: 'Inter',
      category: NudgeFontCategory.systemSecurity,
      supportsBody: true,
      licenseAssetPath: 'assets/fonts/inter/OFL.txt',
    ),
    NudgeFontMeta(
      family: 'Exo2',
      displayName: 'Exo 2',
      category: NudgeFontCategory.aero09,
      supportsBody: false,
      licenseAssetPath: 'assets/fonts/exo2/OFL.txt',
    ),
    NudgeFontMeta(
      family: 'Nunito',
      displayName: 'Nunito',
      category: NudgeFontCategory.aero09,
      supportsBody: true,
      licenseAssetPath: 'assets/fonts/nunito/OFL.txt',
    ),
    NudgeFontMeta(
      family: 'Literata',
      displayName: 'Literata',
      category: NudgeFontCategory.eInkPaper,
      supportsBody: true,
      licenseAssetPath: 'assets/fonts/literata/OFL.txt',
    ),
    NudgeFontMeta(
      family: 'AtkinsonHyperlegible',
      displayName: 'Atkinson Hyperlegible',
      category: NudgeFontCategory.eInkPaper,
      supportsBody: true,
      licenseAssetPath: 'assets/fonts/atkinson/OFL.txt',
    ),
    NudgeFontMeta(
      family: 'Syne',
      displayName: 'Syne',
      category: NudgeFontCategory.nudgeSpace,
      supportsBody: false,
      licenseAssetPath: 'assets/fonts/syne/OFL.txt',
    ),
    NudgeFontMeta(
      family: 'Silkscreen',
      displayName: 'Silkscreen',
      category: NudgeFontCategory.nudgeSpace,
      supportsBody: false,
      licenseAssetPath: 'assets/fonts/silkscreen/OFL.txt',
    ),
    NudgeFontMeta(
      family: 'Fraunces',
      displayName: 'Fraunces',
      category: NudgeFontCategory.nudgeSpace,
      supportsBody: true,
      licenseAssetPath: 'assets/fonts/fraunces/OFL.txt',
    ),
    NudgeFontMeta(
      family: 'PirataOne',
      displayName: 'Pirata One',
      category: NudgeFontCategory.nudgeSpace,
      supportsBody: false,
      licenseAssetPath: 'assets/fonts/pirata_one/OFL.txt',
    ),
  ];

  static final Set<String> _bundledFamilyNames =
      bundledFonts.map((f) => f.family).toSet();

  final Set<String> _loadedCustomFamilies = <String>{};
  bool _licensesRegistered = false;

  Set<String> get loadedCustomFamilies =>
      Set<String>.unmodifiable(_loadedCustomFamilies);

  /// Registra los archivos `OFL.txt` locales en `LicenseRegistry` de Flutter
  /// para cumplir con SIL OFL-1.1 y AGPL-3.0 sin acceso a red.
  void registerOflLicenses() {
    if (_licensesRegistered) return;
    _licensesRegistered = true;

    LicenseRegistry.addLicense(() async* {
      for (final font in bundledFonts) {
        final path = font.licenseAssetPath;
        if (path == null) continue;
        try {
          final licenseText = await rootBundle.loadString(path);
          yield LicenseEntryWithLineBreaks(
            <String>[font.displayName],
            licenseText,
          );
        } catch (_) {
          // Si un paquete opcional no fue empaquetado todavía, no bloquea el arranque.
        }
      }
    });
  }

  /// Valida un identificador de tema para construir el nombre prefijado de fuente.
  static String buildCustomFamilyName(String rawThemeId) {
    final sanitized = rawThemeId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
    if (sanitized.isEmpty || sanitized.length > 48) {
      throw const FontValidationException(
        'Identificador de tema inválido para fuente personalizada.',
      );
    }
    return '$customFamilyPrefix$sanitized';
  }

  /// Verifica que la ruta no contenga esquemas de red ni path traversal.
  static void assertSafeRelativeAssetPath(String path) {
    final lower = path.trim().toLowerCase();
    if (lower.isEmpty) {
      throw const FontValidationException('Ruta de fuente vacía.');
    }
    const forbiddenSchemes = <String>[
      'http://',
      'https://',
      'ws://',
      'wss://',
      'ftp://',
      'data:',
      'javascript:',
    ];
    for (final scheme in forbiddenSchemes) {
      if (lower.startsWith(scheme) || lower.contains(scheme)) {
        throw FontValidationException(
          'Se bloqueó una URL externa en la ruta de fuente: $path',
        );
      }
    }
    if (path.startsWith('/') ||
        path.startsWith(r'\') ||
        path.contains('..') ||
        path.contains('\u0000')) {
      throw FontValidationException(
        'Ruta insegura o intento de path traversal detectado: $path',
      );
    }
  }

  /// Verifica los magic bytes reales de archivos TrueType (.ttf) u OpenType (.otf).
  ///
  /// - TTF estándar: `00 01 00 00`
  /// - TTF Apple: `74 72 75 65` ("true")
  /// - OTF CFF: `4F 54 54 4F` ("OTTO")
  static bool hasValidFontMagicBytes(Uint8List bytes) {
    if (bytes.length < 4) return false;
    final b0 = bytes[0];
    final b1 = bytes[1];
    final b2 = bytes[2];
    final b3 = bytes[3];

    final isTtfStandard = b0 == 0x00 && b1 == 0x01 && b2 == 0x00 && b3 == 0x00;
    final isTtfApple = b0 == 0x74 && b1 == 0x72 && b2 == 0x75 && b3 == 0x65;
    final isOtfCff = b0 == 0x4F && b1 == 0x54 && b2 == 0x54 && b3 == 0x4F;

    return isTtfStandard || isTtfApple || isOtfCff;
  }

  /// Valida bytes en memoria antes de copiar o registrar una fuente del usuario.
  static void validateFontBytes(Uint8List bytes) {
    if (bytes.isEmpty) {
      throw const FontValidationException('El archivo de fuente está vacío.');
    }
    if (bytes.lengthInBytes > maxCustomFontBytes) {
      throw FontValidationException(
        'La fuente supera el límite de ${maxCustomFontBytes ~/ (1024 * 1024)} MB.',
      );
    }
    if (!hasValidFontMagicBytes(bytes)) {
      throw const FontValidationException(
        'Cabecera binaria inválida. Solo se admiten archivos .ttf u .otf reales.',
      );
    }
  }

  /// Carga una fuente personalizada desde bytes locales ya validados
  /// usando `FontLoader` de Flutter (100 % offline).
  Future<String> loadCustomFontFromBytes({
    required String themeId,
    required Uint8List bytes,
  }) async {
    validateFontBytes(bytes);
    final familyName = buildCustomFamilyName(themeId);

    final loader = FontLoader(familyName);
    loader.addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
    await loader.load();

    _loadedCustomFamilies.add(familyName);
    return familyName;
  }

  /// Carga una fuente personalizada desde el almacenamiento privado de la app.
  Future<String> loadCustomFontFromFile({
    required String themeId,
    required File localFontFile,
  }) async {
    if (!await localFontFile.exists()) {
      throw const FontValidationException(
        'El archivo local de fuente no existe.',
      );
    }
    final length = await localFontFile.length();
    if (length > maxCustomFontBytes) {
      throw FontValidationException(
        'La fuente supera el límite de ${maxCustomFontBytes ~/ (1024 * 1024)} MB.',
      );
    }
    final bytes = await localFontFile.readAsBytes();
    return loadCustomFontFromBytes(themeId: themeId, bytes: bytes);
  }

  /// Resuelve una familia tipográfica segura respetando el Escudo de Seguridad,
  /// el modo E-Ink Paper y la lista blanca offline.
  String resolveSafeFontFamily(
    String? requestedFamily, {
    bool isSecurityField = false,
    bool isEInkMode = false,
    bool isReadingMode = false,
    bool forBodyText = false,
  }) {
    // Escudo de Seguridad: códigos 2FA y números de seguridad son inmutables.
    if (isSecurityField) {
      return securityMonoFamily;
    }

    // E-Ink Paper / Modo Lectura prioriza tipografías de alta legibilidad.
    if (isEInkMode || isReadingMode) {
      if (requestedFamily != null &&
          readingSafeFamilies.contains(requestedFamily)) {
        return requestedFamily;
      }
      return isEInkMode ? defaultEInkFamily : defaultUiFamily;
    }

    if (requestedFamily == null || requestedFamily.trim().isEmpty) {
      return defaultUiFamily;
    }

    final family = requestedFamily.trim();

    if (_bundledFamilyNames.contains(family)) {
      if (forBodyText) {
        final meta = bundledFonts.firstWhere((f) => f.family == family);
        return meta.supportsBody ? family : defaultUiFamily;
      }
      return family;
    }

    if (family.startsWith(customFamilyPrefix) &&
        _loadedCustomFamilies.contains(family)) {
      return family;
    }

    // Fallback silencioso ante fuentes no autorizadas o no cargadas.
    return defaultUiFamily;
  }

  @visibleForTesting
  void resetCustomFamiliesForTest() {
    _loadedCustomFamilies.clear();
  }
}

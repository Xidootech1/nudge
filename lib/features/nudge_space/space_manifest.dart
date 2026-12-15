import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../core/font_registry.dart';
import '../../core/nudge_theme_engine.dart';
import '../../core/wcag.dart';
import 'space_exception.dart';
import 'space_limits.dart';

/// Versión del formato de space.json que entiende esta app.
const int spaceSchemaVersion = 2;

/// Las 10 claves de color de un Space: las de `themes.aero_09.color.*` en los
/// tokens, sin `danger`/`onDanger` (son del Escudo y no se tocan).
const spaceColorKeys = [
  'bg',
  'surface',
  'surfaceGlass',
  'borderSpecular',
  'primary',
  'onPrimary',
  'accent',
  'onAccent',
  'text',
  'textMuted',
];

/// Colores que pidió el contacto, en oscuro y en claro.
class SpaceColors {
  const SpaceColors({required this.dark, required this.light});

  final Map<String, Color> dark;
  final Map<String, Color> light;

  Map<String, Color> of(Brightness b) => b == Brightness.dark ? dark : light;

  /// Paleta lista para pintar: corrige el contraste a WCAG AA aunque el
  /// remitente use una app modificada. `danger` sale siempre del tema base.
  NudgePalette palette(Brightness b) {
    final c = legible(of(b));
    final base = b == Brightness.dark ? NudgePalettes.aeroDark : NudgePalettes.aeroLight;
    return NudgePalette(
      brightness: b,
      bg: c['bg']!,
      surface: c['surface']!,
      surfaceGlass: c['surfaceGlass']!,
      borderSpecular: c['borderSpecular']!,
      primary: c['primary']!,
      onPrimary: c['onPrimary']!,
      accent: c['accent']!,
      onAccent: c['onAccent']!,
      text: c['text']!,
      textMuted: c['textMuted']!,
      danger: base.danger,
      onDanger: base.onDanger,
    );
  }

  /// Auto-corrección: texto ≥ 4.5:1 sobre fondo, superficie y vidrio; acentos
  /// y bordes ≥ 3:1. Solo se acercan a blanco o negro lo justo.
  ///
  /// Si fondo y superficies quedan en lados opuestos (uno claro y otro
  /// oscuro), ningún texto sirve para los dos: entonces las superficies se
  /// acercan al fondo lo justo para que el texto del fondo también se lea.
  static Map<String, Color> legible(Map<String, Color> raw) {
    const white = Color(0xFFFFFFFF);
    const black = Color(0xFF000000);
    final c = Map<String, Color>.of(raw);
    final bg = Color(c['bg']!.toARGB32() | 0xFF000000); // el fondo siempre opaco
    c['bg'] = bg;
    // El polo (blanco o negro) que mejor se lee sobre el fondo: siempre ≥ 4.58.
    final pole = Wcag.contrast(white, bg) >= Wcag.contrast(black, bg) ? white : black;

    bool fits(Color fg, List<Color> backs, double min) =>
        backs.every((b) => Wcag.contrast(Wcag.over(fg, b), b) >= min);

    // Superficie y vidrio: que el polo del fondo se lea también sobre ellas.
    Color keepReadable(String key) {
      final seen = Wcag.over(c[key]!, bg);
      if (Wcag.contrast(pole, seen) >= Wcag.textMin) return c[key]!;
      var lo = 0.0;
      var hi = 1.0;
      for (var i = 0; i < 20; i++) {
        final mid = (lo + hi) / 2;
        if (Wcag.contrast(pole, Color.lerp(seen, bg, mid)!) >= Wcag.textMin) {
          hi = mid;
        } else {
          lo = mid;
        }
      }
      return Color.lerp(seen, bg, hi)!;
    }

    c['surface'] = keepReadable('surface');
    c['surfaceGlass'] = keepReadable('surfaceGlass');
    final surface = Wcag.over(c['surface']!, bg);
    final glass = Wcag.over(c['surfaceGlass']!, bg);

    Color fitAll(Color fg, List<Color> backs, double min, Color fallback) {
      var out = fg;
      for (var i = 0; i < 4; i++) {
        if (fits(out, backs, min)) return out;
        for (final b in backs) {
          if (Wcag.contrast(Wcag.over(out, b), b) < min) out = Wcag.ensure(out.withAlpha(255), b, min: min);
        }
      }
      if (fits(out, backs, min)) return out;
      // Último recurso: acercarlo al polo que sirve para todos los fondos.
      final from = fg.withAlpha(255);
      for (var t = 0.05; t < 1; t += 0.05) {
        final candidate = Color.lerp(from, fallback, t)!;
        if (fits(candidate, backs, min)) return candidate;
      }
      return fallback;
    }

    Color poleFor(Color back) => Wcag.contrast(white, back) >= Wcag.contrast(black, back) ? white : black;

    c['text'] = fitAll(c['text']!, [bg, surface, glass], Wcag.textMin, pole);
    c['textMuted'] = fitAll(c['textMuted']!, [bg, surface, glass], Wcag.textMin, pole);
    c['primary'] = fitAll(c['primary']!, [bg, surface], Wcag.uiMin, pole);
    c['accent'] = fitAll(c['accent']!, [bg], Wcag.uiMin, pole);
    c['borderSpecular'] = fitAll(c['borderSpecular']!, [bg, surface], Wcag.uiMin, pole);
    final primary = Wcag.over(c['primary']!, bg);
    final accent = Wcag.over(c['accent']!, bg);
    c['onPrimary'] = fitAll(c['onPrimary']!, [primary], Wcag.textMin, poleFor(primary));
    c['onAccent'] = fitAll(c['onAccent']!, [accent], Wcag.textMin, poleFor(accent));
    return c;
  }

  /// Tema del contacto tal como lo pidió, sin corregir (solo para pruebas del
  /// Escudo: así se ve que nada de esto llega a las pantallas de seguridad).
  ThemeData toContactTheme({Brightness brightness = Brightness.light}) {
    final m = of(brightness);
    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      scaffoldBackgroundColor: m['bg'],
      canvasColor: m['bg'],
      colorScheme: ColorScheme(
        brightness: brightness,
        primary: m['primary']!,
        onPrimary: m['onPrimary']!,
        secondary: m['accent']!,
        onSecondary: m['onAccent']!,
        error: m['accent']!,
        onError: m['text']!,
        surface: m['surface']!,
        onSurface: m['text']!,
        outline: m['borderSpecular'],
      ),
      dividerColor: m['borderSpecular'],
    ).copyWith(
      textTheme: ThemeData(brightness: brightness).textTheme.apply(bodyColor: m['text'], displayColor: m['text']),
    );
  }
}

/// Música del perfil. `startsPaused` solo puede ser `true`.
class SpaceMusic {
  const SpaceMusic({required this.file, this.title});
  final String file;
  final String? title;
}

/// Contenido de space.json (formato 2). Ver `assets/themes/theme.tokens.json`
/// y el plan de Nudge Space.
///
/// ```json
/// {
///   "format": "nudgespace", "schemaVersion": 2, "tokensVersion": "2.0.0",
///   "rev": 7, "name": "Mi espacio", "baseTheme": "aero_09", "eInkMode": null,
///   "profile": {"headline": "...", "bio": "..."},
///   "color": {"dark": {...10 claves...}, "light": {...}},
///   "fonts": {"display": "Exo2", "body": "Nunito"},
///   "assets": {"wallpaper": "wallpaper.webp", "banner": "banner.webp",
///              "stickers": ["sticker_1.webp"], "nudgeSound": "nudge.ogg",
///              "messageSound": "msg.mp3",
///              "profileMusic": {"file": "music.ogg", "title": "...", "startsPaused": true}},
///   "sha256": {"wallpaper.webp": "<64 hex>", ...}
/// }
/// ```
/// Clave desconocida = rechazo. Cualquier texto con un esquema (`x:`) = rechazo.
class SpaceManifest {
  const SpaceManifest({
    required this.rev,
    required this.name,
    required this.baseTheme,
    this.eInkMode,
    this.headline,
    this.bio,
    this.colors,
    required this.displayFont,
    required this.bodyFont,
    required this.fontFellBack,
    this.wallpaper,
    this.banner,
    this.stickers = const [],
    this.nudgeSound,
    this.messageSound,
    this.music,
    this.sha256 = const {},
    this.tokensVersion,
  });

  final int rev;
  final String name;
  final NudgeBaseTheme baseTheme;
  final EInkMode? eInkMode;
  final String? headline;
  final String? bio;
  final SpaceColors? colors;
  final String displayFont;
  final String bodyFont;

  /// Alguna fuente pedida no estaba en la lista blanca y se cambió por una local.
  final bool fontFellBack;
  final String? wallpaper;
  final String? banner;
  final List<String> stickers;
  final String? nudgeSound;
  final String? messageSound;
  final SpaceMusic? music;

  /// Huella de cada archivo (nombre → hex en minúsculas).
  final Map<String, String> sha256;
  final String? tokensVersion;

  /// Todos los archivos que usa, sin repetir.
  List<String> get files => [
        ?wallpaper,
        ?banner,
        ...stickers,
        ?nudgeSound,
        ?messageSound,
        if (music != null) music!.file,
      ];

  static const _keys = {
    'format', 'schemaVersion', 'tokensVersion', 'rev', 'name', 'baseTheme', 'eInkMode', 'profile', //
    'color', 'fonts', 'assets', 'sha256',
  };
  static const _assetKeys = {'wallpaper', 'banner', 'stickers', 'nudgeSound', 'messageSound', 'profileMusic'};

  static Never _bad(String why) => throw SpacePackageException(SpaceRejectReason.badManifest, why);

  static SpaceManifest parse(Uint8List bytes) {
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      _bad('space.json no es JSON válido');
    }
    // Primero las URLs, en cualquier lugar (también en claves desconocidas).
    _scanForRemote(json);
    if (json is! Map<String, Object?>) _bad('space.json tiene que ser un objeto');
    if (json['format'] != 'nudgespace') _bad('No es un Nudge Space');
    final version = json['schemaVersion'];
    if (version is! int || version < spaceSchemaVersion) _bad('Versión de formato no admitida');
    if (version > spaceSchemaVersion) {
      throw SpacePackageException(
        SpaceRejectReason.unsupportedVersion,
        'Este diseño es de una versión más nueva de Nudge ($version)',
      );
    }
    _onlyKeys(json, _keys, 'space.json');

    final rev = json['rev'];
    if (rev is! int || rev < 1 || rev > 0x7FFFFFFF) _bad('rev tiene que ser un entero positivo');

    final name = _text(json['name'], 'name', SpaceLimits.maxNameLength, required: true)!;
    final tokensVersion = _text(json['tokensVersion'], 'tokensVersion', 16);

    final baseId = json['baseTheme'];
    if (baseId is! String || !NudgeBaseTheme.values.any((b) => b.id == baseId)) _bad('baseTheme desconocido');
    final base = NudgeBaseTheme.fromId(baseId);
    EInkMode? eInk;
    final eInkId = json['eInkMode'];
    if (eInkId != null) {
      if (eInkId is! String || !EInkMode.values.any((m) => m.id == eInkId)) _bad('eInkMode desconocido');
      if (base != NudgeBaseTheme.eInkPaper) _bad('eInkMode solo va con e_ink_paper');
      eInk = EInkMode.fromId(eInkId);
    }

    String? headline;
    String? bio;
    final profile = json['profile'];
    if (profile != null) {
      final p = _map(profile, 'profile');
      _onlyKeys(p, const {'headline', 'bio'}, 'profile');
      headline = _text(p['headline'], 'headline', SpaceLimits.maxHeadlineLength, multiline: false);
      bio = _text(p['bio'], 'bio', SpaceLimits.maxBioLength, multiline: true);
    }

    SpaceColors? colors;
    final c = json['color'];
    if (c != null) {
      final m = _map(c, 'color');
      _onlyKeys(m, const {'dark', 'light'}, 'color');
      if (!m.containsKey('dark') || !m.containsKey('light')) _bad('color necesita dark y light');
      colors = SpaceColors(dark: _colorSet(m['dark'], 'dark'), light: _colorSet(m['light'], 'light'));
    }

    // Fuentes: solo las OFL incluidas. Otra cualquiera cae a una local.
    final registry = NudgeFontRegistry.instance;
    final eInkFonts = base == NudgeBaseTheme.eInkPaper;
    var display = eInkFonts ? 'Literata' : 'Exo2';
    var body = eInkFonts ? 'Literata' : 'Nunito';
    var fellBack = false;
    final f = json['fonts'];
    if (f != null) {
      final m = _map(f, 'fonts');
      _onlyKeys(m, const {'display', 'body'}, 'fonts');
      String pick(Object? requested, String fallback, {required bool forBody}) {
        if (requested == null) return fallback;
        // Solo las incluidas: una CustomTheme_ local del receptor no cuenta.
        final asked = requested is String ? requested.trim() : '';
        final bundled = NudgeFontRegistry.bundledFonts.any((x) => x.family == asked);
        final got = registry.resolveSafeFontFamily(
          bundled ? asked : null,
          isEInkMode: eInkFonts,
          forBodyText: forBody,
        );
        if (got != asked) fellBack = true;
        return got;
      }

      display = pick(m['display'], display, forBody: false);
      body = pick(m['body'], body, forBody: true);
    }

    String? wallpaper;
    String? banner;
    String? nudgeSound;
    String? messageSound;
    SpaceMusic? music;
    var stickers = const <String>[];
    final a = json['assets'];
    if (a != null) {
      final m = _map(a, 'assets');
      _onlyKeys(m, _assetKeys, 'assets');
      String? path(String key) {
        final v = m[key];
        if (v == null) return null;
        if (v is! String) _bad('$key tiene que ser un nombre de archivo');
        return validatePath(v);
      }

      wallpaper = path('wallpaper');
      banner = path('banner');
      nudgeSound = path('nudgeSound');
      messageSound = path('messageSound');
      final rawStickers = m['stickers'] ?? const <Object?>[];
      if (rawStickers is! List) _bad('stickers tiene que ser una lista');
      for (final s in rawStickers) {
        if (s is! String) _bad('Sticker inválido');
      }
      if (rawStickers.length > SpaceLimits.maxStickers) {
        throw SpacePackageException(
          SpaceRejectReason.tooManyStickers,
          '${rawStickers.length} stickers (máximo ${SpaceLimits.maxStickers})',
        );
      }
      stickers = List.unmodifiable([for (final s in rawStickers) validatePath(s as String)]);
      final pm = m['profileMusic'];
      if (pm != null) {
        final mm = _map(pm, 'profileMusic');
        _onlyKeys(mm, const {'file', 'title', 'startsPaused'}, 'profileMusic');
        if (mm['startsPaused'] != true) _bad('La música del perfil siempre empieza en pausa');
        final file = mm['file'];
        if (file is! String) _bad('profileMusic.file tiene que ser un nombre de archivo');
        music = SpaceMusic(file: validatePath(file), title: _text(mm['title'], 'title', SpaceLimits.maxTitleLength));
      }
    }

    final hashes = <String, String>{};
    final h = json['sha256'];
    if (h != null) {
      final m = _map(h, 'sha256');
      for (final e in m.entries) {
        final v = e.value;
        if (v is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(v)) _bad('Huella inválida para ${e.key}');
        hashes[validatePath(e.key)] = v;
      }
    }

    final manifest = SpaceManifest(
      rev: rev,
      name: name,
      baseTheme: base,
      eInkMode: eInk,
      headline: headline,
      bio: bio,
      colors: colors,
      displayFont: display,
      bodyFont: body,
      fontFellBack: fellBack,
      wallpaper: wallpaper,
      banner: banner,
      stickers: stickers,
      nudgeSound: nudgeSound,
      messageSound: messageSound,
      music: music,
      sha256: Map.unmodifiable(hashes),
      tokensVersion: tokensVersion,
    );
    final used = manifest.files;
    if (used.toSet().length != used.length) _bad('Un archivo se usa dos veces');
    if (used.contains('space.json')) _bad('space.json no puede ser un recurso');
    if (hashes.keys.toSet().difference(used.toSet()).isNotEmpty || used.any((u) => !hashes.containsKey(u))) {
      _bad('sha256 tiene que nombrar exactamente los archivos usados');
    }
    return manifest;
  }

  /// space.json canónico (lo que escribe el empaquetador).
  Map<String, Object?> toJson() => {
        'format': 'nudgespace',
        'schemaVersion': spaceSchemaVersion,
        'tokensVersion': ?tokensVersion,
        'rev': rev,
        'name': name,
        'baseTheme': baseTheme.id,
        if (eInkMode != null) 'eInkMode': eInkMode!.id,
        if (headline != null || bio != null) 'profile': {'headline': ?headline, 'bio': ?bio},
        if (colors != null)
          'color': {
            'dark': {for (final k in spaceColorKeys) k: colorToHex(colors!.dark[k]!)},
            'light': {for (final k in spaceColorKeys) k: colorToHex(colors!.light[k]!)},
          },
        'fonts': {'display': displayFont, 'body': bodyFont},
        'assets': {
          'wallpaper': ?wallpaper,
          'banner': ?banner,
          if (stickers.isNotEmpty) 'stickers': stickers,
          'nudgeSound': ?nudgeSound,
          'messageSound': ?messageSound,
          if (music != null) 'profileMusic': {'file': music!.file, 'title': ?music!.title, 'startsPaused': true},
        },
        'sha256': sha256,
      };

  static Map<String, Object?> _map(Object? v, String what) {
    if (v is! Map<String, Object?>) _bad('$what tiene que ser un objeto');
    return v;
  }

  static void _onlyKeys(Map<String, Object?> m, Set<String> allowed, String where) {
    for (final k in m.keys) {
      if (!allowed.contains(k)) _bad('Campo desconocido "$k" en $where');
    }
  }

  static String? _text(Object? v, String what, int max, {bool required = false, bool multiline = false}) {
    if (v == null) {
      if (required) _bad('Falta $what');
      return null;
    }
    if (v is! String) _bad('$what tiene que ser texto');
    final t = v.trim();
    final control = multiline ? RegExp(r'[\u0000-\u0009\u000B-\u001F\u007F]') : RegExp(r'[\u0000-\u001F\u007F]');
    if ((required && t.isEmpty) || t.characters.length > max || control.hasMatch(t)) _bad('$what inválido');
    return t.isEmpty ? null : t;
  }

  static Map<String, Color> _colorSet(Object? v, String mode) {
    final m = _map(v, 'color.$mode');
    _onlyKeys(m, spaceColorKeys.toSet(), 'color.$mode');
    if (m.length != spaceColorKeys.length) _bad('color.$mode necesita ${spaceColorKeys.join(', ')}');
    return {for (final k in spaceColorKeys) k: parseHexColor(m[k])};
  }
}

/// "#RRGGBB" o "#RRGGBBAA" (alfa al final, como los Design Tokens).
Color parseHexColor(Object? v) {
  if (v is! String || !RegExp(r'^#([0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})$').hasMatch(v)) {
    throw SpacePackageException(SpaceRejectReason.badManifest, 'Color inválido: $v');
  }
  final hex = v.substring(1);
  final rgb = int.parse(hex.substring(0, 6), radix: 16);
  final a = hex.length == 8 ? int.parse(hex.substring(6), radix: 16) : 0xFF;
  return Color((a << 24) | rgb);
}

String colorToHex(Color c) {
  final argb = c.toARGB32();
  final rgb = (argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase();
  final a = (argb >> 24) & 0xFF;
  return a == 0xFF ? '#$rgb' : '#$rgb${a.toRadixString(16).padLeft(2, '0').toUpperCase()}';
}

// Esquema de 2+ letras seguido de ":" (http:, data:, content:, javascript:...)
// en cualquier lugar, o "//" al principio. Una sola letra ("C:") es una unidad
// de Windows: eso lo rechaza validatePath.
final _schemeAnywhere = RegExp(r'[A-Za-z][A-Za-z0-9+.\-]*://');
final _schemePrefix = RegExp(r'^\s*[A-Za-z][A-Za-z0-9+.\-]+:');

// En texto libre ("Nota: hola") un ":" es normal; solo se rechazan los
// esquemas que cargan algo sin "//".
final _dangerousScheme =
    RegExp(r'\b(data|javascript|vbscript|content|file|blob|intent|android-app|filesystem):', caseSensitive: false);

/// ¿Apunta fuera del paquete?
bool looksRemote(String s) =>
    _schemeAnywhere.hasMatch(s) || _schemePrefix.hasMatch(s) || s.startsWith('//') || s.startsWith(r'\\');

void _scanForRemote(Object? node) {
  if (node is String) {
    if (_schemeAnywhere.hasMatch(node) || _dangerousScheme.hasMatch(node) || node.trimLeft().startsWith('//') ||
        node.trimLeft().startsWith(r'\\')) {
      throw SpacePackageException(SpaceRejectReason.remoteUrl, 'space.json apunta fuera del paquete: "$node"');
    }
  } else if (node is Map) {
    for (final e in node.entries) {
      _scanForRemote(e.key);
      _scanForRemote(e.value);
    }
  } else if (node is List) {
    node.forEach(_scanForRemote);
  }
}

final _fileName = RegExp(r'^[a-z0-9_]{1,40}\.[a-z0-9]{2,4}$');

/// Nombre de archivo dentro del paquete: plano (sin carpetas), minúsculas,
/// números y "_", con una extensión. Sirve para los campos de space.json y
/// para los nombres del zip.
String validatePath(String p) {
  if (looksRemote(p)) {
    throw SpacePackageException(SpaceRejectReason.remoteUrl, 'Ruta remota: "$p"');
  }
  if (!_fileName.hasMatch(p)) {
    throw SpacePackageException(SpaceRejectReason.invalidPath, 'Ruta no permitida: "$p"');
  }
  return p;
}

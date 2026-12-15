import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'space_exception.dart';
import 'space_limits.dart';

/// Fuentes que un Space puede pedir: solo las OFL ya empaquetadas en
/// assets/fonts/ (declaradas en pubspec.yaml). Cualquier otra cae a
/// [fallback]: nunca se descarga nada.
class SpaceFonts {
  SpaceFonts._();
  static const String fallback = 'IBMPlexMono';
  static const Set<String> allowed = {'IBMPlexMono'};
}

/// Colores del contacto. Solo se aplican al fondo y a la lista del chat:
/// las pantallas de seguridad los ignoran (ver SecureTheme).
class SpaceColors {
  final Color background;
  final Color text;
  final Color accent;
  final Color border;
  const SpaceColors({required this.background, required this.text, required this.accent, required this.border});

  /// Tema del contacto tal como lo pidió, por ilegible que sea.
  ThemeData toContactTheme() {
    final dark = background.computeLuminance() < 0.5;
    return ThemeData(
      useMaterial3: true,
      brightness: dark ? Brightness.dark : Brightness.light,
      scaffoldBackgroundColor: background,
      canvasColor: background,
      colorScheme: ColorScheme(
        brightness: dark ? Brightness.dark : Brightness.light,
        primary: accent,
        onPrimary: text,
        secondary: accent,
        onSecondary: text,
        error: accent,
        onError: text,
        surface: background,
        onSurface: text,
        outline: border,
      ),
      dividerColor: border,
    ).copyWith(
      textTheme: ThemeData(brightness: dark ? Brightness.dark : Brightness.light).textTheme
          .apply(bodyColor: text, displayColor: text),
    );
  }
}

/// Contenido de space.json (versión 1, provisional hasta cerrar el plan).
///
/// ```json
/// {
///   "format": "nudgespace", "version": 1, "name": "Mi espacio",
///   "font": "IBMPlexMono",
///   "colors": {"background": "#RRGGBB", "text": "#RRGGBB",
///              "accent": "#RRGGBB", "border": "#RRGGBBAA"},
///   "background": "media/fondo.png", "audio": "media/loop.ogg",
///   "nudgeSound": "media/nudge.opus", "stickers": ["stickers/1.gif"]
/// }
/// ```
/// Todo es opcional salvo format, version y name. Claves desconocidas = rechazo.
class SpaceManifest {
  final String name;
  final String font;
  final bool fontFellBack;
  final SpaceColors? colors;
  final String? background;
  final String? audio;
  final String? nudgeSound;
  final List<String> stickers;

  const SpaceManifest({
    required this.name,
    required this.font,
    required this.fontFellBack,
    this.colors,
    this.background,
    this.audio,
    this.nudgeSound,
    this.stickers = const [],
  });

  static const _keys = {
    'format', 'version', 'name', 'font', 'colors', 'background', 'audio', 'nudgeSound', 'stickers', //
  };
  static const _colorKeys = ['background', 'text', 'accent', 'border'];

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
    for (final k in json.keys) {
      if (!_keys.contains(k)) _bad('Campo desconocido "$k"');
    }
    if (json['format'] != 'nudgespace' || json['version'] != 1) _bad('Formato o versión no admitidos');

    final name = json['name'];
    if (name is! String ||
        name.trim().isEmpty ||
        name.characters.length > SpaceLimits.maxNameLength ||
        RegExp(r'[\u0000-\u001F\u007F]').hasMatch(name)) {
      _bad('Nombre inválido');
    }

    final requested = json['font'];
    checkFontValue(requested);
    final font = requested is String && SpaceFonts.allowed.contains(requested) ? requested : SpaceFonts.fallback;
    final fellBack = json.containsKey('font') && font != requested;

    SpaceColors? colors;
    final c = json['colors'];
    if (c != null) {
      if (c is! Map<String, Object?> || c.length != 4 || !_colorKeys.every(c.containsKey)) {
        _bad('colors necesita exactamente ${_colorKeys.join(', ')}');
      }
      colors = SpaceColors(
        background: _color(c['background']),
        text: _color(c['text']),
        accent: _color(c['accent']),
        border: _color(c['border']),
      );
    }

    final fields = json;
    String? path(String key) {
      final v = fields[key];
      if (v == null) return null;
      if (v is! String) _bad('$key tiene que ser una ruta');
      return validatePath(v);
    }

    final rawStickers = json['stickers'] ?? const <Object?>[];
    if (rawStickers is! List) _bad('stickers tiene que ser una lista');
    if (rawStickers.length > SpaceLimits.maxStickers) {
      throw SpacePackageException(
        SpaceRejectReason.tooManyStickers,
        '${rawStickers.length} stickers (máximo ${SpaceLimits.maxStickers})',
      );
    }
    final stickers = <String>[];
    for (final s in rawStickers) {
      if (s is! String) _bad('Sticker inválido');
      stickers.add(validatePath(s));
    }

    return SpaceManifest(
      name: name.trim(),
      font: font,
      fontFellBack: fellBack,
      colors: colors,
      background: path('background'),
      audio: path('audio'),
      nudgeSound: path('nudgeSound'),
      stickers: List.unmodifiable(stickers),
    );
  }

  /// "#RRGGBB" o "#RRGGBBAA" (orden de los Design Tokens, como nudge-diseno).
  static Color _color(Object? v) {
    if (v is! String || !RegExp(r'^#([0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})$').hasMatch(v)) _bad('Color inválido: $v');
    final hex = v.substring(1);
    final rgb = int.parse(hex.substring(0, 6), radix: 16);
    final a = hex.length == 8 ? int.parse(hex.substring(6), radix: 16) : 0xFF;
    return Color((a << 24) | rgb);
  }
}

final _schemeAnywhere = RegExp(r'[A-Za-z][A-Za-z0-9+.\-]*://');
// Esquema de 2+ letras al principio (data:, javascript:, content:...). Una
// sola letra ("C:") es una unidad de Windows: eso lo rechaza validatePath.
final _schemePrefix = RegExp(r'^\s*[A-Za-z][A-Za-z0-9+.\-]+:');

/// ¿Apunta fuera del paquete?
bool looksRemote(String s) =>
    _schemeAnywhere.hasMatch(s) || _schemePrefix.hasMatch(s) || s.startsWith('//') || s.startsWith(r'\\');

void _scanForRemote(Object? node) {
  if (node is String) {
    if (_schemeAnywhere.hasMatch(node)) {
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

final _segment = RegExp(r'^[A-Za-z0-9_\-][A-Za-z0-9._\-]*$');

/// Ruta relativa dentro del paquete: segmentos de letras, números, ".", "_"
/// y "-", sin empezar por punto, sin "..", sin "/" inicial ni "\". Sirve igual
/// para los campos de space.json y para los nombres dentro del zip.
String validatePath(String p) {
  if (looksRemote(p)) {
    throw SpacePackageException(SpaceRejectReason.remoteUrl, 'Ruta remota: "$p"');
  }
  final parts = p.split('/');
  if (p.isEmpty || p.length > SpaceLimits.maxPathLength || parts.length > 3 || !parts.every(_segment.hasMatch)) {
    throw SpacePackageException(SpaceRejectReason.invalidPath, 'Ruta no permitida: "$p"');
  }
  return p;
}

/// La fuente pedida en un Space también se rechaza si apunta a la red.
void checkFontValue(Object? font) {
  if (font is String && looksRemote(font)) {
    throw SpacePackageException(SpaceRejectReason.remoteUrl, 'Fuente remota: "$font"');
  }
}

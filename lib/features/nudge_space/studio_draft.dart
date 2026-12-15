import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../core/nudge_theme_engine.dart';
import '../../core/wcag.dart';
import 'space_importer.dart';
import 'space_limits.dart';
import 'space_manifest.dart';
import 'space_media.dart';
import 'space_package.dart';

/// Borrador del Estudio S26: lo que la persona va armando antes de publicar.
/// Solo memoria; la pantalla guarda las copias locales con `SpaceStore`.
class StudioDraft extends ChangeNotifier {
  StudioDraft()
      : _dark = NudgePalettes.aeroDark.toTokenMap().map((k, v) => MapEntry(k, v)),
        _light = NudgePalettes.aeroLight.toTokenMap().map((k, v) => MapEntry(k, v)) {
    _dark.removeWhere((k, _) => !spaceColorKeys.contains(k));
    _light.removeWhere((k, _) => !spaceColorKeys.contains(k));
  }

  NudgeBaseTheme base = NudgeBaseTheme.aero09;
  EInkMode eInkMode = EInkMode.inkBw;
  String name = '';
  String headline = '';
  String bio = '';
  String displayFont = 'Exo2';
  String bodyFont = 'Nunito';

  /// Fuente propia (solo en este teléfono, `CustomTheme_<id>`). En el paquete
  /// viaja [displayFont].
  String? localDisplayFont;

  final Map<String, Color> _dark;
  final Map<String, Color> _light;

  ImportedImage? wallpaper;
  ImportedImage? banner;
  final List<ImportedImage> stickers = [];
  ImportedAudio? nudgeSound;
  ImportedAudio? messageSound;
  ImportedAudio? music;
  String? musicTitle;

  Map<String, Color> colors(Brightness b) => b == Brightness.dark ? _dark : _light;

  void setColor(Brightness b, String key, Color c) {
    if (!spaceColorKeys.contains(key)) throw ArgumentError.value(key, 'key');
    colors(b)[key] = c;
    notifyListeners();
  }

  /// Modo Normal: un color elegido en la rueda tiñe acento, botones y bordes;
  /// el resto sale del tema base y luego se corrige el contraste.
  void applyWheel(Brightness b, Color picked) {
    final c = colors(b);
    final opaque = picked.withAlpha(255);
    c['primary'] = opaque;
    c['accent'] = opaque;
    c['borderSpecular'] = Color.lerp(opaque, c['surface'], 0.35)!;
    final onDark = Wcag.contrast(const Color(0xFFFFFFFF), opaque) >= Wcag.contrast(const Color(0xFF000000), opaque);
    c['onPrimary'] = onDark ? const Color(0xFFFFFFFF) : const Color(0xFF000000);
    c['onAccent'] = c['onPrimary']!;
    autoCorrect(b);
  }

  /// "Auto-corregir contraste": texto ≥ 4.5:1, bordes y botones ≥ 3:1.
  void autoCorrect([Brightness? only]) {
    for (final b in only == null ? Brightness.values : [only]) {
      final fixed = SpaceColors.legible(colors(b));
      colors(b)
        ..clear()
        ..addAll(fixed);
    }
    notifyListeners();
  }

  /// Paleta tal como se ve (ya corregida, igual que la verá el contacto).
  NudgePalette palette(Brightness b) => base == NudgeBaseTheme.eInkPaper
      ? NudgePalettes.eInk(eInkMode)
      : SpaceColors(dark: _dark, light: _light).palette(b);

  void touch() => notifyListeners();

  /// Bytes que viajan cifrados (sin contar space.json, que pesa poco).
  int get e2eeBytes =>
      (wallpaper?.e2ee.length ?? 0) +
      (banner?.e2ee.length ?? 0) +
      stickers.fold<int>(0, (a, s) => a + s.e2ee.length) +
      (nudgeSound?.e2ee.length ?? 0) +
      (messageSound?.e2ee.length ?? 0) +
      (music?.e2ee.length ?? 0);

  bool get fitsBudget => e2eeBytes + SpaceLimits.maxManifestBytes ~/ 4 <= SpaceLimits.maxPackageBytes;

  bool get canAddSticker => stickers.length < SpaceLimits.maxStickers;

  /// Arma el paquete listo para publicar (ya validado por `build`).
  Uint8List buildPackage({required int rev}) {
    final files = <String, Uint8List>{};
    String? add(String name, Uint8List? bytes) {
      if (bytes == null) return null;
      files[name] = bytes;
      return name;
    }

    final draft = SpaceManifest(
      rev: rev,
      name: name.trim().isEmpty ? 'Mi espacio' : name.trim(),
      baseTheme: base,
      eInkMode: base == NudgeBaseTheme.eInkPaper ? eInkMode : null,
      headline: headline.trim().isEmpty ? null : headline.trim(),
      bio: bio.trim().isEmpty ? null : bio.trim(),
      colors: base == NudgeBaseTheme.eInkPaper
          ? null
          : SpaceColors(dark: Map.of(_dark), light: Map.of(_light)),
      displayFont: displayFont,
      bodyFont: bodyFont,
      fontFellBack: false,
      wallpaper: add('wallpaper.webp', wallpaper?.e2ee),
      banner: add('banner.webp', banner?.e2ee),
      stickers: [
        for (var i = 0; i < stickers.length; i++) add('sticker_${i + 1}.webp', stickers[i].e2ee)!,
      ],
      nudgeSound: nudgeSound == null ? null : add('nudge.${nudgeSound!.extension}', nudgeSound!.e2ee),
      messageSound: messageSound == null ? null : add('message.${messageSound!.extension}', messageSound!.e2ee),
      music: music == null
          ? null
          : SpaceMusic(
              file: add('music.${music!.extension}', music!.e2ee)!,
              title: (musicTitle?.trim().isEmpty ?? true) ? null : musicTitle!.trim(),
            ),
      tokensVersion: '2.0.0',
    );
    return NudgeSpacePackage.build(draft, files);
  }

  /// Rol de cada campo de medios del Estudio.
  static const roles = {
    'wallpaper': SpaceAssetRole.wallpaper,
    'banner': SpaceAssetRole.banner,
    'sticker': SpaceAssetRole.sticker,
    'nudgeSound': SpaceAssetRole.nudgeSound,
    'messageSound': SpaceAssetRole.messageSound,
    'music': SpaceAssetRole.profileMusic,
  };
}

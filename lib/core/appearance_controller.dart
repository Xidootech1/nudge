import 'dart:convert';
import 'dart:io' show File, FileMode;

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'nudge_theme_engine.dart';

/// Apariencia elegida: tema integrado, modo, submodo E-Ink, Modo Lectura y
/// si se muestran por defecto los diseños de los contactos.
///
/// Se guarda en `nudge_appearance.json` (soporte de la app), escrito con
/// `flush`, igual que `nudge_connection.json`. Solo local: no viaja a nada.
class AppearanceController extends ChangeNotifier {
  AppearanceController._();
  static final AppearanceController instance = AppearanceController._();

  static const fileName = 'nudge_appearance.json';

  NudgeBaseTheme _base = NudgeBaseTheme.aero09;
  Brightness _aeroBrightness = Brightness.dark;
  EInkMode _eInkMode = EInkMode.inkBw;
  bool _readingMode = false;
  bool _showContactDesigns = true;

  /// Para pruebas: dónde guardar (si no, el soporte de la app).
  @visibleForTesting
  Future<String> Function()? directoryOverride;

  NudgeBaseTheme get base => _base;
  Brightness get aeroBrightness => _aeroBrightness;
  EInkMode get eInkMode => _eInkMode;

  /// Modo Lectura global: tipografía legible y sin medios animados.
  bool get readingMode => _readingMode;

  /// Ajuste de S08: ver los diseños de los contactos salvo que se apague
  /// en un chat concreto.
  bool get showContactDesigns => _showContactDesigns;

  NudgePalette get palette => switch (_base) {
        NudgeBaseTheme.aero09 =>
          _aeroBrightness == Brightness.dark ? NudgePalettes.aeroDark : NudgePalettes.aeroLight,
        NudgeBaseTheme.eInkPaper => NudgePalettes.eInk(_eInkMode),
      };

  /// Un solo `ThemeData` para `MaterialApp`: el tema global nunca es un tema
  /// personalizado, solo uno de los integrados.
  ThemeData get themeData => NudgeThemeEngine.build(palette, readingMode: _readingMode);

  ThemeMode get themeMode => palette.brightness == Brightness.dark ? ThemeMode.dark : ThemeMode.light;

  Future<File> _file() async {
    final dir = await (directoryOverride?.call() ?? getApplicationSupportDirectory().then((d) => d.path));
    return File(p.join(dir, fileName));
  }

  Future<void> load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return;
      final j = jsonDecode(await f.readAsString());
      if (j is! Map) return;
      _base = NudgeBaseTheme.fromId(j['base'] as String?);
      _aeroBrightness = j['aero'] == 'light' ? Brightness.light : Brightness.dark;
      _eInkMode = EInkMode.fromId(j['eink'] as String?);
      _readingMode = j['reading'] == true;
      _showContactDesigns = j['contactDesigns'] != false;
      notifyListeners();
    } catch (_) {
      // Archivo dañado o sin soporte de la app (pruebas): valores por defecto.
    }
  }

  Future<void> _save() async {
    notifyListeners();
    try {
      final f = await _file();
      final raf = await f.open(mode: FileMode.write);
      await raf.writeString(jsonEncode({
        'base': _base.id,
        'aero': _aeroBrightness == Brightness.light ? 'light' : 'dark',
        'eink': _eInkMode.id,
        'reading': _readingMode,
        'contactDesigns': _showContactDesigns,
      }));
      await raf.flush();
      await raf.close();
    } catch (_) {}
  }

  Future<void> useAero(Brightness brightness) {
    _base = NudgeBaseTheme.aero09;
    _aeroBrightness = brightness;
    return _save();
  }

  Future<void> useEInk(EInkMode mode) {
    _base = NudgeBaseTheme.eInkPaper;
    _eInkMode = mode;
    return _save();
  }

  /// Alternador rápido: Aero ⇄ E-Ink, recordando el último submodo de cada uno.
  Future<void> toggleEInk() {
    _base = _base == NudgeBaseTheme.eInkPaper ? NudgeBaseTheme.aero09 : NudgeBaseTheme.eInkPaper;
    return _save();
  }

  /// Claro ⇄ oscuro dentro del tema actual (en E-Ink: papel ⇄ tinta nocturna).
  Future<void> toggleBrightness() {
    if (_base == NudgeBaseTheme.aero09) {
      _aeroBrightness = _aeroBrightness == Brightness.dark ? Brightness.light : Brightness.dark;
    } else {
      _eInkMode = _eInkMode == EInkMode.nightInk ? EInkMode.inkBw : EInkMode.nightInk;
    }
    return _save();
  }

  Future<void> setReadingMode(bool value) {
    _readingMode = value;
    return _save();
  }

  Future<void> setShowContactDesigns(bool value) {
    _showContactDesigns = value;
    return _save();
  }

  @visibleForTesting
  void resetForTest() {
    _base = NudgeBaseTheme.aero09;
    _aeroBrightness = Brightness.dark;
    _eInkMode = EInkMode.inkBw;
    _readingMode = false;
    _showContactDesigns = true;
  }
}

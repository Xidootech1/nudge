import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../core/chat_style.dart';
import '../../core/nudge_theme_engine.dart';
import 'space_package.dart';

/// El diseño de un contacto (o el mío en vista previa) ya listo para pintar.
///
/// Los colores salen corregidos a WCAG AA ([SpaceColors.palette]) y `danger`
/// es siempre el del tema base. Si el contacto eligió E-Ink, su paleta es la
/// integrada de ese modo: un Space no trae colores saturados a E-Ink.
class SpaceDesign {
  SpaceDesign._(this.space, this.palette, this.theme, this.chatStyle, this.wallpaper);

  final NudgeSpace space;
  final NudgePalette palette;
  final ThemeData theme;
  final ChatStyle chatStyle;

  /// Fondo del chat (null si no trae, o si hay que apagar medios).
  final Uint8List? wallpaper;

  /// null cuando no corresponde mostrar el diseño: no hay Space, el usuario
  /// lo apagó, o yo estoy en E-Ink o en Modo Lectura (ahí manda mi tema).
  static SpaceDesign? resolve(
    NudgeSpace? space, {
    required Brightness brightness,
    required bool viewerEInk,
    required bool readingMode,
    bool enabled = true,
  }) {
    if (space == null || !enabled || viewerEInk || readingMode) return null;
    final m = space.manifest;
    final NudgePalette palette;
    if (m.baseTheme == NudgeBaseTheme.eInkPaper) {
      palette = NudgePalettes.eInk(m.eInkMode ?? EInkMode.inkBw);
    } else if (m.colors != null) {
      palette = m.colors!.palette(brightness);
    } else {
      palette = brightness == Brightness.dark ? NudgePalettes.aeroDark : NudgePalettes.aeroLight;
    }
    final theme = NudgeThemeEngine.build(palette, displayFont: m.displayFont, bodyFont: m.bodyFont);
    final suppress = theme.extension<NudgeThemeExt>()?.suppressRichMedia ?? false;
    final wallpaper = m.wallpaper == null || suppress ? null : space.files[m.wallpaper!];
    return SpaceDesign._(space, palette, theme, ChatStyle.fromPalette(palette), wallpaper);
  }
}

/// Aplica un [SpaceDesign] SOLO al subárbol que envuelve (la lista de mensajes
/// del chat o la pantalla del Space). Nunca toca el `ThemeData` de
/// `MaterialApp`, y lo que va dentro de [SecureTheme] sigue con el tema base.
///
/// Las animaciones (stickers, GIF) se pausan con `TickerMode` cuando la app no
/// está en primer plano o si [animate] es false.
class SpaceThemeScope extends StatefulWidget {
  const SpaceThemeScope({super.key, required this.design, required this.child, this.animate = true});

  final SpaceDesign? design;
  final Widget child;
  final bool animate;

  /// Estilo de chat del diseño activo más cercano, o null si no hay.
  static ChatStyle? chatStyleOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_SpaceScopeData>()?.design.chatStyle;

  @override
  State<SpaceThemeScope> createState() => _SpaceThemeScopeState();
}

class _SpaceThemeScopeState extends State<SpaceThemeScope> with WidgetsBindingObserver {
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final s = WidgetsBinding.instance.lifecycleState;
    _foreground = s == null || s == AppLifecycleState.resumed;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final fg = state == AppLifecycleState.resumed;
    if (fg != _foreground) setState(() => _foreground = fg);
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.design;
    final ticking = TickerMode(enabled: widget.animate && _foreground, child: widget.child);
    if (d == null) return ticking;
    Widget body = ticking;
    if (d.wallpaper != null) {
      body = Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: Image.memory(
              d.wallpaper!,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              excludeFromSemantics: true,
              // Si no se puede decodificar, el color de fondo del tema.
              errorBuilder: (_, _, _) => ColoredBox(color: d.palette.bg),
            ),
          ),
          body,
        ],
      );
    }
    return _SpaceScopeData(
      design: d,
      child: Theme(
        data: d.theme,
        child: DefaultTextStyle.merge(
          style: TextStyle(color: d.palette.text, fontFamily: d.theme.extension<NudgeThemeExt>()?.bodyFont),
          child: body,
        ),
      ),
    );
  }
}

class _SpaceScopeData extends InheritedWidget {
  const _SpaceScopeData({required this.design, required super.child});
  final SpaceDesign design;

  @override
  bool updateShouldNotify(_SpaceScopeData old) => !identical(old.design, design);
}

import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../core/chat_style.dart';
import '../core/font_registry.dart';
import '../core/nudge_theme_engine.dart';
import '../core/wcag.dart';
import '../features/nudge_space/nudge_space.dart';
import '../services/app_lock_service.dart';
import '../services/space_store.dart';
import '../widgets/budget_meter.dart';
import '../widgets/color_wheel.dart';
import '../widgets/contrast_meter.dart';
import '../widgets/hex_token_field.dart';

/// S26: Estudio de temas. Arma mi Nudge Space (colores, perfil, fuentes,
/// medios) y lo publica. Todo se importa desde archivos del teléfono, se
/// limpia con [SpaceImporter] y nada sale de aquí sin pasar el validador.
class ThemeStudioScreen extends StatefulWidget {
  const ThemeStudioScreen({super.key, this.draft});

  /// Para pruebas: un borrador ya preparado.
  final StudioDraft? draft;

  static Future<void> open(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ThemeStudioScreen()));

  @override
  State<ThemeStudioScreen> createState() => ThemeStudioScreenState();
}

class ThemeStudioScreenState extends State<ThemeStudioScreen> {
  late final StudioDraft draft = widget.draft ?? StudioDraft();
  Brightness _editing = Brightness.dark;
  bool _advanced = false;
  bool _busy = false;
  String _selectedToken = 'primary';
  final _themeId = 'mine';

  static const _tokenLabels = {
    'bg': 'Fondo',
    'surface': 'Superficie',
    'surfaceGlass': 'Vidrio',
    'borderSpecular': 'Borde',
    'primary': 'Principal',
    'onPrimary': 'Texto sobre principal',
    'accent': 'Acento',
    'onAccent': 'Texto sobre acento',
    'text': 'Texto',
    'textMuted': 'Texto secundario',
  };

  @override
  void dispose() {
    if (widget.draft == null) draft.dispose();
    super.dispose();
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  /// Abre el selector del sistema (dentro de `whileAway`, regla 11) y lee el
  /// archivo elegido. La copia que deja el selector se borra.
  Future<(String, Uint8List)?> _pick(FileType type, {List<String>? extensions}) async {
    try {
      final files = await AppLockService.instance
          .whileAway(() => FilePicker.pickFiles(type: type, allowedExtensions: extensions));
      if (files.length != 1 || files.first.path == null) return null;
      final f = files.first;
      return (f.name, await File(f.path!).readAsBytes());
    } finally {
      await FilePicker.clearTemporaryFiles();
    }
  }

  Future<void> _run(Future<void> Function() job) async {
    setState(() => _busy = true);
    try {
      await job();
    } on SpacePackageException catch (e) {
      _snack(e.message);
    } on FontValidationException catch (e) {
      _snack(e.message);
    } catch (e) {
      _snack('No se pudo: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importImage(String field) => _run(() async {
        final picked = await _pick(FileType.image);
        if (picked == null) return;
        final role = StudioDraft.roles[field]!;
        final out = await SpaceImporter.importImage(field, picked.$2, role);
        switch (field) {
          case 'wallpaper':
            draft.wallpaper = out;
          case 'banner':
            draft.banner = out;
          case 'sticker':
            if (draft.canAddSticker) draft.stickers.add(out);
        }
        draft.touch();
      });

  Future<void> _importAudio(String field) => _run(() async {
        final picked = await _pick(FileType.custom, extensions: const ['ogg', 'opus', 'mp3']);
        if (picked == null) return;
        final out = await SpaceImporter.importAudio(field, picked.$2, StudioDraft.roles[field]!);
        switch (field) {
          case 'nudgeSound':
            draft.nudgeSound = out;
          case 'messageSound':
            draft.messageSound = out;
          case 'music':
            draft.music = out;
            draft.musicTitle ??= picked.$1.replaceAll(RegExp(r'\.[A-Za-z0-9]+$'), '');
        }
        draft.touch();
      });

  /// Fuente propia: se queda en este teléfono (no viaja en el paquete).
  Future<void> _importFont() => _run(() async {
        final picked = await _pick(FileType.custom, extensions: const ['ttf', 'otf']);
        if (picked == null) return;
        final bytes = SpaceImporter.checkFont(picked.$1, picked.$2);
        final family = await NudgeFontRegistry.instance.loadCustomFontFromBytes(themeId: _themeId, bytes: bytes);
        await SpaceStore.instance.saveLocalAsset(_themeId, 'font_display.ttf', bytes);
        draft.localDisplayFont = family;
        draft.touch();
        _snack('Fuente cargada. Solo la ves tú: tus contactos verán ${draft.displayFont}.');
      });

  Future<void> _publish() => _run(() async {
        if (!draft.fitsBudget) {
          _snack('El diseño pesa más de 1.5 MB. Quita algún archivo.');
          return;
        }
        final store = SpaceStore.instance;
        final pkg = draft.buildPackage(rev: await store.nextRev());
        final pub = await store.publish(pkg);
        // Copias locales (más resolución, música entera): no viajan nunca.
        if (draft.wallpaper != null) await store.saveLocalAsset(_themeId, 'wallpaper.webp', draft.wallpaper!.local);
        if (draft.music != null) {
          await store.saveLocalAsset(_themeId, 'music.${draft.music!.extension}', draft.music!.local);
        }
        _snack('Publicado (versión ${pub.rev}). Tus contactos lo recibirán con tu próximo mensaje.');
      });

  // ─────────────────────────── vista ───────────────────────────

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: draft,
      builder: (context, _) => Scaffold(
        appBar: AppBar(
          title: const Text('Estudio'),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FilledButton.icon(
                onPressed: _busy ? null : _publish,
                icon: const Icon(Icons.publish_rounded),
                label: const Text('Publicar'),
              ),
            ),
          ],
          bottom: _busy ? const PreferredSize(preferredSize: Size.fromHeight(4), child: LinearProgressIndicator()) : null,
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            _preview(),
            const SizedBox(height: 16),
            _baseSelector(),
            if (draft.base == NudgeBaseTheme.aero09) ...[
              const SizedBox(height: 16),
              _colorsSection(),
            ],
            const SizedBox(height: 24),
            _section('Perfil'),
            _profileFields(),
            const SizedBox(height: 24),
            _section('Tipografía'),
            _fonts(),
            const SizedBox(height: 24),
            _section('Fondo, stickers y sonidos'),
            _media(),
            const SizedBox(height: 16),
            BudgetMeter(used: draft.e2eeBytes, limit: SpaceLimits.maxPackageBytes),
          ],
        ),
      ),
    );
  }

  Widget _section(String title) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(title, style: Theme.of(context).textTheme.titleMedium),
      );

  Widget _preview() {
    final p = draft.palette(_editing);
    final theme = NudgeThemeEngine.build(p, displayFont: draft.localDisplayFont ?? draft.displayFont, bodyFont: draft.bodyFont);
    final style = ChatStyle.fromPalette(p);
    Widget bubble(String text, bool mine) => Align(
          alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
          child: Container(
            margin: const EdgeInsets.symmetric(vertical: 4),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: mine ? style.bubbleMine : style.bubblePeer,
              borderRadius: style.bubbleBorderRadius(mine: mine),
              border: Border.all(color: mine ? style.bubbleMineBorder : style.bubblePeerBorder),
            ),
            child: Text(text, style: TextStyle(color: mine ? style.bubbleMineText : style.bubblePeerText)),
          ),
        );
    return Semantics(
      label: 'Vista previa del diseño',
      child: Theme(
        data: theme,
        child: Container(
          height: 200,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: p.bg,
            borderRadius: BorderRadius.circular(NudgeLayout.radiusCardOuter),
            border: Border.all(color: p.borderSpecular),
            image: draft.wallpaper == null || draft.base == NudgeBaseTheme.eInkPaper
                ? null
                : DecorationImage(image: MemoryImage(draft.wallpaper!.local), fit: BoxFit.cover),
          ),
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                draft.name.isEmpty ? 'Mi espacio' : draft.name,
                style: theme.textTheme.titleLarge?.copyWith(fontFamily: draft.localDisplayFont ?? draft.displayFont),
              ),
              if (draft.headline.isNotEmpty)
                Text(draft.headline, style: TextStyle(color: p.textMuted), maxLines: 1, overflow: TextOverflow.ellipsis),
              const Spacer(),
              bubble('¿Ya viste mi diseño?', false),
              bubble('¡Se ve increíble!', true),
            ],
          ),
        ),
      ),
    );
  }

  Widget _baseSelector() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SegmentedButton<NudgeBaseTheme>(
          segments: const [
            ButtonSegment(value: NudgeBaseTheme.aero09, label: Text("Aero '09"), icon: Icon(Icons.blur_on)),
            ButtonSegment(value: NudgeBaseTheme.eInkPaper, label: Text('E-Ink'), icon: Icon(Icons.menu_book_outlined)),
          ],
          selected: {draft.base},
          onSelectionChanged: (s) {
            draft.base = s.first;
            draft.touch();
          },
        ),
        if (draft.base == NudgeBaseTheme.eInkPaper) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              for (final m in EInkMode.values)
                ChoiceChip(
                  label: Text(m.label),
                  selected: draft.eInkMode == m,
                  onSelected: (_) {
                    draft.eInkMode = m;
                    draft.touch();
                  },
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text('E-Ink usa su paleta de papel: sin fondos, GIFs ni colores saturados.',
              style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ],
      ],
    );
  }

  Widget _colorsSection() {
    final c = draft.colors(_editing);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: SegmentedButton<Brightness>(
                segments: const [
                  ButtonSegment(value: Brightness.dark, label: Text('Oscuro')),
                  ButtonSegment(value: Brightness.light, label: Text('Claro')),
                ],
                selected: {_editing},
                onSelectionChanged: (s) => setState(() => _editing = s.first),
              ),
            ),
          ],
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Modo avanzado'),
          subtitle: const Text('Un HEX por cada color'),
          value: _advanced,
          onChanged: (v) => setState(() => _advanced = v),
        ),
        if (!_advanced)
          Center(
            child: ColorWheel(
              color: c['primary']!,
              onChanged: (color) => draft.applyWheel(_editing, color),
            ),
          )
        else ...[
          DropdownButtonFormField<String>(
            isExpanded: true,
            initialValue: _selectedToken,
            decoration: const InputDecoration(labelText: 'Color'),
            items: [
              for (final k in spaceColorKeys) DropdownMenuItem(value: k, child: Text(_tokenLabels[k]!)),
            ],
            onChanged: (k) => setState(() => _selectedToken = k ?? _selectedToken),
          ),
          const SizedBox(height: 12),
          HexTokenField(
            key: ValueKey('$_editing-$_selectedToken'),
            label: 'HEX de ${_tokenLabels[_selectedToken]}',
            color: c[_selectedToken]!,
            onChanged: (color) => draft.setColor(_editing, _selectedToken, color),
          ),
        ],
        const SizedBox(height: 12),
        // Los medidores miden lo que se pide; la vista previa ya muestra lo corregido.
        ContrastMeter(label: 'Texto sobre fondo', foreground: c['text']!, background: c['bg']!),
        ContrastMeter(label: 'Texto secundario', foreground: c['textMuted']!, background: c['bg']!),
        ContrastMeter(label: 'Texto sobre superficie', foreground: c['text']!, background: Wcag.over(c['surface']!, c['bg']!)),
        ContrastMeter(label: 'Botón principal', foreground: c['onPrimary']!, background: Wcag.over(c['primary']!, c['bg']!)),
        ContrastMeter(
            label: 'Principal sobre fondo', foreground: c['primary']!, background: c['bg']!, minimum: Wcag.uiMin),
        ContrastMeter(
            label: 'Bordes', foreground: c['borderSpecular']!, background: c['bg']!, minimum: Wcag.uiMin),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: () => draft.autoCorrect(),
          icon: const Icon(Icons.auto_fix_high_rounded),
          label: const Text('Auto-corregir contraste'),
        ),
      ],
    );
  }

  Widget _profileFields() {
    return Column(
      children: [
        TextFormField(
          initialValue: draft.name,
          maxLength: SpaceLimits.maxNameLength,
          decoration: const InputDecoration(labelText: 'Nombre del espacio'),
          onChanged: (v) {
            draft.name = v;
            draft.touch();
          },
        ),
        TextFormField(
          initialValue: draft.headline,
          maxLength: SpaceLimits.maxHeadlineLength,
          decoration: const InputDecoration(labelText: 'Frase corta'),
          onChanged: (v) {
            draft.headline = v;
            draft.touch();
          },
        ),
        TextFormField(
          initialValue: draft.bio,
          maxLength: SpaceLimits.maxBioLength,
          maxLines: 3,
          decoration: const InputDecoration(labelText: 'Sobre mí'),
          onChanged: (v) => draft.bio = v,
        ),
      ],
    );
  }

  Widget _fonts() {
    final all = NudgeFontRegistry.bundledFonts.where((f) => f.family != NudgeFontRegistry.securityMonoFamily);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<String>(
          isExpanded: true,
          initialValue: draft.displayFont,
          decoration: const InputDecoration(labelText: 'Títulos'),
          items: [
            for (final f in all)
              DropdownMenuItem(value: f.family, child: Text(f.displayName, style: TextStyle(fontFamily: f.family))),
          ],
          onChanged: (v) {
            if (v == null) return;
            draft.displayFont = v;
            draft.touch();
          },
        ),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          isExpanded: true,
          initialValue: draft.bodyFont,
          decoration: const InputDecoration(labelText: 'Texto'),
          items: [
            for (final f in all.where((f) => f.supportsBody))
              DropdownMenuItem(value: f.family, child: Text(f.displayName, style: TextStyle(fontFamily: f.family))),
          ],
          onChanged: (v) {
            if (v == null) return;
            draft.bodyFont = v;
            draft.touch();
          },
        ),
        const SizedBox(height: 8),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.font_download_outlined),
          title: Text(draft.localDisplayFont == null ? 'Usar una fuente mía' : 'Fuente propia cargada'),
          subtitle: const Text('.ttf u .otf de hasta 2 MB. Solo se ve en este teléfono.'),
          onTap: _busy ? null : _importFont,
        ),
      ],
    );
  }

  Widget _mediaTile({
    required IconData icon,
    required String title,
    required String empty,
    int? bytes,
    String? detail,
    required VoidCallback onPick,
    VoidCallback? onRemove,
  }) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(bytes == null ? empty : '${BudgetMeter.kb(bytes)}${detail == null ? '' : ' · $detail'}'),
      onTap: _busy ? null : onPick,
      trailing: onRemove == null
          ? null
          : IconButton(tooltip: 'Quitar', icon: const Icon(Icons.close_rounded), onPressed: onRemove),
    );
  }

  String _secs(int ms) => '${(ms / 1000).toStringAsFixed(1)} s';

  Widget _media() {
    final eInk = draft.base == NudgeBaseTheme.eInkPaper;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (eInk)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text('En E-Ink el fondo y los GIF no se muestran, pero se guardan.',
                style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ),
        _mediaTile(
          icon: Icons.wallpaper_rounded,
          title: 'Fondo del chat',
          empty: 'Foto del teléfono · se limpia de datos y se ajusta a 1080 × 2400',
          bytes: draft.wallpaper?.e2ee.length,
          detail: draft.wallpaper == null ? null : '${draft.wallpaper!.width} × ${draft.wallpaper!.height}',
          onPick: () => _importImage('wallpaper'),
          onRemove: draft.wallpaper == null
              ? null
              : () {
                  draft.wallpaper = null;
                  draft.touch();
                },
        ),
        _mediaTile(
          icon: Icons.panorama_wide_angle_outlined,
          title: 'Portada del perfil',
          empty: 'Imagen ancha para tu Space',
          bytes: draft.banner?.e2ee.length,
          onPick: () => _importImage('banner'),
          onRemove: draft.banner == null
              ? null
              : () {
                  draft.banner = null;
                  draft.touch();
                },
        ),
        for (var i = 0; i < draft.stickers.length; i++)
          _mediaTile(
            icon: Icons.emoji_emotions_outlined,
            title: 'Sticker ${i + 1}',
            empty: '',
            bytes: draft.stickers[i].e2ee.length,
            detail: draft.stickers[i].frames > 1 ? 'animado' : null,
            onPick: () {},
            onRemove: () {
              draft.stickers.removeAt(i);
              draft.touch();
            },
          ),
        if (draft.canAddSticker)
          _mediaTile(
            icon: Icons.add_reaction_outlined,
            title: 'Agregar sticker',
            empty: 'Hasta ${SpaceLimits.maxStickers} · GIF o imagen, máximo 512 px',
            onPick: () => _importImage('sticker'),
          ),
        _mediaTile(
          icon: Icons.bolt_rounded,
          title: 'Sonido de Nudge',
          empty: 'Ogg u MP3 de hasta 3 s y 100 KB',
          bytes: draft.nudgeSound?.e2ee.length,
          detail: draft.nudgeSound == null ? null : _secs(draft.nudgeSound!.e2eeMs),
          onPick: () => _importAudio('nudgeSound'),
          onRemove: draft.nudgeSound == null
              ? null
              : () {
                  draft.nudgeSound = null;
                  draft.touch();
                },
        ),
        _mediaTile(
          icon: Icons.notifications_none_rounded,
          title: 'Sonido de mensaje',
          empty: 'Ogg u MP3 de hasta 3 s y 100 KB',
          bytes: draft.messageSound?.e2ee.length,
          detail: draft.messageSound == null ? null : _secs(draft.messageSound!.e2eeMs),
          onPick: () => _importAudio('messageSound'),
          onRemove: draft.messageSound == null
              ? null
              : () {
                  draft.messageSound = null;
                  draft.touch();
                },
        ),
        _mediaTile(
          icon: Icons.music_note_rounded,
          title: draft.music == null ? 'Música del perfil' : (draft.musicTitle ?? 'Música del perfil'),
          empty: 'Se comparten 30 s (400 KB); empieza siempre en pausa',
          bytes: draft.music?.e2ee.length,
          detail: draft.music == null ? null : _secs(draft.music!.e2eeMs),
          onPick: () => _importAudio('music'),
          onRemove: draft.music == null
              ? null
              : () {
                  draft.music = null;
                  draft.musicTitle = null;
                  draft.touch();
                },
        ),
      ],
    );
  }
}

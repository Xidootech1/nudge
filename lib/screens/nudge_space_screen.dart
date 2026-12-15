import 'dart:async';
import 'dart:isolate';

import 'package:flutter/material.dart';

import '../core/appearance_controller.dart';
import '../core/nudge_theme_engine.dart';
import '../features/nudge_space/nudge_space.dart';
import '../services/chat_service.dart';
import '../services/local_db_service.dart';
import '../services/space_audio_backend.dart';
import '../widgets/presence_glyph.dart';

/// Nudge Space de un contacto: perfil expresivo, stickers y música (en pausa
/// hasta que se toque Play). Su diseño se aplica solo dentro de esta pantalla.
class NudgeSpaceScreen extends StatefulWidget {
  const NudgeSpaceScreen({super.key, required this.peer});

  final ContactProfile peer;

  static Future<void> open(BuildContext context, ContactProfile peer) =>
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => NudgeSpaceScreen(peer: peer)));

  @override
  State<NudgeSpaceScreen> createState() => _NudgeSpaceScreenState();
}

class _NudgeSpaceScreenState extends State<NudgeSpaceScreen> {
  NudgeSpace? _space;
  bool _showDesign = true;
  bool _loading = true;
  StreamSubscription<String>? _sub;

  @override
  void initState() {
    super.initState();
    _load();
    _sub = ChatService.instance.onSpaceChanged.where((id) => id == widget.peer.id).listen((_) => _load());
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final cached = await LocalDbService.instance.getPeerSpace(widget.peer.id, withPackage: true);
    final pkg = cached?.package;
    NudgeSpace? space;
    if (pkg != null) {
      // Ya se validó al llegar; se vuelve a leer fuera del hilo de la pantalla.
      try {
        space = await Isolate.run(() => NudgeSpacePackage.parse(pkg));
      } on SpacePackageException {
        space = null;
      }
    }
    if (!mounted) return;
    setState(() {
      _space = space;
      _showDesign = cached?.showDesign ?? true;
      _loading = false;
    });
  }

  Future<void> _toggle(bool v) async {
    await ChatService.instance.setShowPeerDesign(widget.peer.id, v);
    if (mounted) setState(() => _showDesign = v);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    return NudgeSpaceView(
      peer: widget.peer,
      space: _space,
      showDesign: _showDesign,
      onToggleDesign: _toggle,
      backendFactory: AudioplayersSpaceBackend.new,
    );
  }
}

/// La vista en sí (sin bóveda ni red), para poder probarla.
class NudgeSpaceView extends StatelessWidget {
  const NudgeSpaceView({
    super.key,
    required this.peer,
    required this.space,
    required this.showDesign,
    this.onToggleDesign,
    this.backendFactory,
  });

  final ContactProfile peer;
  final NudgeSpace? space;
  final bool showDesign;
  final ValueChanged<bool>? onToggleDesign;
  final SpaceAudioBackend Function()? backendFactory;

  @override
  Widget build(BuildContext context) {
    final a = AppearanceController.instance;
    final viewer = Theme.of(context);
    final viewerExt = viewer.extension<NudgeThemeExt>();
    final design = SpaceDesign.resolve(
      space,
      brightness: viewer.brightness,
      viewerEInk: viewerExt?.base == NudgeBaseTheme.eInkPaper,
      readingMode: a.readingMode,
      enabled: showDesign && a.showContactDesigns,
    );
    // Sin diseño (apagado, E-Ink o Modo Lectura): mis colores, sin fondo ni
    // animaciones, pero el contenido del perfil se sigue viendo.
    final richMedia = design != null;
    return SpaceThemeScope(
      design: design,
      animate: richMedia,
      child: Builder(
        builder: (context) => Scaffold(
          backgroundColor: design == null ? null : Colors.transparent,
          appBar: AppBar(
            backgroundColor: design == null ? null : Colors.transparent,
            title: Text(space?.manifest.name ?? peer.displayName, overflow: TextOverflow.ellipsis),
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
            children: [
              if (space == null)
                _empty(context)
              else
                ..._profile(context, space!, richMedia: richMedia),
              const SizedBox(height: 16),
              // El interruptor siempre con el tema base: es una decisión mía.
              SecureTheme(
                child: Card(
                  child: SwitchListTile(
                    secondary: const Icon(Icons.style_outlined),
                    title: Text('Mostrar el diseño de ${peer.displayName}'),
                    subtitle: Text(a.showContactDesigns
                        ? 'En su chat y en esta pantalla'
                        : 'Los diseños de contactos están apagados en Apariencia'),
                    value: showDesign,
                    onChanged: onToggleDesign,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _empty(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 48),
        child: Column(
          children: [
            Icon(Icons.auto_awesome_outlined, size: 44, color: Theme.of(context).colorScheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(
              showDesign
                  ? '${peer.displayName} aún no comparte un Nudge Space.\nLlegará con su próximo mensaje si tiene uno.'
                  : 'Su diseño está apagado.',
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );

  List<Widget> _profile(BuildContext context, NudgeSpace space, {required bool richMedia}) {
    final m = space.manifest;
    final theme = Theme.of(context);
    final banner = m.banner == null ? null : space.files[m.banner!];
    return [
      if (banner != null && richMedia)
        ClipRRect(
          borderRadius: BorderRadius.circular(NudgeLayout.radiusCardOuter),
          child: AspectRatio(
            aspectRatio: 3,
            child: Image.memory(banner, fit: BoxFit.cover, excludeFromSemantics: true, gaplessPlayback: true),
          ),
        ),
      const SizedBox(height: 16),
      Row(
        children: [
          PresenceGlyph(status: peer.status, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(peer.displayName, style: theme.textTheme.headlineSmall, overflow: TextOverflow.ellipsis),
          ),
        ],
      ),
      if (m.headline != null) ...[
        const SizedBox(height: 4),
        Text(m.headline!, style: theme.textTheme.titleMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
      ],
      if (m.bio != null) ...[
        const SizedBox(height: 12),
        Text(m.bio!, style: theme.textTheme.bodyLarge),
      ],
      if (m.music != null) ...[
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: SpaceAudioPlayer(
              backendFactory: backendFactory,
              bytes: space.files[m.music!.file]!,
              title: m.music!.title ?? 'Música',
            ),
          ),
        ),
      ],
      if (m.stickers.isNotEmpty) ...[
        const SizedBox(height: 16),
        Text('Stickers', style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final s in m.stickers)
              SizedBox.square(
                dimension: 96,
                // Sin medios (E-Ink/Lectura) el GIF queda quieto: TickerMode apagado.
                child: Image.memory(space.files[s]!, fit: BoxFit.contain, gaplessPlayback: true, semanticLabel: 'Sticker'),
              ),
          ],
        ),
      ],
    ];
  }
}

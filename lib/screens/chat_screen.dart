import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:vibration/vibration.dart';
import '../core/theme.dart';
import '../services/chat_service.dart';
import '../services/signal/signal_service.dart' show IdentityChangedException;
import '../services/local_db_service.dart';
import '../services/photo_service.dart';
import 'camera_screen.dart';
import '../services/app_lock_service.dart';

class DrawingStroke {
  final List<Offset> points;
  final Color color;
  final double width;

  const DrawingStroke({
    required this.points,
    required this.color,
    required this.width,
  });
}

class ChatScreen extends StatefulWidget {
  final ContactProfile peer;
  const ChatScreen({super.key, required this.peer});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> with SingleTickerProviderStateMixin {
  final _chat = ChatService.instance;
  final _localDb = LocalDbService.instance;
  final _msgCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();

  List<LocalMessage> _messages = [];
  StreamSubscription<LocalMessage>? _sub;
  StreamSubscription<String>? _identitySub;
  bool _identityChanged = false;
  late AnimationController _shakeCtrl;

  bool _sending = false;
  int _nudgeCooldown = 0;
  Timer? _cooldownTimer;

  /// Temporizador de los mensajes que envío en este chat (null = sin borrar).
  int? _chatTimer;
  Timer? _expiryTicker;
  StreamSubscription<String>? _changedSub;

  static const _timerOptions = <int?, String>{
    null: 'Desactivado',
    5: '5 segundos',
    10: '10 segundos',
    30: '30 segundos',
    60: '1 minuto',
    300: '5 minutos',
    3600: '1 hora',
    86400: '1 día',
  };

  @override
  void initState() {
    super.initState();
    _chat.activeChatPeerId = widget.peer.id;
    _localDb.markChatAsRead(widget.peer.id);

    _shakeCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 520),
    );
    _loadHistory();
    _listenIncoming();
    _watchIdentity();
    _chat.syncPendingMessages();
    _localDb.chatTimer(widget.peer.id).then((t) {
      if (mounted) setState(() => _chatTimer = t);
    });
    _changedSub = _chat.onChatChanged.where((id) => id == widget.peer.id).listen((_) => _loadHistory());
    // Cada segundo: cuenta atrás visible y borrado de lo vencido.
    _expiryTicker = Timer.periodic(const Duration(seconds: 1), (_) => _tickExpiry());
  }

  Future<void> _tickExpiry() async {
    if (!mounted || !_messages.any((m) => m.expiresAt != null)) return;
    final now = utcStamp(DateTime.now());
    if (_messages.any((m) => m.expiresAt != null && m.expiresAt!.compareTo(now) <= 0)) {
      await _chat.purgeExpired();
      await _loadHistory(scroll: false);
    } else {
      setState(() {});
    }
  }

  Future<void> _watchIdentity() async {
    _identitySub = _chat.onIdentityChanged.listen((peerId) {
      if (peerId == widget.peer.id && mounted) setState(() => _identityChanged = true);
    });
    final changed = await _chat.hasIdentityChange(widget.peer.id);
    if (mounted && changed) setState(() => _identityChanged = true);
  }

  String _formatSafetyNumber(String digits) {
    final clean = digits.replaceAll(RegExp(r'\D'), '');
    final groups = <String>[
      for (var i = 0; i < clean.length; i += 5) clean.substring(i, math.min(i + 5, clean.length)),
    ];
    final rows = <String>[
      for (var i = 0; i < groups.length; i += 4)
        groups.sublist(i, math.min(i + 4, groups.length)).join('  '),
    ];
    return rows.join('\n');
  }

  Future<void> _showSafetyNumber() async {
    final number = await _chat.safetyNumber(widget.peer.id);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Número de seguridad'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              number == null
                  ? 'Envía o recibe un mensaje primero para crear la sesión cifrada.'
                  : 'Compáralo en persona con ${widget.peer.displayName}. Si los dos ven '
                      'los mismos números, nadie está interceptando su conversación.',
            ),
            if (number != null) ...[
              const SizedBox(height: 16),
              SelectableText(
                _formatSafetyNumber(number),
                style: TextStyle(fontFamily: NudgeTheme.mono, fontSize: 16, fontWeight: FontWeight.w600),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cerrar')),
        ],
      ),
    );
  }

  Future<void> _acceptNewIdentity() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('¿Confiar en la nueva llave?'),
        content: Text(
          'Lo normal es que ${widget.peer.displayName} haya reinstalado Nudge o cambiado '
          'de teléfono. Si tienes dudas, pregúntale por otro medio antes de aceptar.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Todavía no')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Aceptar')),
        ],
      ),
    );
    if (ok != true) return;
    await _chat.acceptIdentityChange(widget.peer.id);
    if (mounted) setState(() => _identityChanged = false);
  }

  Widget _buildIdentityBanner() {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.orange.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.orange.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'El número de seguridad de ${widget.peer.displayName} cambió. '
            'Sus mensajes nuevos esperarán hasta que lo aceptes.',
          ),
          Align(
            alignment: Alignment.centerRight,
            child: Wrap(
              spacing: 8,
              children: [
                TextButton(onPressed: _showSafetyNumber, child: const Text('Ver número')),
                FilledButton.tonal(onPressed: _acceptNewIdentity, child: const Text('Aceptar')),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _handleSendError(Object e, String what) {
    if (e is IdentityChangedException) {
      if (mounted) setState(() => _identityChanged = true);
      _snack('Revisa el aviso de seguridad antes de enviar.');
    } else {
      _snack('Error $what: $e');
    }
  }

  @override
  void dispose() {
    if (_chat.activeChatPeerId == widget.peer.id) {
      _chat.activeChatPeerId = null;
    }
    _sub?.cancel();
    _identitySub?.cancel();
    _cooldownTimer?.cancel();
    _expiryTicker?.cancel();
    _changedSub?.cancel();
    _shakeCtrl.dispose();
    _msgCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  /// Carga el chat. Abrirlo cuenta como "visto": ahí empieza la cuenta atrás
  /// de los mensajes temporales recibidos.
  Future<void> _loadHistory({bool scroll = true}) async {
    await _localDb.startExpiry(widget.peer.id);
    await _chat.purgeExpired();
    final history = await _localDb.getMessages(widget.peer.id);
    if (!mounted) return;
    setState(() => _messages = history);
    if (scroll) _scrollToBottom();
  }

  void _listenIncoming() {
    _sub = _chat.onMessageReceived.listen((msg) {
      if (msg.peerId != widget.peer.id || !mounted) return;
      _localDb.markChatAsRead(widget.peer.id);
      if (msg.expireSecs != null) {
        _loadHistory(); // Empieza su cuenta atrás ya, porque se está viendo.
      } else {
        setState(() => _messages.add(msg));
        _scrollToBottom();
      }

      if (!msg.isMine && (msg.msgType == 'nudge' || msg.msgType == 'super_nudge')) {
        _triggerPhysicalNudge();
      }
    });
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent + 120,
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _triggerPhysicalNudge() async {
    _shakeCtrl.forward(from: 0);
    if (await Vibration.hasVibrator()) {
      Vibration.vibrate(pattern: [0, 90, 50, 140, 50, 200]);
    }
  }

  Future<void> _sendText() async {
    final text = _msgCtrl.text.trim();
    if (text.isEmpty || _sending) return;

    _msgCtrl.clear();
    setState(() => _sending = true);

    try {
      final sent = await _chat.sendEncryptedText(
        peer: widget.peer,
        plainText: text,
        expireSecs: _chatTimer,
      );
      if (!mounted) return;
      setState(() => _messages.add(sent));
      _scrollToBottom();
    } catch (e) {
      // Que no se pierda lo escrito si no se pudo enviar.
      if (_msgCtrl.text.isEmpty) _msgCtrl.text = text;
      _handleSendError(e, 'texto');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _sendNudge() async {
    if (_nudgeCooldown > 0) return;
    // Bloquea toques repetidos mientras se envía.
    setState(() => _nudgeCooldown = 5);

    try {
      final sent = await _chat.sendEncryptedText(
        peer: widget.peer,
        plainText: 'NUDGE',
        msgType: 'nudge',
      );
      if (!mounted) return;
      setState(() {
        _messages.add(sent);
        _nudgeCooldown = 5;
      });
      _scrollToBottom();
      _triggerPhysicalNudge();

      _cooldownTimer?.cancel();
      _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (!mounted) {
          timer.cancel();
          return;
        }
        setState(() {
          if (_nudgeCooldown > 1) {
            _nudgeCooldown--;
          } else {
            _nudgeCooldown = 0;
            timer.cancel();
          }
        });
      });
    } catch (e) {
      if (mounted) setState(() => _nudgeCooldown = 0);
      _handleSendError(e, 'Nudge');
    }
  }

  Future<void> _openDrawingPad() async {
    final pngBytes = await showModalBottomSheet<Uint8List>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const _DrawingCanvasSheet(),
    );

    if (pngBytes == null || pngBytes.isEmpty) return;

    setState(() => _sending = true);
    try {
      final sent = await _chat.sendEncryptedDrawing(
        peer: widget.peer,
        pngBytes: pngBytes,
        expireSecs: _chatTimer,
      );
      if (!mounted) return;
      setState(() => _messages.add(sent));
      _scrollToBottom();
    } catch (e) {
      _handleSendError(e, 'dibujo');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  // ───────────── Fotos ─────────────

  Future<void> _openPhotoMenu() async {
    final source = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('Tomar foto'),
              subtitle: const Text('No se guarda en tu galería'),
              onTap: () => Navigator.pop(ctx, 'camera'),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Elegir una foto'),
              subtitle: const Text('Con el selector del sistema'),
              onTap: () => Navigator.pop(ctx, 'gallery'),
            ),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return;

    Uint8List? original;
    if (source == 'camera') {
      original = await Navigator.of(context).push<Uint8List>(
        MaterialPageRoute(builder: (_) => const CameraScreen(), fullscreenDialog: true),
      );
    } else {
      original = await _pickFromGallery();
    }
    if (original == null || !mounted) return;

    setState(() => _sending = true);
    try {
      // Se envía solo lo que se ve: GPS, fecha, modelo y miniatura se van.
      final clean = await PhotoService.sanitize(original);
      if (!mounted) return;
      final opts = await _confirmPhoto(clean);
      if (opts == null) return;
      final sent = await _chat.sendEncryptedPhoto(
        peer: widget.peer,
        jpegBytes: clean,
        expireSecs: _chatTimer,
        viewSecs: opts.viewSecs,
        blur: opts.blur,
        canSave: opts.canSave,
      );
      if (!mounted) return;
      setState(() => _messages.add(sent));
      _scrollToBottom();
    } on FormatException {
      _snack('No se pudo abrir esa imagen.');
    } catch (e) {
      _handleSendError(e, 'foto');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<Uint8List?> _pickFromGallery() async {
    try {
      // Selector del sistema (una sola foto por defecto): no pide permiso de galería.
      final files = await AppLockService.instance.whileAway(() => FilePicker.pickFiles(type: FileType.image));
      if (files.length != 1) return null;
      final picked = files.first;
      if (picked.path == null) return null;
      return await File(picked.path!).readAsBytes();
    } finally {
      // El selector deja una copia en la caché de la app: se borra.
      await FilePicker.clearTemporaryFiles();
    }
  }

  /// Vista previa con las opciones de la foto. Null si se cancela.
  Future<MessageOptions?> _confirmPhoto(Uint8List jpeg) {
    int? viewSecs;
    var blur = false;
    var canSave = false;
    return showDialog<MessageOptions>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          contentPadding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 300),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: Center(child: Image.memory(jpeg, fit: BoxFit.contain)),
                  ),
                ),
                const SizedBox(height: 12),
                const Text('Tiempo de visualización', style: TextStyle(fontWeight: FontWeight.w600)),
                Wrap(
                  spacing: 6,
                  children: [
                    for (final v in const [null, 3, 5, 10, 15])
                      ChoiceChip(
                        label: Text(v == null ? 'Sin límite' : '$v s'),
                        selected: viewSecs == v,
                        onSelected: (_) => setLocal(() {
                          viewSecs = v;
                          if (v != null) canSave = false;
                        }),
                      ),
                  ],
                ),
                if (viewSecs != null)
                  const Padding(
                    padding: EdgeInsets.only(top: 4),
                    child: Text('Se podrá ver una sola vez y luego se borra.', style: TextStyle(fontSize: 12)),
                  ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Miniatura desenfocada'),
                  subtitle: const Text('Solo se ve bien al abrirla'),
                  value: blur || viewSecs != null,
                  onChanged: viewSecs != null ? null : (v) => setLocal(() => blur = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Permitir descargar'),
                  subtitle: Text(viewSecs != null
                      ? 'No disponible en fotos temporales'
                      : 'Tu contacto podrá guardarla en su teléfono'),
                  value: canSave,
                  onChanged: viewSecs != null ? null : (v) => setLocal(() => canSave = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
            FilledButton(
              onPressed: () => Navigator.pop(
                ctx,
                MessageOptions(viewSecs: viewSecs, blur: blur || viewSecs != null, canSave: canSave),
              ),
              child: const Text('Enviar'),
            ),
          ],
        ),
      ),
    );
  }

  // ───────────── Temporizador y borrado ─────────────

  Future<void> _chooseTimer() async {
    final picked = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Mensajes temporales'),
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(
              'Lo que envíes se borra en los dos teléfonos ese tiempo después de verse. Se aplica a los mensajes nuevos.',
              style: TextStyle(fontSize: 13),
            ),
          ),
          for (final e in _timerOptions.entries)
            ListTile(
              leading: Icon(e.key == _chatTimer ? Icons.radio_button_checked : Icons.radio_button_off,
                  color: e.key == _chatTimer ? NudgeTheme.accent : null),
              title: Text(e.value),
              onTap: () => Navigator.pop(ctx, e.key ?? 0),
            ),
        ],
      ),
    );
    if (picked == null) return;
    final value = picked == 0 ? null : picked;
    await _localDb.setChatTimer(widget.peer.id, value);
    if (mounted) setState(() => _chatTimer = value);
  }

  Future<void> _onMessageLongPress(LocalMessage msg) async {
    final canBoth = msg.isMine && msg.ref != null;
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (canBoth)
              ListTile(
                leading: const Icon(Icons.delete_sweep_outlined, color: Colors.redAccent),
                title: const Text('Borrar para ambos'),
                onTap: () => Navigator.pop(ctx, 'both'),
              ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Borrar solo para mí'),
              onTap: () => Navigator.pop(ctx, 'me'),
            ),
          ],
        ),
      ),
    );
    if (action == null) return;
    try {
      if (action == 'both') {
        await _chat.deleteForBoth(widget.peer, [msg]);
      } else {
        await _chat.deleteForMe([msg]);
      }
      await _loadHistory(scroll: false);
    } catch (e) {
      _handleSendError(e, 'borrado');
    }
  }

  Future<void> _clearChat({required bool both}) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(both ? '¿Vaciar el chat para ambos?' : '¿Vaciar el chat solo para ti?'),
        content: Text(both
            ? 'Se borran todos los mensajes de esta conversación en tu teléfono y en el de ${widget.peer.displayName}.'
            : 'Se borran todos los mensajes de esta conversación en este teléfono.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Vaciar')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      if (both) {
        await _chat.clearChatForBoth(widget.peer);
      } else {
        await _localDb.clearChat(widget.peer.id);
      }
      await _loadHistory(scroll: false);
    } catch (e) {
      _handleSendError(e, 'borrado');
    }
  }

  String? _countdown(LocalMessage msg) {
    if (msg.expiresAt == null) return msg.expireSecs == null ? null : '⏱';
    final left = DateTime.parse(msg.expiresAt!).difference(DateTime.now());
    final s = left.inSeconds < 0 ? 0 : left.inSeconds;
    if (s >= 86400) return '⏱ ${s ~/ 86400} d';
    if (s >= 3600) return '⏱ ${s ~/ 3600} h';
    if (s >= 60) return '⏱ ${s ~/ 60} min';
    return '⏱ $s s';
  }

  String _timeLabel(LocalMessage msg) {
    final c = _countdown(msg);
    return c == null ? _formatTime(msg.createdAt) : '${_formatTime(msg.createdAt)}  $c';
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  String _formatTime(String iso) {
    final dt = DateTime.tryParse(iso)?.toLocal();
    if (dt == null) return '';
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final peer = widget.peer;

    return AnimatedBuilder(
      animation: _shakeCtrl,
      builder: (context, child) {
        final progress = _shakeCtrl.value;
        final dx = math.sin(progress * math.pi * 10) * 10 * (1 - progress);
        return Transform.translate(offset: Offset(dx, 0), child: child);
      },
      child: Scaffold(
        appBar: AppBar(
          titleSpacing: 0,
          title: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(color: peer.status.color, width: 2),
                ),
                child: Center(
                  child: Text(
                    initialOf(peer.displayName),
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: peer.status.color,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      peer.displayName,
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      peer.subnick.isNotEmpty ? peer.subnick : peer.status.label,
                      style: TextStyle(fontSize: 11, color: peer.status.color),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          ),
          actions: [
            IconButton(
              tooltip: 'Mensajes temporales',
              icon: Icon(_chatTimer == null ? Icons.timer_off_outlined : Icons.timer_outlined,
                  color: _chatTimer == null ? null : NudgeTheme.accent),
              onPressed: _chooseTimer,
            ),
            PopupMenuButton<String>(
              onSelected: (v) {
                switch (v) {
                  case 'safety':
                    _showSafetyNumber();
                  case 'clear_both':
                    _clearChat(both: true);
                  case 'clear_me':
                    _clearChat(both: false);
                }
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'safety', child: Text('Número de seguridad')),
                PopupMenuItem(value: 'clear_both', child: Text('Vaciar chat para ambos')),
                PopupMenuItem(value: 'clear_me', child: Text('Vaciar chat solo para mí')),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FilledButton.tonalIcon(
                onPressed: _nudgeCooldown > 0 ? null : _sendNudge,
                icon: const Icon(Icons.bolt_rounded, size: 18),
                label: Text(
                  _nudgeCooldown > 0 ? '${_nudgeCooldown}s' : 'Nudge',
                  style: TextStyle(fontFamily: NudgeTheme.mono, fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ],
        ),
        body: Column(
          children: [
            if (_identityChanged) _buildIdentityBanner(),
            Expanded(
              child: _messages.isEmpty
                  ? Center(
                      child: Text(
                        'Chat cifrado de extremo a extremo.\nNada se guarda en el servidor.',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontFamily: NudgeTheme.mono, 
                          fontSize: 12,
                          color: const Color(0xFF8A8D96),
                        ),
                      ),
                    )
                  : ListView.builder(
                      controller: _scrollCtrl,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
                      itemCount: _messages.length,
                      itemBuilder: (context, index) {
                        final msg = _messages[index];
                        return GestureDetector(
                          key: ValueKey(msg.id),
                          onLongPress: msg.isNotice ? null : () => _onMessageLongPress(msg),
                          child: _buildMessageItem(msg, isDark),
                        );
                      },
                    ),
            ),
            _buildComposer(isDark),
          ],
        ),
      ),
    );
  }

  Widget _buildMessageItem(LocalMessage msg, bool isDark) {
    // 0. Aviso del sistema (p. ej. "Foto temporal vista")
    if (msg.isNotice) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Center(
          child: Text(
            '${msg.content} · ${_formatTime(msg.createdAt)}',
            style: TextStyle(fontFamily: NudgeTheme.mono, fontSize: 11, color: const Color(0xFF8A8D96)),
          ),
        ),
      );
    }

    // 1. Aviso de Nudge centrado
    if (msg.msgType == 'nudge' || msg.msgType == 'super_nudge') {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            decoration: BoxDecoration(
              color: NudgeTheme.accent.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: NudgeTheme.accent.withValues(alpha: 0.4)),
            ),
            child: Text(
              msg.isMine
                  ? '⚡ Enviaste un Nudge'
                  : '⚡ ${widget.peer.displayName} te envió un Nudge',
              style: TextStyle(fontFamily: NudgeTheme.mono, 
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: NudgeTheme.accent,
              ),
            ),
          ),
        ),
      );
    }

    final align = msg.isMine ? Alignment.centerRight : Alignment.centerLeft;
    final crossAlign = msg.isMine ? CrossAxisAlignment.end : CrossAxisAlignment.start;

    // 2. Dibujo PNG transparente flotante (sin fondo ni borde) o foto
    if (msg.msgType == 'drawing' || msg.msgType == 'image') {
      return Align(
        alignment: align,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            crossAxisAlignment: crossAlign,
            children: [
              _DrawingImage(
                key: ValueKey('media_${msg.id}'),
                message: msg,
                onConsumed: () => _loadHistory(scroll: false),
              ),
              const SizedBox(height: 2),
              Text(
                _timeLabel(msg),
                style: TextStyle(fontFamily: NudgeTheme.mono, fontSize: 10, color: const Color(0xFF8A8D96)),
              ),
            ],
          ),
        ),
      );
    }

    // 3. Burbuja de texto táctil (derecha enviada / izquierda recibida)
    final bubbleColor = msg.isMine
        ? (isDark ? const Color(0xFF1F242D) : const Color(0xFF121214))
        : (isDark ? const Color(0xFF16181D) : Colors.white);
    final textColor = msg.isMine
        ? Colors.white
        : (isDark ? const Color(0xFFF4F4F4) : const Color(0xFF121214));

    return Align(
      alignment: align,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.74,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: bubbleColor,
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(16),
            topRight: const Radius.circular(16),
            bottomLeft: Radius.circular(msg.isMine ? 16 : 4),
            bottomRight: Radius.circular(msg.isMine ? 4 : 16),
          ),
          border: Border.all(
            color: msg.isMine
                ? NudgeTheme.accent.withValues(alpha: 0.35)
                : (isDark ? const Color(0xFF26262A) : const Color(0xFFE2E2E6)),
          ),
        ),
        child: Column(
          crossAxisAlignment: crossAlign,
          children: [
            Text(
              msg.content,
              style: TextStyle(color: textColor, fontSize: 14.5, height: 1.35),
            ),
            const SizedBox(height: 4),
            Text(
              _timeLabel(msg),
              style: TextStyle(fontFamily: NudgeTheme.mono, 
                fontSize: 10,
                color: msg.isMine ? Colors.white60 : const Color(0xFF8A8D96),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildComposer(bool isDark) {
    return SafeArea(
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF0C0D10) : const Color(0xFFF4F3EF),
          border: Border(
            top: BorderSide(
              color: isDark ? const Color(0xFF26262A) : const Color(0xFFE2E2E6),
            ),
          ),
        ),
        child: Row(
          children: [
            IconButton(
              onPressed: _sending ? null : _openDrawingPad,
              icon: const Icon(Icons.brush_rounded),
              tooltip: 'Dibujo libre PNG',
            ),
            IconButton(
              onPressed: _sending ? null : _openPhotoMenu,
              icon: const Icon(Icons.photo_camera_outlined),
              tooltip: 'Foto',
            ),
            Expanded(
              child: TextField(
                controller: _msgCtrl,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _sendText(),
                decoration: InputDecoration(
                  hintText: _chatTimer == null
                      ? 'Mensaje cifrado...'
                      : 'Temporal (${_timerOptions[_chatTimer] ?? '${_chatTimer}s'})...',
                  contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                ),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filled(
              onPressed: _sending ? null : _sendText,
              icon: const Icon(Icons.send_rounded),
            ),
          ],
        ),
      ),
    );
  }
}

// ============================================================================
// LIENZO DE DIBUJO CON RECORTE AUTOMÁTICO A PNG TRANSPARENTE
// ============================================================================
class _DrawingCanvasSheet extends StatefulWidget {
  const _DrawingCanvasSheet();

  @override
  State<_DrawingCanvasSheet> createState() => _DrawingCanvasSheetState();
}

class _DrawingCanvasSheetState extends State<_DrawingCanvasSheet> {
  final List<DrawingStroke> _strokes = [];
  List<Offset> _currentPoints = [];
  Color _selectedColor = const Color(0xFF00D4FF);
  double _strokeWidth = 4.5;
  Size _canvasSize = Size.zero;

  static const _palette = [
    Color(0xFF00D4FF),
    Color(0xFFF4F4F4),
    Color(0xFF121214),
    Color(0xFF2EE66B),
    Color(0xFFFFB020),
    Color(0xFFFF3B5C),
  ];

  Future<void> _exportCroppedPng() async {
    if (_strokes.isEmpty || _canvasSize == Size.zero) return;

    double minX = double.infinity;
    double minY = double.infinity;
    double maxX = double.negativeInfinity;
    double maxY = double.negativeInfinity;

    for (final stroke in _strokes) {
      final pad = stroke.width + 6;
      for (final pt in stroke.points) {
        if (pt.dx - pad < minX) minX = pt.dx - pad;
        if (pt.dy - pad < minY) minY = pt.dy - pad;
        if (pt.dx + pad > maxX) maxX = pt.dx + pad;
        if (pt.dy + pad > maxY) maxY = pt.dy + pad;
      }
    }

    minX = minX.clamp(0.0, _canvasSize.width);
    minY = minY.clamp(0.0, _canvasSize.height);
    maxX = maxX.clamp(0.0, _canvasSize.width);
    maxY = maxY.clamp(0.0, _canvasSize.height);

    final cropW = (maxX - minX).ceil();
    final cropH = (maxY - minY).ceil();
    if (cropW <= 2 || cropH <= 2) return;

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.translate(-minX, -minY);

    for (final stroke in _strokes) {
      final paint = Paint()
        ..color = stroke.color
        ..strokeWidth = stroke.width
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;

      if (stroke.points.length == 1) {
        canvas.drawCircle(stroke.points.first, stroke.width / 2, paint..style = PaintingStyle.fill);
      } else {
        final path = Path()..moveTo(stroke.points.first.dx, stroke.points.first.dy);
        for (int i = 1; i < stroke.points.length; i++) {
          path.lineTo(stroke.points[i].dx, stroke.points[i].dy);
        }
        canvas.drawPath(path, paint);
      }
    }

    final picture = recorder.endRecording();
    final image = await picture.toImage(cropW, cropH);
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);

    if (!mounted || byteData == null) return;
    Navigator.of(context).pop(byteData.buffer.asUint8List());
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Container(
      height: MediaQuery.of(context).size.height * 0.68,
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF16181D) : const Color(0xFFF4F3EF),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'DIBUJO LIBRE // PNG',
                    style: TextStyle(fontFamily: NudgeTheme.mono, fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                  Row(
                    children: [
                      IconButton(
                        onPressed: _strokes.isEmpty
                            ? null
                            : () => setState(() => _strokes.removeLast()),
                        icon: const Icon(Icons.undo_rounded),
                        tooltip: 'Deshacer',
                      ),
                      IconButton(
                        onPressed: _strokes.isEmpty
                            ? null
                            : () => setState(() => _strokes.clear()),
                        icon: const Icon(Icons.delete_outline),
                        tooltip: 'Limpiar',
                      ),
                      FilledButton.icon(
                        onPressed: _strokes.isEmpty ? null : _exportCroppedPng,
                        icon: const Icon(Icons.send_rounded, size: 16),
                        label: const Text('Enviar'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: _palette.map((c) {
                      final active = c == _selectedColor;
                      return GestureDetector(
                        onTap: () => setState(() => _selectedColor = c),
                        child: Container(
                          margin: const EdgeInsets.only(right: 10),
                          width: 26,
                          height: 26,
                          decoration: BoxDecoration(
                            color: c,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: active ? NudgeTheme.accent : Colors.grey.withValues(alpha: 0.4),
                              width: active ? 3 : 1,
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  SegmentedButton<double>(
                    segments: const [
                      ButtonSegment(value: 3.0, label: Text('Fino')),
                      ButtonSegment(value: 6.5, label: Text('Medio')),
                      ButtonSegment(value: 11.0, label: Text('Grueso')),
                    ],
                    selected: {_strokeWidth},
                    onSelectionChanged: (s) => setState(() => _strokeWidth = s.first),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Container(
                margin: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: isDark ? const Color(0xFF0C0D10) : Colors.white,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: isDark ? const Color(0xFF26262A) : const Color(0xFFE2E2E6),
                  ),
                ),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    _canvasSize = Size(constraints.maxWidth, constraints.maxHeight);
                    return GestureDetector(
                      onPanStart: (details) {
                        setState(() {
                          _currentPoints = [details.localPosition];
                          _strokes.add(
                            DrawingStroke(
                              points: _currentPoints,
                              color: _selectedColor,
                              width: _strokeWidth,
                            ),
                          );
                        });
                      },
                      onPanUpdate: (details) {
                        setState(() {
                          _currentPoints.add(details.localPosition);
                        });
                      },
                      child: CustomPaint(
                        painter: _SketchPainter(_strokes),
                        size: Size.infinite,
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SketchPainter extends CustomPainter {
  final List<DrawingStroke> strokes;
  const _SketchPainter(this.strokes);

  @override
  void paint(Canvas canvas, Size size) {
    for (final stroke in strokes) {
      final paint = Paint()
        ..color = stroke.color
        ..strokeWidth = stroke.width
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;

      if (stroke.points.length == 1) {
        canvas.drawCircle(stroke.points.first, stroke.width / 2, paint..style = PaintingStyle.fill);
      } else {
        final path = Path()..moveTo(stroke.points.first.dx, stroke.points.first.dy);
        for (int i = 1; i < stroke.points.length; i++) {
          path.lineTo(stroke.points[i].dx, stroke.points[i].dy);
        }
        canvas.drawPath(path, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _SketchPainter oldDelegate) => true;
}

/// Dibujo guardado en la bóveda cifrada. Si aún se descarga, se actualiza
/// solo cuando termina.
class _DrawingImage extends StatefulWidget {
  const _DrawingImage({super.key, required this.message, required this.onConsumed});
  final LocalMessage message;

  /// Se llama cuando una foto temporal ya se vio y se borró.
  final VoidCallback onConsumed;

  @override
  State<_DrawingImage> createState() => _DrawingImageState();
}

class _DrawingImageState extends State<_DrawingImage> {
  Uint8List? _bytes;
  bool _pending = false;
  StreamSubscription<String>? _readySub;

  LocalMessage get _msg => widget.message;
  bool get _isPhoto => _msg.msgType == 'image';

  /// Foto temporal recibida que aún no se ha abierto.
  bool get _isTimed => _isPhoto && !_msg.isMine && _msg.viewSecs != null;

  @override
  void initState() {
    super.initState();
    _load();
    _readySub = ChatService.instance.onMediaReady.where((id) => id == _msg.id).listen((_) => _load());
  }

  Future<void> _load() async {
    final db = LocalDbService.instance;
    final bytes = await db.getMedia(_msg.id);
    final pending = bytes == null && await db.isMediaPending(_msg.id);
    if (!mounted) return;
    setState(() {
      _bytes = bytes;
      _pending = pending;
    });
  }

  @override
  void dispose() {
    _readySub?.cancel();
    super.dispose();
  }

  Future<void> _open(Uint8List bytes) async {
    final timed = _isTimed;
    // Fotos protegidas o temporales: nunca capturas mientras se ven.
    final protect = timed || (!_msg.isMine && !_msg.canSave);
    if (protect) await AppLockService.instance.forceSecure(true);
    try {
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => _PhotoViewer(
          bytes: bytes,
          viewSecs: timed ? _msg.viewSecs : null,
          canSave: _msg.isMine || _msg.canSave,
        ),
      ));
    } finally {
      if (protect) await AppLockService.instance.forceSecure(false);
    }
    if (timed) {
      // Se ve una sola vez: al cerrar (o al acabarse el tiempo) se borra.
      await LocalDbService.instance.consumePhoto(_msg.id);
      widget.onConsumed();
    }
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    final what = _isPhoto ? 'foto' : 'dibujo';
    if (bytes == null) {
      return Text(_pending ? '[Descargando $what…]' : '[${what[0].toUpperCase()}${what.substring(1)} no disponible]');
    }
    if (!_isPhoto) {
      return ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 220, maxHeight: 220),
        child: Image.memory(bytes, fit: BoxFit.contain, gaplessPlayback: true),
      );
    }

    final blurred = !_msg.isMine && (_msg.blur || _isTimed);
    Widget image = Image.memory(bytes, fit: BoxFit.cover, gaplessPlayback: true, cacheWidth: blurred ? 96 : 720);
    if (blurred) {
      image = Stack(
        fit: StackFit.passthrough,
        alignment: Alignment.center,
        children: [
          ImageFiltered(imageFilter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18), child: image),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(20)),
            child: Text(
              _isTimed ? '⏱ Toca para ver · ${_msg.viewSecs} s' : 'Toca para ver',
              style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      );
    }
    return GestureDetector(
      onTap: () => _open(bytes),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 240, maxHeight: 320),
        child: Stack(
          children: [
            ClipRRect(borderRadius: BorderRadius.circular(14), child: image),
            if (_msg.isMine && (_msg.viewSecs != null || _msg.blur))
              Positioned(
                right: 6,
                top: 6,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(12)),
                  child: Text(
                    _msg.viewSecs != null ? '⏱ ${_msg.viewSecs} s' : 'Desenfocada',
                    style: const TextStyle(color: Colors.white, fontSize: 11),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Foto a pantalla completa, con zoom. Solo se puede guardar si quien la
/// envió lo permitió, y nunca directo a la galería: el sistema pregunta dónde.
class _PhotoViewer extends StatefulWidget {
  const _PhotoViewer({required this.bytes, this.viewSecs, this.canSave = false});
  final Uint8List bytes;
  final int? viewSecs;
  final bool canSave;

  @override
  State<_PhotoViewer> createState() => _PhotoViewerState();
}

class _PhotoViewerState extends State<_PhotoViewer> {
  Timer? _timer;
  int _left = 0;

  @override
  void initState() {
    super.initState();
    final secs = widget.viewSecs;
    if (secs != null) {
      _left = secs;
      _timer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted) return;
        if (_left <= 1) {
          t.cancel();
          Navigator.of(context).maybePop();
        } else {
          setState(() => _left--);
        }
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _save() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    try {
      final uri = await AppLockService.instance.whileAway(() => FilePicker.saveFile(
            fileName: 'nudge_foto_$now.jpg',
            bytes: widget.bytes,
            dialogTitle: 'Guardar foto',
          ));
      if (uri != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Foto guardada.')));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo guardar la foto.')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final timed = widget.viewSecs != null;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: timed ? Text('⏱ $_left s', style: TextStyle(fontFamily: NudgeTheme.mono)) : null,
        actions: [
          if (widget.canSave && !timed)
            IconButton(tooltip: 'Guardar en el teléfono', icon: const Icon(Icons.download_rounded), onPressed: _save),
        ],
      ),
      body: InteractiveViewer(
        maxScale: 5,
        child: Center(child: Image.memory(widget.bytes, fit: BoxFit.contain)),
      ),
    );
  }
}

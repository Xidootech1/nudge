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
    _shakeCtrl.dispose();
    _msgCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadHistory() async {
    final history = await _localDb.getMessages(widget.peer.id);
    if (!mounted) return;
    setState(() => _messages = history);
    _scrollToBottom();
  }

  void _listenIncoming() {
    _sub = _chat.onMessageReceived.listen((msg) {
      if (msg.peerId != widget.peer.id || !mounted) return;
      _localDb.markChatAsRead(widget.peer.id);
      setState(() => _messages.add(msg));
      _scrollToBottom();

      if (msg.msgType == 'nudge' || msg.msgType == 'super_nudge') {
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
      final ok = await _confirmPhoto(clean);
      if (ok != true) return;
      final sent = await _chat.sendEncryptedPhoto(peer: widget.peer, jpegBytes: clean);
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
      final files = await FilePicker.pickFiles(type: FileType.image);
      if (files.length != 1) return null;
      final picked = files.first;
      if (picked.path == null) return null;
      return await File(picked.path!).readAsBytes();
    } finally {
      // El selector deja una copia en la caché de la app: se borra.
      await FilePicker.clearTemporaryFiles();
    }
  }

  Future<bool?> _confirmPhoto(Uint8List jpeg) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        contentPadding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 420),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Image.memory(jpeg, fit: BoxFit.contain),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Enviar')),
        ],
      ),
    );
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
              tooltip: 'Número de seguridad',
              icon: const Icon(Icons.verified_user_outlined),
              onPressed: _showSafetyNumber,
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
                        return _buildMessageItem(_messages[index], isDark);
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
                key: ValueKey(msg.id),
                messageId: msg.id,
                isPhoto: msg.msgType == 'image',
              ),
              const SizedBox(height: 2),
              Text(
                _formatTime(msg.createdAt),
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
              _formatTime(msg.createdAt),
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
                decoration: const InputDecoration(
                  hintText: 'Mensaje cifrado...',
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
  const _DrawingImage({super.key, required this.messageId, this.isPhoto = false});
  final String messageId;
  final bool isPhoto;

  @override
  State<_DrawingImage> createState() => _DrawingImageState();
}

class _DrawingImageState extends State<_DrawingImage> {
  Uint8List? _bytes;
  bool _pending = false;
  StreamSubscription<String>? _readySub;

  @override
  void initState() {
    super.initState();
    _load();
    _readySub = ChatService.instance.onMediaReady
        .where((id) => id == widget.messageId)
        .listen((_) => _load());
  }

  Future<void> _load() async {
    final db = LocalDbService.instance;
    final bytes = await db.getMedia(widget.messageId);
    final pending = bytes == null && await db.isMediaPending(widget.messageId);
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

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    final what = widget.isPhoto ? 'foto' : 'dibujo';
    if (bytes == null) {
      return Text(_pending ? '[Descargando $what…]' : '[${what[0].toUpperCase()}${what.substring(1)} no disponible]');
    }
    if (!widget.isPhoto) {
      return ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 220, maxHeight: 220),
        child: Image.memory(bytes, fit: BoxFit.contain, gaplessPlayback: true),
      );
    }
    return GestureDetector(
      onTap: () => Navigator.of(context).push(MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => _PhotoViewer(bytes: bytes),
      )),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 240, maxHeight: 320),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: Image.memory(bytes, fit: BoxFit.cover, gaplessPlayback: true, cacheWidth: 720),
        ),
      ),
    );
  }
}

/// Foto a pantalla completa, con zoom. A propósito no hay botón de guardar en
/// la galería: la foto vive solo dentro de la bóveda cifrada.
class _PhotoViewer extends StatelessWidget {
  const _PhotoViewer({required this.bytes});
  final Uint8List bytes;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(backgroundColor: Colors.black, foregroundColor: Colors.white),
      body: InteractiveViewer(
        maxScale: 5,
        child: Center(child: Image.memory(bytes, fit: BoxFit.contain)),
      ),
    );
  }
}

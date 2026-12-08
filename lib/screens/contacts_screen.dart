import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../core/theme.dart';
import '../services/backup_service.dart';
import '../services/push_service.dart';
import '../services/chat_service.dart';
import '../services/local_db_service.dart';
import 'chat_screen.dart';
import 'login_screen.dart';

class ContactsScreen extends StatefulWidget {
  final VoidCallback onToggleTheme;
  const ContactsScreen({super.key, required this.onToggleTheme});

  @override
  State<ContactsScreen> createState() => _ContactsScreenState();
}

class _ContactsScreenState extends State<ContactsScreen> {
  final _chat = ChatService.instance;
  final _localDb = LocalDbService.instance;
  ContactProfile? _me;
  List<ContactProfile> _contacts = [];
  List<UnreadCount> _unreadList = [];
  StreamSubscription<LocalMessage>? _msgSub;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _msgSub = _chat.onMessageReceived.listen((_) {
      _refreshUnread();
    });
    _initAll();
  }

  @override
  void dispose() {
    _msgSub?.cancel();
    super.dispose();
  }

  Future<void> _initAll() async {
    await _chat.startListening();
    unawaited(PushService.instance.register());
    await _refresh();
  }

  Future<void> _refreshUnread() async {
    final unread = await _localDb.getUnreadList();
    if (!mounted) return;
    setState(() => _unreadList = unread);
  }

  int _unreadFor(String peerId) {
    for (final item in _unreadList) {
      if (item.peerId == peerId) return item.count;
    }
    return 0;
  }

  Future<void> _refresh() async {
    setState(() => _loading = true);
    try {
      final me = await _chat.getMyProfile();
      final list = await _chat.loadContacts();
      final unread = await _localDb.getUnreadList();
      if (!mounted) return;
      setState(() {
        _me = me;
        _contacts = list;
        _unreadList = unread;
      });
    } catch (e) {
      _snack('Error cargando contactos: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _changeStatus(NudgeStatus newStatus) async {
    await _chat.updateMyPresence(status: newStatus);
    await _refresh();
  }

  Future<void> _editSubnick() async {
    final ctrl = TextEditingController(text: _me?.subnick ?? '');
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Mensaje personal (Subnick)'),
        content: TextField(
          controller: ctrl,
          maxLength: 60,
          decoration: const InputDecoration(
            hintText: 'Ej. Trabajando en el taller...',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Guardar'),
          ),
        ],
      ),
    );
    if (saved == true) {
      await _chat.updateMyPresence(subnick: ctrl.text);
      await _refresh();
    }
  }

  Future<void> _showAddContactDialog() async {
    final ctrl = TextEditingController();
    final added = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Agregar contacto'),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(
            labelText: 'Usuario de tu amigo',
            prefixText: '@',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Enviar solicitud'),
          ),
        ],
      ),
    );

    if (added == true && ctrl.text.trim().isNotEmpty) {
      try {
        await _chat.sendContactRequest(ctrl.text);
        _snack('Solicitud enviada.');
        await _refresh();
      } catch (e) {
        _snack(e.toString().replaceAll('Exception: ', ''));
      }
    }
  }

  Future<void> _showContactActions(ContactProfile peer) async {
    await showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.block, color: Colors.orange),
              title: Text('Bloquear a @${peer.username}'),
              subtitle: const Text('No podrá enviarte mensajes ni zumbidos'),
              onTap: () async {
                Navigator.pop(ctx);
                await _chat.blockUser(peer.id);
                _snack('Usuario bloqueado.');
                await _refresh();
              },
            ),
            ListTile(
              leading: const Icon(Icons.flag_outlined, color: Colors.redAccent),
              title: Text('Reportar a @${peer.username}'),
              onTap: () {
                Navigator.pop(ctx);
                _showReportDialog(peer);
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showReportDialog(ContactProfile peer) async {
    final reasonCtrl = TextEditingController();
    bool includeEvidence = false;

    final sent = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text('Reportar a @${peer.username}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: reasonCtrl,
                maxLines: 2,
                decoration: const InputDecoration(
                  hintText: 'Describe el motivo del reporte...',
                ),
              ),
              const SizedBox(height: 10),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: includeEvidence,
                onChanged: (v) => setDialogState(() => includeEvidence = v ?? false),
                title: const Text(
                  'Adjuntar últimos 5 mensajes como evidencia',
                  style: TextStyle(fontSize: 13),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Enviar reporte'),
            ),
          ],
        ),
      ),
    );

    if (sent == true && reasonCtrl.text.trim().isNotEmpty) {
      await _chat.reportUser(
        peerId: peer.id,
        reason: reasonCtrl.text.trim(),
        includeEvidence: includeEvidence,
      );
      _snack('Reporte enviado.');
    }
  }

  Future<void> _showPrivacySettings() async {
    await showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.brightness_6_outlined),
                title: const Text('Cambiar tema claro / oscuro'),
                onTap: () {
                  Navigator.pop(ctx);
                  widget.onToggleTheme();
                },
              ),
              ListTile(
                leading: const Icon(Icons.upload_file_outlined),
                title: const Text('Exportar copia de seguridad (.nudgebackup)'),
                subtitle: const Text('Guárdala en tu dispositivo, USB o nube personal'),
                onTap: () {
                  Navigator.pop(ctx);
                  _promptBackupPassword(isExport: true);
                },
              ),
              ListTile(
                leading: const Icon(Icons.download_for_offline_outlined),
                title: const Text('Restaurar copia de seguridad'),
                subtitle: const Text('Importa un archivo .nudgebackup cifrado'),
                onTap: () {
                  Navigator.pop(ctx);
                  _promptBackupPassword(isExport: false);
                },
              ),
              ListTile(
                leading: const Icon(Icons.logout),
                title: const Text('Cerrar sesión'),
                onTap: () async {
                  Navigator.pop(ctx);
                  await _chat.stopListening();
                  await PushService.instance.unregister();
                  await Supabase.instance.client.auth.signOut();
                  if (!mounted) return;
                  Navigator.of(context).pushReplacement(
                    MaterialPageRoute(
                      builder: (_) => LoginScreen(onToggleTheme: widget.onToggleTheme),
                    ),
                  );
                },
              ),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.delete_forever, color: Colors.redAccent),
                title: const Text(
                  'Eliminar cuenta definitivamente',
                  style: TextStyle(color: Colors.redAccent, fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Borra tu perfil, llaves y mensajes locales de forma irreversible',
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  _confirmDeleteAccount();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _promptBackupPassword({required bool isExport}) async {
    if (isExport) {
      await _exportBackup();
    } else {
      await _importBackup();
    }
  }

  Future<void> _exportBackup() async {
    final protection = await showDialog<BackupProtection>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('¿Cómo proteger el respaldo?'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, BackupProtection.recoveryKey),
            child: const ListTile(
              leading: Icon(Icons.key_rounded),
              title: Text('Clave de recuperación (recomendado)'),
              subtitle: Text('Nudge crea una clave imposible de adivinar. Guárdala en un lugar seguro.'),
            ),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, BackupProtection.password),
            child: const ListTile(
              leading: Icon(Icons.password_rounded),
              title: Text('Contraseña'),
              subtitle: Text('Mínimo 12 caracteres. Más cómoda, pero tan segura como la contraseña que elijas.'),
            ),
          ),
        ],
      ),
    );
    if (protection == null || !mounted) return;

    final secret = protection == BackupProtection.recoveryKey
        ? await _showNewRecoveryKey()
        : await _askNewBackupPassword();
    if (secret == null) return;

    try {
      _snack('Cifrando respaldo…');
      await BackupService.instance.exportEncryptedBackup(protection: protection, secret: secret);
    } catch (e) {
      _snack('No se pudo crear el respaldo: ${e.toString().replaceAll('Exception: ', '')}');
    }
  }

  Future<String?> _showNewRecoveryKey() {
    final key = BackupService.instance.generateRecoveryKey();
    var saved = false;
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Tu clave de recuperación'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Anótala o guárdala en tu gestor de contraseñas. Sin ella nadie puede abrir '
                'este respaldo, ni siquiera nosotros. Nudge no la guarda.',
              ),
              const SizedBox(height: 14),
              SelectableText(
                key,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 15, fontWeight: FontWeight.w600),
              ),
              TextButton.icon(
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: key));
                  // Borra el portapapeles al minuto para que otras apps no la lean.
                  Future.delayed(const Duration(minutes: 1), () async {
                    final current = await Clipboard.getData(Clipboard.kTextPlain);
                    if (current?.text == key) await Clipboard.setData(const ClipboardData(text: ''));
                  });
                },
                icon: const Icon(Icons.copy_rounded, size: 18),
                label: const Text('Copiar (se borra en 1 minuto)'),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: saved,
                onChanged: (v) => setLocal(() => saved = v ?? false),
                title: const Text('Ya la guardé en un lugar seguro'),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
            FilledButton(
              onPressed: saved ? () => Navigator.pop(ctx, key) : null,
              child: const Text('Exportar'),
            ),
          ],
        ),
      ),
    );
  }

  Future<String?> _askNewBackupPassword() async {
    final pass = TextEditingController();
    final confirm = TextEditingController();
    String? error;
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Contraseña del respaldo'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: pass,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Contraseña (mínimo 12 caracteres)'),
              ),
              TextField(
                controller: confirm,
                obscureText: true,
                decoration: InputDecoration(labelText: 'Repítela', errorText: error),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
            FilledButton(
              onPressed: () {
                if (pass.text.length < 12) {
                  setLocal(() => error = 'Usa al menos 12 caracteres.');
                } else if (pass.text != confirm.text) {
                  setLocal(() => error = 'Las contraseñas no coinciden.');
                } else {
                  Navigator.pop(ctx, pass.text);
                }
              },
              child: const Text('Exportar'),
            ),
          ],
        ),
      ),
    );
    pass.dispose();
    confirm.dispose();
    return result;
  }

  Future<void> _importBackup() async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Restaurar respaldo'),
        content: TextField(
          controller: ctrl,
          obscureText: true,
          decoration: const InputDecoration(labelText: 'Clave de recuperación o contraseña'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Seleccionar archivo')),
        ],
      ),
    );
    final secret = ctrl.text.trim();
    ctrl.dispose();
    if (ok != true || secret.isEmpty) return;

    try {
      final count = await BackupService.instance.importEncryptedBackup(secret);
      if (count >= 0) _snack('Respaldo restaurado ($count mensajes recuperados).');
    } catch (e) {
      _snack('No se pudo abrir el respaldo: revisa tu clave o contraseña.');
    }
  }

  Future<void> _confirmDeleteAccount() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('¿Eliminar cuenta definitivamente?'),
        content: const Text(
          'Esta acción destruye tus llaves privadas, tu bóveda local y todo tu registro en Supabase. No se puede deshacer.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Sí, borrar todo'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      try {
        await _chat.deleteAccountPermanently();
        if (!mounted) return;
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(
            builder: (_) => LoginScreen(onToggleTheme: widget.onToggleTheme),
          ),
          (_) => false,
        );
      } catch (e) {
        _snack('Error al eliminar cuenta: $e');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final incoming = _contacts.where((c) => c.relationStatus == 'pending_incoming').toList();
    final active = _contacts.where((c) => c.relationStatus == 'accepted').toList();

    return Scaffold(
      appBar: AppBar(
        title: Text('Nudge', style: GoogleFonts.ibmPlexMono(fontWeight: FontWeight.bold)),
        actions: [
          IconButton(
            onPressed: _showAddContactDialog,
            icon: const Icon(Icons.person_add_alt_1_rounded),
            tooltip: 'Agregar contacto',
          ),
          IconButton(
            onPressed: _showPrivacySettings,
            icon: const Icon(Icons.shield_outlined),
            tooltip: 'Privacidad y cuenta',
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (_me != null) _buildMyHeader(_me!, isDark),
                  const SizedBox(height: 18),
                  if (incoming.isNotEmpty) ...[
                    Text(
                      'SOLICITUDES PENDIENTES (${incoming.length})',
                      style: GoogleFonts.ibmPlexMono(
                        fontSize: 11,
                        color: const Color(0xFF8A8D96),
                      ),
                    ),
                    const SizedBox(height: 8),
                    ...incoming.map((peer) => Card(
                          child: ListTile(
                            title: Text(peer.displayName),
                            subtitle: Text('@${peer.username}'),
                            trailing: FilledButton(
                              onPressed: () async {
                                await _chat.acceptContactRequest(peer.id);
                                await _refresh();
                              },
                              child: const Text('Aceptar'),
                            ),
                          ),
                        )),
                    const SizedBox(height: 18),
                  ],
                  Text(
                    'CONTACTOS (${active.length})',
                    style: GoogleFonts.ibmPlexMono(
                      fontSize: 11,
                      color: const Color(0xFF8A8D96),
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (active.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 40),
                      child: Column(
                        children: [
                          const Icon(Icons.people_outline, size: 44, color: Color(0xFF8A8D96)),
                          const SizedBox(height: 10),
                          const Text('Aún no tienes contactos agregados.'),
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                            onPressed: _showAddContactDialog,
                            icon: const Icon(Icons.person_add),
                            label: const Text('Agregar por @usuario'),
                          ),
                        ],
                      ),
                    )
                  else
                    ...active.map((peer) => _buildContactTile(peer, isDark)),
                ],
              ),
      ),
    );
  }

  Widget _buildMyHeader(ContactProfile me, bool isDark) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF16181D) : Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: me.status.color.withValues(alpha: 0.6),
          width: 1.5,
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: me.status.color, width: 2.5),
            ),
            child: Icon(Icons.person_rounded, color: me.status.color, size: 28),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        me.displayName,
                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    PopupMenuButton<NudgeStatus>(
                      initialValue: me.status,
                      onSelected: _changeStatus,
                      itemBuilder: (_) => NudgeStatus.values
                          .map((st) => PopupMenuItem(
                                value: st,
                                child: Row(
                                  children: [
                                    Container(
                                      width: 10,
                                      height: 10,
                                      decoration: BoxDecoration(
                                        color: st.color,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Text(st.label),
                                  ],
                                ),
                              ))
                          .toList(),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: me.status.color.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          '${me.status.label} ▾',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: me.status.color,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                InkWell(
                  onTap: _editSubnick,
                  child: Text(
                    me.subnick.isEmpty ? '+ Toca para poner un subnick...' : me.subnick,
                    style: TextStyle(
                      fontSize: 12,
                      color: const Color(0xFF8A8D96),
                      fontStyle: me.subnick.isEmpty ? FontStyle.italic : FontStyle.normal,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildContactTile(ContactProfile peer, bool isDark) {
    final unread = _unreadFor(peer.id);

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ListTile(
        onLongPress: () => _showContactActions(peer),
        onTap: () async {
          await Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => ChatScreen(peer: peer),
            ),
          );
          await _refreshUnread();
        },
        leading: Container(
          width: 46,
          height: 46,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: peer.status.color, width: 2.2),
          ),
          child: Center(
            child: Text(
              peer.displayName.substring(0, 1).toUpperCase(),
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 18,
                color: peer.status.color,
              ),
            ),
          ),
        ),
        title: Text(peer.displayName, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(
          unread > 0
              ? '$unread ${unread == 1 ? 'mensaje nuevo' : 'mensajes nuevos'}'
              : (peer.subnick.isNotEmpty
                  ? peer.subnick
                  : '@${peer.username} · ${peer.status.label}'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: unread > 0
              ? const TextStyle(
                  color: NudgeTheme.accent,
                  fontWeight: FontWeight.w600,
                )
              : null,
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (unread > 0)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: NudgeTheme.accent,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '$unread',
                  style: const TextStyle(
                    color: Color(0xFF0C0D10),
                    fontWeight: FontWeight.w800,
                    fontSize: 12,
                  ),
                ),
              ),
            IconButton(
              icon: const Icon(Icons.more_vert),
              onPressed: () => _showContactActions(peer),
            ),
          ],
        ),
      ),
    );
  }
}
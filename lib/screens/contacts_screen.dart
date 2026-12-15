import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../core/appearance_controller.dart';
import '../core/nudge_theme_engine.dart';
import '../core/theme.dart';
import '../services/backup_service.dart';
import '../services/push_service.dart';
import '../services/chat_service.dart';
import '../services/device_service.dart';
import '../services/local_db_service.dart';
import '../services/tor_connection.dart';
import 'chat_screen.dart';
import 'connection_screen.dart';
import 'login_screen.dart';
import 'security_screen.dart';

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
    _movedSub?.cancel();
    super.dispose();
  }

  StreamSubscription<void>? _movedSub;

  Future<void> _initAll() async {
    _movedSub = _chat.onDeviceRemoved.listen((_) => _handleDeviceRemoved());
    // Sin dispositivo registrado el servidor no entrega ningún dato.
    try {
      await DeviceService.instance.ensureRegistered();
    } on DeviceRemovedException {
      await _handleDeviceRemoved();
      return;
    } catch (e) {
      debugPrint('No se pudo registrar el dispositivo: $e');
    }
    if (!await _ensureProfile()) return;
    await _chat.startListening();
    unawaited(PushService.instance.register());
    await _refresh();
  }

  void _goToLogin() {
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => LoginScreen(onToggleTheme: widget.onToggleTheme)),
      (_) => false,
    );
  }

  /// Otro dispositivo de la cuenta cerró esta sesión: se borran aquí los
  /// chats y las llaves, por si este teléfono se perdió o lo robaron.
  Future<void> _handleDeviceRemoved() async {
    await _chat.signOut(deviceRemoved: true);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Se cerró la sesión en este dispositivo'),
        content: const Text(
          'La cerraron desde otro de tus dispositivos. Por seguridad, los chats y las llaves de este '
          'teléfono se borraron. Si vuelves a entrar aquí, será un dispositivo nuevo.',
        ),
        actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Entendido'))],
      ),
    );
    _goToLogin();
  }

  /// Cuentas creadas con confirmación de correo, o cuyo @usuario estaba
  /// ocupado, pueden no tener perfil: se pide aquí. Devuelve false si se canceló.
  Future<bool> _ensureProfile() async {
    try {
      if (await _chat.hasMyProfile()) return true;
    } catch (_) {
      // Sin red al abrir: seguir, la lista mostrará el error y se reintenta.
      return true;
    }
    final suggested = await _chat.pendingUsername() ?? '';
    if (!mounted) return false;
    final userCtrl = TextEditingController(text: suggested);
    final nameCtrl = TextEditingController();
    String? error;
    final done = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Elige tu @usuario'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: userCtrl,
                decoration: InputDecoration(labelText: '@usuario', errorText: error),
              ),
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(labelText: 'Nombre visible (opcional)'),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Salir')),
            FilledButton(
              onPressed: () async {
                try {
                  await _chat.createMyProfile(username: userCtrl.text, displayName: nameCtrl.text);
                  if (ctx.mounted) Navigator.pop(ctx, true);
                } catch (e) {
                  setLocal(() => error = e.toString().replaceFirst('Exception: ', ''));
                }
              },
              child: const Text('Continuar'),
            ),
          ],
        ),
      ),
    );
    userCtrl.dispose();
    nameCtrl.dispose();
    if (done == true) return true;
    await _chat.signOut();
    _goToLogin();
    return false;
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
      if (mounted) suggestProtectedMode(context, e);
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
              leading: Icon(Icons.flag_outlined, color: Theme.of(context).colorScheme.error),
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

  String _appearanceSummary() {
    final a = AppearanceController.instance;
    return a.base == NudgeBaseTheme.eInkPaper
        ? '${a.base.label} · ${a.eInkMode.label}'
        : '${a.base.label} · ${a.aeroBrightness == Brightness.dark ? 'oscuro' : 'claro'}';
  }

  /// Apariencia (S26, primera parte): los dos temas integrados y el
  /// alternador rápido de E-Ink. El Estudio completo llega en la Fase 3.
  Future<void> _showAppearance() async {
    final a = AppearanceController.instance;
    await showModalBottomSheet(
      context: context,
      builder: (ctx) => ListenableBuilder(
        listenable: a,
        builder: (ctx, _) {
          Widget option(String title, String subtitle, bool selected, Future<void> Function() onTap) => ListTile(
                leading: Icon(selected ? Icons.radio_button_checked : Icons.radio_button_off,
                    color: selected ? Theme.of(ctx).colorScheme.primary : null),
                title: Text(title),
                subtitle: Text(subtitle),
                onTap: onTap,
              );
          final aero = a.base == NudgeBaseTheme.aero09;
          final eInk = a.base == NudgeBaseTheme.eInkPaper;
          return SafeArea(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  option("Aero '09 oscuro", 'Vidrio pulido, halos de presencia', aero && a.aeroBrightness == Brightness.dark,
                      () => a.useAero(Brightness.dark)),
                  option("Aero '09 claro", 'Vidrio pulido sobre cielo claro', aero && a.aeroBrightness == Brightness.light,
                      () => a.useAero(Brightness.light)),
                  const Divider(indent: NudgeLayout.listDividerIndent),
                  for (final m in EInkMode.values)
                    option('E-Ink Paper · ${m.label}', 'Lectura mate, sin fondos ni GIFs', eInk && a.eInkMode == m,
                        () => a.useEInk(m)),
                  const Divider(indent: NudgeLayout.listDividerIndent),
                  SwitchListTile(
                    secondary: const Icon(Icons.chrome_reader_mode_outlined),
                    title: const Text('Modo Lectura'),
                    subtitle: const Text('Tipografía legible y sin animaciones'),
                    value: a.readingMode,
                    onChanged: a.setReadingMode,
                  ),
                  SwitchListTile(
                    secondary: const Icon(Icons.style_outlined),
                    title: const Text('Mostrar diseños de contactos'),
                    subtitle: const Text('Se puede cambiar en cada chat'),
                    value: a.showContactDesigns,
                    onChanged: a.setShowContactDesigns,
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    if (mounted) setState(() {});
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
                leading: const Icon(Icons.palette_outlined),
                title: const Text('Apariencia y temas'),
                subtitle: Text(_appearanceSummary()),
                onTap: () {
                  Navigator.pop(ctx);
                  _showAppearance();
                },
              ),
              ListTile(
                leading: const Icon(Icons.lock_outline_rounded),
                title: const Text('Seguridad'),
                subtitle: const Text('Capturas de pantalla, PIN y huella'),
                onTap: () {
                  Navigator.pop(ctx);
                  SecurityScreen.open(context);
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
                  await _chat.signOut();
                  _goToLogin();
                },
              ),
              const Divider(),
              ListTile(
                leading: Icon(Icons.delete_forever, color: Theme.of(context).colorScheme.error),
                title: Text(
                  'Eliminar cuenta definitivamente',
                  style: TextStyle(color: Theme.of(context).colorScheme.error, fontWeight: FontWeight.w600),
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

    await _saveBackup(protection, secret);
  }

  Future<void> _saveBackup(BackupProtection protection, String secret) async {
    if (!mounted) return;
    final destination = await showDialog<BackupDestination>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('¿Dónde guardar el respaldo?'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, BackupDestination.file),
            child: const ListTile(
              leading: Icon(Icons.folder_rounded),
              title: Text('En una carpeta del teléfono'),
              subtitle: Text('Por ejemplo Descargas. No se borra si desinstalas Nudge.'),
            ),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, BackupDestination.share),
            child: const ListTile(
              leading: Icon(Icons.cloud_upload_rounded),
              title: Text('En otra app'),
              subtitle: Text('Drive, correo, Telegram… Lo más seguro si cambias de teléfono.'),
            ),
          ),
        ],
      ),
    );
    if (destination == null || !mounted) return;

    BackupExportResult result;
    try {
      _snack('Cifrando respaldo…');
      result = await BackupService.instance.exportEncryptedBackup(
        protection: protection,
        secret: secret,
        destination: destination,
      );
    } catch (e) {
      _snack('No se pudo crear el respaldo: ${e.toString().replaceAll('Exception: ', '')}');
      return;
    }
    if (!mounted) return;
    if (result == BackupExportResult.saved) {
      _snack('Respaldo guardado. Antes de desinstalar Nudge, confirma que el archivo está ahí.');
      return;
    }
    final retry = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('El respaldo NO se guardó'),
        content: const Text(
          'Cerraste la ventana sin elegir dónde guardarlo. Si desinstalas Nudge ahora, '
          'perderás tus chats.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Ahora no')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Intentar de nuevo')),
        ],
      ),
    );
    if (retry == true) await _saveBackup(protection, secret);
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
    // Sin trim(): una contraseña puede empezar o terminar con espacio. La
    // clave de recuperación ignora espacios por su cuenta.
    final secret = ctrl.text;
    ctrl.dispose();
    if (ok != true || secret.trim().isEmpty) return;

    try {
      final count = await BackupService.instance.importEncryptedBackup(secret);
      if (count >= 0) _snack('Respaldo restaurado ($count mensajes recuperados).');
    } on WrongAccountBackupException catch (e) {
      _snack(e.toString());
    } catch (e) {
      _snack('No se pudo abrir el respaldo: revisa tu clave o contraseña.');
    }
  }

  Future<void> _confirmDeleteAccount() async {
    // Un dispositivo nuevo espera 24 h (el servidor también lo comprueba).
    if (!DeviceService.instance.isTrusted) {
      _snack('Este dispositivo es nuevo: podrás eliminar la cuenta 24 horas después de iniciar sesión aquí.');
      return;
    }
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
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error, foregroundColor: Theme.of(context).colorScheme.onError),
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
        title: Text('Nudge', style: TextStyle(fontFamily: NudgeTheme.mono, fontWeight: FontWeight.bold)),
        actions: [
          IconButton(
            onPressed: _showAddContactDialog,
            icon: const Icon(Icons.person_add_alt_1_rounded),
            tooltip: 'Agregar contacto',
          ),
          IconButton(
            onPressed: () => ConnectionScreen.open(context),
            icon: Icon(TorConnection.instance.isActive ? Icons.vpn_lock : Icons.public),
            tooltip: 'Conexión',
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
                      style: TextStyle(fontFamily: NudgeTheme.mono, 
                        fontSize: 11,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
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
                    style: TextStyle(fontFamily: NudgeTheme.mono, 
                      fontSize: 11,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (active.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 40),
                      child: Column(
                        children: [
                          Icon(Icons.people_outline, size: 44, color: Theme.of(context).colorScheme.onSurfaceVariant),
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
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: me.status.colorOf(context).withValues(alpha: 0.6),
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
              border: Border.all(color: me.status.colorOf(context), width: 2.5),
            ),
            child: Icon(Icons.person_rounded, color: me.status.colorOf(context), size: 28),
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
                          color: me.status.colorOf(context).withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          '${me.status.label} ▾',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: me.status.colorOf(context),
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
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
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
            border: Border.all(color: peer.status.colorOf(context), width: 2.2),
          ),
          child: Center(
            child: Text(
              initialOf(peer.displayName),
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 18,
                color: peer.status.colorOf(context),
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
              ? TextStyle(
                  color: Theme.of(context).colorScheme.primary,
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
                  color: Theme.of(context).colorScheme.primary,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '$unread',
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onPrimary,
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
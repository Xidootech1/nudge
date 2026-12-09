import 'package:flutter/material.dart';

import '../services/app_lock_service.dart';
import '../services/chat_service.dart';

/// Ajustes de seguridad de este dispositivo: capturas y candado.
class SecurityScreen extends StatefulWidget {
  const SecurityScreen({super.key});

  static Future<void> open(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SecurityScreen()));

  @override
  State<SecurityScreen> createState() => _SecurityScreenState();
}

class _SecurityScreenState extends State<SecurityScreen> {
  final _lock = AppLockService.instance;
  bool? _blockShots;
  bool _bioAvailable = false;
  int? _inactivityMonths;

  static const _lockAfterOptions = {
    0: 'Al salir de la app',
    60: 'Después de 1 minuto',
    300: 'Después de 5 minutos',
    1800: 'Después de 30 minutos',
  };

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final shots = await _lock.screenshotsBlocked();
    final bio = await _lock.biometricsAvailable();
    final months = await ChatService.instance.touchActivity();
    if (mounted) {
      setState(() {
        _blockShots = shots;
        _bioAvailable = bio;
        _inactivityMonths = months;
      });
    }
  }

  void _snack(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _toggleShots(bool on) async {
    await _lock.setScreenshotsBlocked(on);
    setState(() => _blockShots = on);
  }

  /// Elige PIN o contraseña y lo pide dos veces.
  Future<void> _chooseSecret() async {
    final kind = await showDialog<LockKind>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('¿Cómo quieres abrir Nudge?'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, LockKind.pin),
            child: const ListTile(
              leading: Icon(Icons.pin_outlined),
              title: Text('PIN'),
              subtitle: Text('De 4 a 8 números'),
            ),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, LockKind.password),
            child: const ListTile(
              leading: Icon(Icons.password_rounded),
              title: Text('Contraseña'),
              subtitle: Text('6 caracteres o más'),
            ),
          ),
        ],
      ),
    );
    if (kind == null || !mounted) return;

    final first = TextEditingController();
    final second = TextEditingController();
    String? error;
    final secret = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(kind == LockKind.pin ? 'Nuevo PIN' : 'Nueva contraseña'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: first,
                autofocus: true,
                obscureText: true,
                keyboardType: kind == LockKind.pin ? TextInputType.number : TextInputType.visiblePassword,
                decoration: InputDecoration(labelText: kind == LockKind.pin ? 'PIN' : 'Contraseña'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: second,
                obscureText: true,
                keyboardType: kind == LockKind.pin ? TextInputType.number : TextInputType.visiblePassword,
                decoration: const InputDecoration(labelText: 'Repítelo'),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(error!, style: const TextStyle(color: Colors.redAccent)),
                ),
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  'Si lo olvidas, podrás quitarlo con la contraseña de tu cuenta.',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
            FilledButton(
              onPressed: () {
                final invalid = AppLockService.validateSecret(kind, first.text);
                if (invalid != null) {
                  setLocal(() => error = invalid);
                } else if (first.text != second.text) {
                  setLocal(() => error = 'No coinciden.');
                } else {
                  Navigator.pop(ctx, first.text);
                }
              },
              child: const Text('Guardar'),
            ),
          ],
        ),
      ),
    );
    first.dispose();
    second.dispose();
    if (secret == null) return;
    await _lock.setSecret(kind, secret);
    if (mounted) {
      setState(() {});
      _snack('Candado activado.');
    }
  }

  Future<void> _disableLock() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('¿Quitar el candado?'),
        content: const Text('Cualquiera con tu teléfono desbloqueado podrá abrir tus chats.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Quitar')),
        ],
      ),
    );
    if (ok == true) {
      await _lock.disable();
      if (mounted) setState(() {});
    }
  }

  Future<void> _toggleBiometrics(bool on) async {
    final ok = await _lock.setBiometrics(on);
    if (!ok && mounted) _snack('No se pudo comprobar la huella o el rostro.');
    if (mounted) setState(() {});
  }

  Future<void> _setInactivity(int months) async {
    try {
      await ChatService.instance.setInactivityMonths(months);
      if (mounted) setState(() => _inactivityMonths = months);
    } catch (_) {
      if (mounted) _snack('No se pudo guardar. Revisa tu conexión.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = _lock.settings;
    return Scaffold(
      appBar: AppBar(title: const Text('Seguridad')),
      body: ListView(
        children: [
          const _Header('Pantalla'),
          SwitchListTile(
            secondary: const Icon(Icons.screenshot_monitor_outlined),
            title: const Text('Bloquear capturas de pantalla'),
            subtitle: const Text('Tampoco se ve el contenido en la lista de apps recientes ni al grabar la pantalla.'),
            value: _blockShots ?? true,
            onChanged: _blockShots == null ? null : _toggleShots,
          ),
          SwitchListTile(
            secondary: const Icon(Icons.notifications_off_outlined),
            title: const Text('Ocultar contenido en notificaciones'),
            subtitle: const Text('Solo dice "Mensaje nuevo", sin nombre ni texto.'),
            value: s.hidePreviews,
            onChanged: (v) async {
              await _lock.setHidePreviews(v);
              if (mounted) setState(() {});
            },
          ),
          const Divider(),
          const _Header('Candado de la app'),
          if (!s.enabled)
            ListTile(
              leading: const Icon(Icons.lock_open_rounded),
              title: const Text('Activar PIN o contraseña'),
              subtitle: const Text('Se pide al abrir Nudge.'),
              onTap: _chooseSecret,
            )
          else ...[
            ListTile(
              leading: const Icon(Icons.lock_rounded),
              title: Text(s.kind == LockKind.pin ? 'Cambiar PIN' : 'Cambiar contraseña'),
              onTap: _chooseSecret,
            ),
            SwitchListTile(
              secondary: const Icon(Icons.fingerprint),
              title: const Text('Desbloquear con huella o rostro'),
              subtitle: Text(
                _bioAvailable
                    ? 'El PIN sigue sirviendo si la huella falla.'
                    : 'Este dispositivo no tiene huella o rostro configurados.',
              ),
              value: s.biometrics,
              onChanged: _bioAvailable ? _toggleBiometrics : null,
            ),
            ListTile(
              leading: const Icon(Icons.timer_outlined),
              title: const Text('Bloquear'),
              trailing: DropdownButton<int>(
                value: _lockAfterOptions.containsKey(s.lockAfterSeconds) ? s.lockAfterSeconds : 60,
                underline: const SizedBox(),
                items: _lockAfterOptions.entries
                    .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
                    .toList(),
                onChanged: (v) async {
                  if (v == null) return;
                  await _lock.setLockAfter(v);
                  if (mounted) setState(() {});
                },
              ),
            ),
            ListTile(
              leading: const Icon(Icons.no_encryption_gmailerrorred_outlined, color: Colors.redAccent),
              title: const Text('Quitar candado', style: TextStyle(color: Colors.redAccent)),
              onTap: _disableLock,
            ),
          ],
          const Divider(),
          const _Header('Cuenta'),
          ListTile(
            leading: const Icon(Icons.auto_delete_outlined),
            title: const Text('Borrar mi cuenta si no la uso en'),
            subtitle: Text(_inactivityMonths == null
                ? 'No disponible ahora mismo.'
                : 'Se borran tu perfil, contactos y llaves. Cada vez que abres Nudge el plazo vuelve a empezar.'),
            trailing: DropdownButton<int>(
              value: _inactivityMonths,
              underline: const SizedBox(),
              items: const [
                DropdownMenuItem(value: 1, child: Text('1 mes')),
                DropdownMenuItem(value: 3, child: Text('3 meses')),
                DropdownMenuItem(value: 6, child: Text('6 meses')),
              ],
              onChanged: _inactivityMonths == null ? null : (v) => v == null ? null : _setInactivity(v),
            ),
          ),
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  final String text;
  const _Header(this.text);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
    child: Text(
      text,
      style: TextStyle(color: Theme.of(context).colorScheme.secondary, fontWeight: FontWeight.w600),
    ),
  );
}

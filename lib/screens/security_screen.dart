import 'package:flutter/material.dart';

import '../services/app_lock_service.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../services/chat_service.dart';
import '../services/device_service.dart';
import 'devices_screen.dart';
import '../services/two_factor_service.dart';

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

  /// null = cargando; luego si la verificación en dos pasos está activa.
  bool? _twoFactorOn;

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
    bool? twoFactor;
    try {
      twoFactor = await TwoFactorService.instance.activeFactor() != null;
    } catch (_) {}
    if (mounted) {
      setState(() {
        _blockShots = shots;
        _bioAvailable = bio;
        _inactivityMonths = months;
        _twoFactorOn = twoFactor;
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
                  child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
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

  /// Los cambios de seguridad esperan 24 h en un dispositivo nuevo.
  bool _trustedOrWarn() {
    try {
      DeviceService.instance.requireTrusted();
      return true;
    } on DeviceNotTrustedException catch (e) {
      final l = e.until.toLocal();
      String two(int n) => n.toString().padLeft(2, '0');
      _snack('Este dispositivo es nuevo: podrás hacer este cambio desde el '
          '${two(l.day)}/${two(l.month)} a las ${two(l.hour)}:${two(l.minute)}.');
      return false;
    }
  }

  Future<void> _enableTwoFactor() async {
    if (!_trustedOrWarn()) return;
    final _Enrollment enroll;
    try {
      final r = await TwoFactorService.instance.startEnroll();
      enroll = _Enrollment(r.id, r.totp!.secret, r.totp!.uri);
    } catch (e) {
      _snack('No se pudo empezar: $e');
      return;
    }
    if (!mounted) return;
    final codeCtrl = TextEditingController();
    String? error;
    var busy = false;
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Activar verificación en dos pasos'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('1. Abre tu app de autenticación (Aegis, Google Authenticator…) y escanea el código, '
                    'o agrega a mano la clave.'),
                const SizedBox(height: 12),
                Container(
                  color: Colors.white,
                  padding: const EdgeInsets.all(8),
                  child: QrImageView(data: enroll.uri, size: 180),
                ),
                const SizedBox(height: 8),
                SelectableText(enroll.secret,
                    textAlign: TextAlign.center, style: const TextStyle(fontFamily: 'IBMPlexMono', fontSize: 13)),
                TextButton.icon(
                  onPressed: () => Clipboard.setData(ClipboardData(text: enroll.secret)),
                  icon: const Icon(Icons.copy, size: 16),
                  label: const Text('Copiar clave'),
                ),
                const Text(
                  'Guarda esta clave en un lugar seguro: si pierdes el teléfono con la app de autenticación, '
                  'la necesitas para volver a entrar.',
                  style: TextStyle(fontSize: 12, color: Colors.orangeAccent),
                ),
                const SizedBox(height: 12),
                const Text('2. Escribe el código de 6 dígitos que muestra la app.'),
                TextField(
                  controller: codeCtrl,
                  keyboardType: TextInputType.number,
                  maxLength: 6,
                  decoration: const InputDecoration(counterText: '', hintText: '000000'),
                ),
                if (error != null) Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: busy ? null : () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      setLocal(() {
                        busy = true;
                        error = null;
                      });
                      try {
                        await TwoFactorService.instance.verify(enroll.id, codeCtrl.text.trim());
                        if (ctx.mounted) Navigator.pop(ctx, true);
                      } catch (_) {
                        setLocal(() => error = 'Código incorrecto. Revisa la hora del teléfono e inténtalo de nuevo.');
                      } finally {
                        if (ctx.mounted) setLocal(() => busy = false);
                      }
                    },
              child: const Text('Activar'),
            ),
          ],
        ),
      ),
    );
    codeCtrl.dispose();
    if (ok == true && mounted) {
      setState(() => _twoFactorOn = true);
      _snack('Verificación en dos pasos activada.');
    }
  }

  Future<void> _disableTwoFactor() async {
    if (!_trustedOrWarn()) return;
    final codeCtrl = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('¿Desactivar verificación en dos pasos?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Escribe un código actual de tu app de autenticación para confirmar.'),
            TextField(
              controller: codeCtrl,
              autofocus: true,
              keyboardType: TextInputType.number,
              maxLength: 6,
              decoration: const InputDecoration(counterText: '', hintText: '000000'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, codeCtrl.text.trim()), child: const Text('Desactivar')),
        ],
      ),
    );
    codeCtrl.dispose();
    if (code == null || code.isEmpty) return;
    try {
      await TwoFactorService.instance.disable(code);
      if (mounted) setState(() => _twoFactorOn = false);
    } catch (_) {
      _snack('Código incorrecto. No se desactivó.');
    }
  }

  Future<void> _setInactivity(int months) async {
    if (!_trustedOrWarn()) return;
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
              leading: Icon(Icons.no_encryption_gmailerrorred_outlined, color: Theme.of(context).colorScheme.error),
              title: Text('Quitar candado', style: TextStyle(color: Theme.of(context).colorScheme.error)),
              onTap: _disableLock,
            ),
          ],
          const Divider(),
          const _Header('Cuenta'),
          ListTile(
            leading: const Icon(Icons.devices_outlined),
            title: const Text('Dispositivos'),
            subtitle: const Text('Dónde está abierta tu cuenta. Cierra las sesiones que no reconozcas.'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => DevicesScreen.open(context),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.verified_user_outlined),
            title: const Text('Verificación en dos pasos'),
            subtitle: Text(_twoFactorOn == null
                ? 'No disponible ahora mismo.'
                : 'Al iniciar sesión en otro dispositivo se pide un código de tu app de autenticación.'),
            value: _twoFactorOn ?? false,
            onChanged: _twoFactorOn == null ? null : (on) => on ? _enableTwoFactor() : _disableTwoFactor(),
          ),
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

/// Lo que hace falta del alta de 2FA (id del factor, clave y enlace otpauth).
class _Enrollment {
  final String id;
  final String secret;
  final String uri;
  const _Enrollment(this.id, this.secret, this.uri);
}

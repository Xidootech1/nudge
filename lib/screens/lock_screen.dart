import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/theme.dart';
import '../features/nudge_space/secure_theme.dart';
import '../services/app_lock_service.dart';
import '../services/device_service.dart';
import '../services/two_factor_service.dart';

/// Pantalla de candado. Se dibuja encima de toda la app (ver NudgeApp.builder)
/// mientras [AppLockService.isLocked] sea verdadero.
class LockScreen extends StatefulWidget {
  const LockScreen({super.key});

  @override
  State<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<LockScreen> {
  final _lock = AppLockService.instance;
  final _passCtrl = TextEditingController();
  final _accountCtrl = TextEditingController();
  bool _forgotMode = false;
  bool _needCode = false;
  String _pin = '';
  bool _checking = false;
  String? _error;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _lock.waitBeforeNextTry > Duration.zero) setState(() {});
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _tryBiometrics());
  }

  @override
  void dispose() {
    _tick?.cancel();
    _passCtrl.dispose();
    _accountCtrl.dispose();
    super.dispose();
  }

  Future<void> _tryBiometrics() async {
    if (!_lock.settings.biometrics) return;
    await _lock.unlockWithBiometrics();
  }

  Future<void> _submit(String secret) async {
    if (_checking || secret.isEmpty) return;
    setState(() {
      _checking = true;
      _error = null;
    });
    final ok = await _lock.verify(secret);
    if (!mounted) return;
    setState(() {
      _checking = false;
      _pin = '';
      _passCtrl.clear();
      if (!ok) {
        final wait = _lock.waitBeforeNextTry;
        _error = wait > Duration.zero
            ? null
            : 'Incorrecto. Te quedan ${AppLockService.maxFreeAttempts - _lock.settings.failedAttempts} intentos antes de una espera.';
      }
    });
  }

  void _press(String digit) {
    if (_pin.length >= 8 || _checking) return;
    setState(() => _pin += digit);
  }

  /// "Olvidé mi PIN": la contraseña de la cuenta quita el candado. Va en la
  /// misma pantalla porque el candado está por encima de cualquier diálogo.
  Future<void> _checkAccountPassword() async {
    final email = Supabase.instance.client.auth.currentUser?.email;
    final password = _accountCtrl.text;
    if (email == null || password.isEmpty || _checking) return;
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      if (_needCode) {
        // Segundo paso: el código de la app de autenticación.
        await TwoFactorService.instance.verifyActive(password);
      } else {
        await Supabase.instance.client.auth.signInWithPassword(email: email, password: password);
        if (TwoFactorService.instance.needsCode) {
          if (mounted) setState(() => _needCode = true);
          return;
        }
      }
      // Iniciar sesión otra vez crea una sesión nueva: se une a este dispositivo.
      try {
        await DeviceService.instance.ensureRegistered();
      } catch (_) {}
      await _lock.resetAfterAccountCheck();
    } catch (_) {
      if (mounted) {
        setState(() => _error = _needCode ? 'Código incorrecto.' : 'La contraseña de la cuenta no es correcta.');
      }
    } finally {
      _accountCtrl.clear();
      if (mounted) setState(() => _checking = false);
    }
  }

  // El candado se dibuja siempre con el tema base de Nudge y opaco, aunque
  // arriba quede el tema de un contacto (Nudge Space).
  @override
  Widget build(BuildContext context) => SecureTheme(child: Builder(builder: _buildLocked));

  Widget _buildLocked(BuildContext context) {
    final theme = Theme.of(context);
    final wait = _lock.waitBeforeNextTry;
    final waiting = wait > Duration.zero;
    final isPin = _lock.settings.kind == LockKind.pin;

    return Material(
      color: theme.scaffoldBackgroundColor.withAlpha(255),
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.lock_rounded, size: 48, color: Theme.of(context).colorScheme.primary),
                  const SizedBox(height: 12),
                  Text(
                    'Nudge está bloqueado',
                    style: TextStyle(fontFamily: NudgeTheme.mono, fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 24),
                  if (_forgotMode) ...[
                    const Text(
                      'Escribe la contraseña de tu cuenta de Nudge para quitar el candado. Luego podrás elegir uno nuevo en Seguridad.',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      key: ValueKey(_needCode),
                      controller: _accountCtrl,
                      obscureText: !_needCode,
                      autofocus: true,
                      enabled: !_checking,
                      keyboardType: _needCode ? TextInputType.number : TextInputType.visiblePassword,
                      decoration: InputDecoration(
                        labelText: _needCode ? 'Código de tu app de autenticación' : 'Contraseña de la cuenta',
                      ),
                      onSubmitted: (_) => _checkAccountPassword(),
                    ),
                    const SizedBox(height: 12),
                    FilledButton(onPressed: _checkAccountPassword, child: const Text('Comprobar')),
                  ] else if (waiting)
                    Text(
                      'Demasiados intentos. Espera ${_format(wait)}.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Theme.of(context).colorScheme.error),
                    )
                  else if (isPin) ...[
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: List.generate(
                        _pin.length < 4 ? 4 : _pin.length,
                        (i) => Container(
                          margin: const EdgeInsets.all(6),
                          width: 14,
                          height: 14,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: i < _pin.length ? theme.colorScheme.primary : Colors.transparent,
                            border: Border.all(color: theme.colorScheme.primary),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    _Keypad(
                      onDigit: _press,
                      onDelete: () => setState(() => _pin = _pin.isEmpty ? '' : _pin.substring(0, _pin.length - 1)),
                      onOk: () => _submit(_pin),
                    ),
                  ] else
                    TextField(
                      controller: _passCtrl,
                      obscureText: true,
                      autofocus: true,
                      enabled: !_checking,
                      decoration: const InputDecoration(labelText: 'Contraseña de Nudge'),
                      onSubmitted: _submit,
                    ),
                  if (_checking) const Padding(padding: EdgeInsets.all(12), child: CircularProgressIndicator()),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        _error!,
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Theme.of(context).colorScheme.error),
                      ),
                    ),
                  const SizedBox(height: 16),
                  if (!isPin && !waiting && !_forgotMode)
                    FilledButton(onPressed: () => _submit(_passCtrl.text), child: const Text('Desbloquear')),
                  if (_lock.settings.biometrics && !waiting && !_forgotMode)
                    TextButton.icon(
                      onPressed: _tryBiometrics,
                      icon: const Icon(Icons.fingerprint),
                      label: const Text('Usar huella o rostro'),
                    ),
                  // Tras la contraseña la sesión ya cambió: hay que terminar con el código.
                  if (!_needCode)
                    TextButton(
                      onPressed: () => setState(() {
                        _forgotMode = !_forgotMode;
                        _error = null;
                      }),
                      child: Text(
                        _forgotMode ? 'Volver' : (isPin ? '¿Olvidaste tu PIN?' : '¿Olvidaste tu contraseña?'),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  static String _format(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    return m > 0 ? '$m min ${s.toString().padLeft(2, '0')} s' : '${d.inSeconds} s';
  }
}

class _Keypad extends StatelessWidget {
  final void Function(String) onDigit;
  final VoidCallback onDelete;
  final VoidCallback onOk;
  const _Keypad({required this.onDigit, required this.onDelete, required this.onOk});

  @override
  Widget build(BuildContext context) {
    Widget key(Widget child, VoidCallback onTap) => Padding(
      padding: const EdgeInsets.all(6),
      child: SizedBox(
        width: 72,
        height: 60,
        child: OutlinedButton(
          style: OutlinedButton.styleFrom(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
          onPressed: onTap,
          child: child,
        ),
      ),
    );
    Widget digit(String d) => key(Text(d, style: const TextStyle(fontSize: 22)), () => onDigit(d));
    return Column(
      children: [
        for (final row in const [
          ['1', '2', '3'],
          ['4', '5', '6'],
          ['7', '8', '9'],
        ])
          Row(mainAxisAlignment: MainAxisAlignment.center, children: row.map(digit).toList()),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            key(const Icon(Icons.backspace_outlined), onDelete),
            digit('0'),
            key(const Icon(Icons.check_rounded), onOk),
          ],
        ),
      ],
    );
  }
}

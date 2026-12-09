import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/theme.dart';

/// "¿Olvidaste tu contraseña?" con un código que llega al correo. Sin enlaces:
/// la app no necesita abrir páginas web ni recibir deep links.
///
/// Requiere que la plantilla "Reset Password" de Supabase incluya {{ .Token }}.
/// Devuelve (correo, contraseña nueva) para que el login entre con ellas.
class ResetPasswordScreen extends StatefulWidget {
  const ResetPasswordScreen({super.key, this.email = ''});
  final String email;

  @override
  State<ResetPasswordScreen> createState() => _ResetPasswordScreenState();
}

class _ResetPasswordScreenState extends State<ResetPasswordScreen> {
  late final _emailCtrl = TextEditingController(text: widget.email);
  final _codeCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  final _pass2Ctrl = TextEditingController();
  bool _codeSent = false;
  bool _loading = false;
  String? _error;

  GoTrueClient get _auth => Supabase.instance.client.auth;

  @override
  void dispose() {
    _emailCtrl.dispose();
    _codeCtrl.dispose();
    _passCtrl.dispose();
    _pass2Ctrl.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() step) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await step();
    } on AuthException catch (e) {
      setState(() => _error = _friendly(e));
    } catch (e) {
      setState(() => _error = 'No se pudo completar: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  static String _friendly(AuthException e) {
    final m = e.message.toLowerCase();
    if (m.contains('expired') || m.contains('invalid')) return 'El código no es válido o ya venció. Pide otro.';
    if (m.contains('rate') || e.statusCode == '429') return 'Demasiados intentos. Espera unos minutos y vuelve a pedir el código.';
    if (m.contains('same') || m.contains('different')) return 'La contraseña nueva debe ser distinta de la anterior.';
    if (m.contains('weak') || m.contains('characters')) return 'La contraseña es muy débil. Usa una más larga.';
    return e.message;
  }

  Future<void> _sendCode() => _run(() async {
        final email = _emailCtrl.text.trim();
        if (!email.contains('@')) throw const AuthException('Escribe tu correo.');
        await _auth.resetPasswordForEmail(email);
        setState(() => _codeSent = true);
      });

  Future<void> _changePassword() => _run(() async {
        final email = _emailCtrl.text.trim();
        final code = _codeCtrl.text.replaceAll(RegExp(r'\s'), '');
        final pass = _passCtrl.text;
        if (code.length < 6) throw const AuthException('Escribe el código de 6 dígitos del correo.');
        if (pass.length < 8) throw const AuthException('La contraseña nueva debe tener al menos 8 caracteres.');
        if (pass != _pass2Ctrl.text) throw const AuthException('Las contraseñas no coinciden.');

        await _auth.verifyOTP(email: email, token: code, type: OtpType.recovery);
        await _auth.updateUser(UserAttributes(password: pass));
        if (mounted) Navigator.pop(context, (email, pass));
      });

  @override
  Widget build(BuildContext context) {
    final error = _error;
    return Scaffold(
      appBar: AppBar(title: const Text('Recuperar contraseña')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Text(
            _codeSent
                ? 'Te mandamos un código a ${_emailCtrl.text.trim()}. Revisa también la carpeta de spam. Vence en una hora.'
                : 'Escribe el correo de tu cuenta y te mandaremos un código de 6 dígitos.',
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _emailCtrl,
            enabled: !_codeSent,
            keyboardType: TextInputType.emailAddress,
            autofillHints: const [AutofillHints.email],
            decoration: const InputDecoration(labelText: 'Correo'),
          ),
          if (_codeSent) ...[
            const SizedBox(height: 12),
            TextField(
              controller: _codeCtrl,
              keyboardType: TextInputType.number,
              autofillHints: const [AutofillHints.oneTimeCode],
              maxLength: 10,
              style: TextStyle(fontFamily: NudgeTheme.mono, fontSize: 20, letterSpacing: 6),
              decoration: const InputDecoration(labelText: 'Código', counterText: ''),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _passCtrl,
              obscureText: true,
              autofillHints: const [AutofillHints.newPassword],
              decoration: const InputDecoration(labelText: 'Contraseña nueva (8 o más caracteres)'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _pass2Ctrl,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Repite la contraseña nueva'),
            ),
          ],
          if (error != null) ...[
            const SizedBox(height: 14),
            Text(error, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
          const SizedBox(height: 22),
          FilledButton(
            onPressed: _loading ? null : (_codeSent ? _changePassword : _sendCode),
            child: Text(_loading
                ? 'Un momento…'
                : _codeSent
                    ? 'Cambiar contraseña y entrar'
                    : 'Mandarme el código'),
          ),
          if (_codeSent)
            TextButton(
              onPressed: _loading ? null : _sendCode,
              child: const Text('No me llegó, mandar otro'),
            ),
        ],
      ),
    );
  }
}

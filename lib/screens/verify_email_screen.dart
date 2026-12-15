import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/theme.dart';

/// Confirmar el correo con el código de 6 dígitos que manda Supabase al
/// registrarse. Sin enlaces, igual que la recuperación de contraseña.
///
/// Requiere "Confirm email" activado y que la plantilla "Confirm sign up"
/// incluya {{ .Token }}. Devuelve true cuando el correo quedó confirmado
/// (y la sesión abierta).
class VerifyEmailScreen extends StatefulWidget {
  const VerifyEmailScreen({super.key, required this.email, this.sendOnOpen = false});
  final String email;

  /// true cuando se llega desde el inicio de sesión: el código del registro
  /// pudo vencer, así que se manda uno nuevo al abrir.
  final bool sendOnOpen;

  @override
  State<VerifyEmailScreen> createState() => _VerifyEmailScreenState();
}

class _VerifyEmailScreenState extends State<VerifyEmailScreen> {
  final _codeCtrl = TextEditingController();
  bool _loading = false;
  String? _error;
  String? _info;

  GoTrueClient get _auth => Supabase.instance.client.auth;

  @override
  void initState() {
    super.initState();
    if (widget.sendOnOpen) WidgetsBinding.instance.addPostFrameCallback((_) => _resend());
  }

  @override
  void dispose() {
    _codeCtrl.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() step) async {
    setState(() {
      _loading = true;
      _error = null;
      _info = null;
    });
    try {
      await step();
    } on AuthException catch (e) {
      if (mounted) setState(() => _error = _friendly(e));
    } catch (e) {
      if (mounted) setState(() => _error = 'No se pudo completar: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  static String _friendly(AuthException e) {
    final m = e.message.toLowerCase();
    if (m.contains('expired') || m.contains('invalid')) return 'El código no es válido o ya venció. Pide otro.';
    if (m.contains('rate') || e.statusCode == '429') {
      return 'Demasiados intentos. Espera un minuto y vuelve a pedir el código.';
    }
    return e.message;
  }

  Future<void> _verify() => _run(() async {
        final code = _codeCtrl.text.replaceAll(RegExp(r'\s'), '');
        if (code.length < 6) throw const AuthException('Escribe el código de 6 dígitos del correo.');
        final res = await _auth.verifyOTP(email: widget.email, token: code, type: OtpType.signup);
        if (res.session == null) throw const AuthException('No se pudo confirmar el correo. Pide otro código.');
        if (mounted) Navigator.pop(context, true);
      });

  Future<void> _resend() => _run(() async {
        await _auth.resend(type: OtpType.signup, email: widget.email);
        if (mounted) setState(() => _info = 'Te mandamos un código nuevo.');
      });

  @override
  Widget build(BuildContext context) {
    final error = _error;
    final info = _info;
    return Scaffold(
      appBar: AppBar(title: const Text('Confirma tu correo')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Text(
            'Te mandamos un código de 6 dígitos a ${widget.email}. Escríbelo aquí para terminar de '
            'crear tu cuenta. Revisa también la carpeta de spam.',
          ),
          const SizedBox(height: 6),
          const Text(
            'Si el correo está mal escrito, vuelve atrás y crea la cuenta otra vez con el correo correcto.',
            style: TextStyle(fontSize: 12, color: Color(0xFF8A8D96)),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _codeCtrl,
            autofocus: true,
            keyboardType: TextInputType.number,
            autofillHints: const [AutofillHints.oneTimeCode],
            maxLength: 10,
            style: TextStyle(fontFamily: NudgeTheme.mono, fontSize: 20, letterSpacing: 6),
            decoration: const InputDecoration(labelText: 'Código', counterText: ''),
            onSubmitted: (_) => _loading ? null : _verify(),
          ),
          if (error != null) ...[
            const SizedBox(height: 14),
            Text(error, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
          if (info != null) ...[
            const SizedBox(height: 14),
            Text(info),
          ],
          const SizedBox(height: 22),
          FilledButton(
            onPressed: _loading ? null : _verify,
            child: Text(_loading ? 'Un momento…' : 'Confirmar y entrar'),
          ),
          TextButton(
            onPressed: _loading ? null : _resend,
            child: const Text('No me llegó, mandar otro'),
          ),
        ],
      ),
    );
  }
}

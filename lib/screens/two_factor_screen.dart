import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/theme.dart';
import '../services/two_factor_service.dart';

/// Pide el código de la app de autenticación después de la contraseña.
/// Devuelve `true` (con `Navigator.pop`) si se verificó.
class TwoFactorScreen extends StatefulWidget {
  const TwoFactorScreen({super.key, this.onVerified, this.onSignOut});

  /// Si se dan, la pantalla no hace `pop`: es la portada de la app.
  final VoidCallback? onVerified;
  final VoidCallback? onSignOut;

  @override
  State<TwoFactorScreen> createState() => _TwoFactorScreenState();
}

class _TwoFactorScreenState extends State<TwoFactorScreen> {
  final _codeCtrl = TextEditingController();
  bool _checking = false;
  String? _error;

  @override
  void dispose() {
    _codeCtrl.dispose();
    super.dispose();
  }

  Future<void> _verify() async {
    final code = _codeCtrl.text.trim();
    if (code.length != 6 || _checking) return;
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      await TwoFactorService.instance.verifyActive(code);
      if (!mounted) return;
      if (widget.onVerified != null) {
        widget.onVerified!();
      } else {
        Navigator.of(context).pop(true);
      }
    } on AuthException catch (e) {
      setState(() => _error = e.code == 'mfa_verification_failed' || e.statusCode == '422'
          ? 'Código incorrecto o vencido. Usa el que se ve ahora en tu app.'
          : e.message);
    } catch (e) {
      setState(() => _error = 'No se pudo comprobar: $e');
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _cancel() async {
    await Supabase.instance.client.auth.signOut();
    if (!mounted) return;
    if (widget.onSignOut != null) {
      widget.onSignOut!();
    } else {
      Navigator.of(context).pop(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _cancel();
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Verificación en dos pasos'), automaticallyImplyLeading: false),
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.verified_user_rounded, size: 48, color: Theme.of(context).colorScheme.primary),
                  const SizedBox(height: 16),
                  const Text(
                    'Escribe el código de 6 dígitos de tu app de autenticación (Aegis, Google Authenticator…).',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _codeCtrl,
                    autofocus: true,
                    keyboardType: TextInputType.number,
                    maxLength: 6,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontFamily: NudgeTheme.mono, fontSize: 24, letterSpacing: 8),
                    decoration: const InputDecoration(counterText: '', hintText: '000000'),
                    onChanged: (v) {
                      if (v.length == 6) _verify();
                    },
                    onSubmitted: (_) => _verify(),
                  ),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                    ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: _checking ? null : _verify,
                    child: _checking
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Text('Entrar'),
                  ),
                  TextButton(onPressed: _cancel, child: const Text('Cancelar y cerrar sesión')),
                  const SizedBox(height: 8),
                  Text(
                    '¿Perdiste la app de autenticación? Agrega de nuevo la clave de respaldo que guardaste al activarla.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

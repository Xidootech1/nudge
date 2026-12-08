import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../core/theme.dart';
import '../services/crypto_service.dart';
import 'contacts_screen.dart';

class LoginScreen extends StatefulWidget {
  final VoidCallback onToggleTheme;
  const LoginScreen({super.key, required this.onToggleTheme});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _supabase = Supabase.instance.client;
  final _crypto = CryptoService();

  final _emailCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  final _usernameCtrl = TextEditingController();
  final _displayNameCtrl = TextEditingController();

  bool _isRegister = false;
  bool _loading = false;
  NudgeStatus _initialStatus = NudgeStatus.available;

  @override
  void dispose() {
    _emailCtrl.dispose();
    _passCtrl.dispose();
    _usernameCtrl.dispose();
    _displayNameCtrl.dispose();
    super.dispose();
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _submit() async {
    final email = _emailCtrl.text.trim();
    final password = _passCtrl.text;

    if (email.isEmpty || password.length < 6) {
      _snack('Ingresa un correo válido y una contraseña de al menos 6 caracteres.');
      return;
    }

    setState(() => _loading = true);
    try {
      final publicKey = await _crypto.getOrCreatePublicKey();

      if (_isRegister) {
        final rawUser = _usernameCtrl.text.trim().toLowerCase().replaceAll('@', '');
        final displayName = _displayNameCtrl.text.trim();
        if (rawUser.length < 3) {
          throw Exception('El @usuario debe tener al menos 3 caracteres.');
        }

        final res = await _supabase.auth.signUp(
          email: email,
          password: password,
        );
        final user = res.user;
        if (user == null) {
          throw Exception('No se pudo crear la cuenta.');
        }

        await _supabase.from('profiles').upsert({
          'id': user.id,
          'username': rawUser,
          'display_name': displayName.isEmpty ? rawUser : displayName,
          'status': _initialStatus.dbValue,
          'public_key': publicKey,
          'updated_at': DateTime.now().toIso8601String(),
        });
      } else {
        final res = await _supabase.auth.signInWithPassword(
          email: email,
          password: password,
        );
        final user = res.user;
        if (user != null) {
          await _supabase.from('profiles').update({
            'public_key': publicKey,
            'status': _initialStatus.dbValue,
            'updated_at': DateTime.now().toIso8601String(),
          }).eq('id', user.id);
        }
      }

      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => ContactsScreen(onToggleTheme: widget.onToggleTheme),
        ),
      );
    } catch (e) {
      _snack(e.toString().replaceAll('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        actions: [
          IconButton(
            onPressed: widget.onToggleTheme,
            icon: const Icon(Icons.brightness_6_outlined),
          ),
        ],
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'NUDGE // E2EE',
                  style: GoogleFonts.ibmPlexMono(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: NudgeTheme.accent,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  _isRegister ? 'Crear identidad cifrada' : 'Iniciar sesión en Nudge',
                  style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 22),
                if (_isRegister) ...[
                  TextField(
                    controller: _usernameCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Usuario único',
                      prefixText: '@',
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _displayNameCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Nombre visible',
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                TextField(
                  controller: _emailCtrl,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(labelText: 'Correo electrónico'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _passCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: 'Contraseña'),
                ),
                const SizedBox(height: 16),
                Text(
                  'ESTADO INICIAL',
                  style: GoogleFonts.ibmPlexMono(
                    fontSize: 11,
                    color: const Color(0xFF8A8D96),
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: NudgeStatus.values.map((st) {
                    final selected = _initialStatus == st;
                    return ChoiceChip(
                      selected: selected,
                      onSelected: (_) => setState(() => _initialStatus = st),
                      avatar: CircleAvatar(backgroundColor: st.color, radius: 5),
                      label: Text(st.label),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 22),
                FilledButton(
                  onPressed: _loading ? null : _submit,
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 15),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  child: _loading
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(_isRegister ? 'Crear cuenta y llaves' : 'Entrar'),
                ),
                const SizedBox(height: 12),
                TextButton(
                  onPressed: _loading
                      ? null
                      : () => setState(() => _isRegister = !_isRegister),
                  child: Text(
                    _isRegister
                        ? '¿Ya tienes cuenta? Inicia sesión'
                        : '¿Primera vez? Crea tu cuenta',
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

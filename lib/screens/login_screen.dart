import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../core/theme.dart';
import '../services/chat_service.dart';
import '../services/local_db_service.dart';
import '../services/tor_connection.dart';
import 'connection_screen.dart';
import 'contacts_screen.dart';
import 'reset_password_screen.dart';
import '../services/two_factor_service.dart';
import '../services/device_service.dart';
import '../services/signal/signal_service.dart' show SignalService;
import 'two_factor_screen.dart';
import 'verify_email_screen.dart';

class LoginScreen extends StatefulWidget {
  final VoidCallback onToggleTheme;
  const LoginScreen({super.key, required this.onToggleTheme});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _emailCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  final _usernameCtrl = TextEditingController();
  final _displayNameCtrl = TextEditingController();

  bool _isSignUp = false;
  bool _loading = false;
  NudgeStatus _selectedStatus = NudgeStatus.available;

  @override
  void dispose() {
    _emailCtrl.dispose();
    _passCtrl.dispose();
    _usernameCtrl.dispose();
    _displayNameCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final email = _emailCtrl.text.trim();
    final password = _passCtrl.text;

    if (email.isEmpty || password.length < 6) {
      _showMsg('Ingresa un correo válido y contraseña de al menos 6 caracteres.');
      return;
    }

    final username = ChatService.cleanUsername(_usernameCtrl.text);
    if (_isSignUp) {
      final invalid = ChatService.validateUsername(username);
      if (invalid != null) {
        _showMsg(invalid);
        return;
      }
    }

    setState(() => _loading = true);
    final supabase = Supabase.instance.client;

    try {
      if (_isSignUp) {
        // Antes de crear la cuenta, para no dejarla sin perfil.
        final taken = await supabase
            .from('profiles')
            .select('id')
            .eq('username', username)
            .maybeSingle();
        if (taken != null) {
          _showMsg('@$username ya está en uso.');
          return;
        }

        final res = await supabase.auth.signUp(email: email, password: password);
        if (res.user == null) throw Exception('No se pudo crear la cuenta.');
        if (res.session == null) {
          // Hay que confirmar el correo con el código. Si se sale sin hacerlo,
          // el perfil se crea al entrar por primera vez, con este @usuario.
          await ChatService.instance.rememberPendingUsername(username);
          if (!mounted) return;
          final verified = await Navigator.of(context).push<bool>(
            MaterialPageRoute(builder: (_) => VerifyEmailScreen(email: email), fullscreenDialog: true),
          );
          if (verified != true) {
            _showMsg('Tu cuenta está creada, pero falta confirmar el correo. Al iniciar sesión te pediremos el código.');
            return;
          }
        }

        await DeviceService.instance.ensureRegistered();
        await ChatService.instance.createMyProfile(
          username: username,
          displayName: _displayNameCtrl.text,
          status: _selectedStatus,
        );
      } else {
        final AuthResponse res;
        try {
          res = await supabase.auth.signInWithPassword(email: email, password: password);
        } on AuthException catch (e) {
          if (e.code != 'email_not_confirmed') rethrow;
          // Se creó la cuenta pero no se confirmó el correo: código nuevo y se reintenta.
          if (!mounted) return;
          final verified = await Navigator.of(context).push<bool>(
            MaterialPageRoute(
              builder: (_) => VerifyEmailScreen(email: email, sendOnOpen: true),
              fullscreenDialog: true,
            ),
          );
          if (verified != true) return;
          if (mounted) setState(() => _loading = false);
          await _submit();
          return;
        }
        if (res.user == null) throw Exception('Credenciales inválidas.');

        // Con verificación en dos pasos, nada se abre sin el código.
        if (TwoFactorService.instance.needsCode) {
          if (!mounted) return;
          final ok = await Navigator.of(context).push<bool>(
            MaterialPageRoute(builder: (_) => const TwoFactorScreen(), fullscreenDialog: true),
          );
          if (ok != true) return;
        }

        // Antes de leer nada: el servidor solo responde a dispositivos registrados.
        try {
          await DeviceService.instance.ensureRegistered();
        } on DeviceRemovedException {
          // Este teléfono fue cerrado antes desde otro: entra como nuevo.
          await DeviceService.instance.forget(res.user!.id);
          await SignalService.instance.reset();
          await LocalDbService.instance.wipeLocalVault();
          await DeviceService.instance.ensureRegistered();
        }

        await supabase.from('profiles').update({
          'status': _selectedStatus.dbValue,
          'updated_at': utcStamp(DateTime.now()),
        }).eq('id', res.user!.id);
      }

      // 2. Inicializar bóveda SQLite cifrada local
      await LocalDbService.instance.database;

      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => ContactsScreen(onToggleTheme: widget.onToggleTheme),
        ),
      );
    } on AuthException catch (e) {
      _showMsg(e.message);
    } catch (e) {
      _showMsg('Error: $e');
      if (mounted) suggestProtectedMode(context, e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _forgotPassword() async {
    final result = await Navigator.of(context).push<(String, String)>(
      MaterialPageRoute(builder: (_) => ResetPasswordScreen(email: _emailCtrl.text.trim())),
    );
    if (result == null || !mounted) return;
    // La contraseña ya cambió: se entra como siempre, con los mismos pasos.
    _emailCtrl.text = result.$1;
    _passCtrl.text = result.$2;
    setState(() => _isSignUp = false);
    await _submit();
  }

  void _showMsg(String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final statusColor = _selectedStatus.color;

    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'NUDGE // E2EE',
                    style: TextStyle(fontFamily: NudgeTheme.mono, 
                      fontSize: 12,
                      letterSpacing: 1.5,
                      color: const Color(0xFF8A8D96),
                    ),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        onPressed: () => ConnectionScreen.open(context),
                        icon: Icon(TorConnection.instance.isActive ? Icons.vpn_lock : Icons.public),
                        tooltip: 'Conexión',
                      ),
                      IconButton(
                        onPressed: widget.onToggleTheme,
                        icon: Icon(isDark ? Icons.light_mode : Icons.dark_mode),
                        tooltip: 'Cambiar tema',
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // Avatar cuadrado con marco táctil reactivo al estado
              Center(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 220),
                  width: 88,
                  height: 88,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(22),
                    color: isDark ? const Color(0xFF16181D) : Colors.white,
                    border: Border.all(color: statusColor, width: 3),
                    boxShadow: [
                      BoxShadow(
                        color: statusColor.withValues(alpha: 0.30),
                        blurRadius: 20,
                        spreadRadius: 1,
                      ),
                    ],
                  ),
                  child: Icon(
                    Icons.bolt_rounded,
                    size: 42,
                    color: statusColor,
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                _isSignUp ? 'Crear identidad en Nudge' : 'Iniciar sesión en Nudge',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              Text(
                'Estado inicial: ${_selectedStatus.label}',
                textAlign: TextAlign.center,
                style: TextStyle(fontFamily: NudgeTheme.mono, 
                  fontSize: 12,
                  color: statusColor,
                ),
              ),
              const SizedBox(height: 18),

              // Selector de estado inicial estilo MSN
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: NudgeStatus.values.map((st) {
                  final selected = st == _selectedStatus;
                  return ChoiceChip(
                    selected: selected,
                    onSelected: (_) => setState(() => _selectedStatus = st),
                    avatar: Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: st.color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    label: Text(st.label, style: const TextStyle(fontSize: 12)),
                  );
                }).toList(),
              ),
              const SizedBox(height: 24),

              if (_isSignUp) ...[
                TextField(
                  controller: _usernameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Usuario (único, sin espacios)',
                    prefixText: '@',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _displayNameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Nombre visible (Nick)',
                  ),
                ),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: _emailCtrl,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: 'Correo'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _passCtrl,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Contraseña'),
              ),
              if (!_isSignUp)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: _loading ? null : _forgotPassword,
                    child: const Text('¿Olvidaste tu contraseña?'),
                  ),
                ),
              const SizedBox(height: 22),

              FilledButton(
                onPressed: _loading ? null : _submit,
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                child: _loading
                    ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(
                        _isSignUp ? 'Crear cuenta cifrada' : 'Entrar',
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
              ),
              const SizedBox(height: 12),
              TextButton(
                onPressed: _loading
                    ? null
                    : () => setState(() => _isSignUp = !_isSignUp),
                child: Text(
                  _isSignUp
                      ? '¿Ya tienes cuenta? Inicia sesión'
                      : '¿Primera vez? Crea tu cuenta',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
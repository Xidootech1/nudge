import 'package:supabase_flutter/supabase_flutter.dart';

/// Verificación en dos pasos con una app de autenticación (TOTP), usando el
/// MFA de Supabase. El servidor exige el segundo paso (aal2) en todas las
/// tablas a quien lo tenga activado (ver 20261211_two_factor.sql), así que
/// saltarse esta pantalla no da acceso a nada.
class TwoFactorService {
  TwoFactorService._();
  static final TwoFactorService instance = TwoFactorService._();

  GoTrueMFAApi get _mfa => Supabase.instance.client.auth.mfa;

  /// La sesión tiene contraseña pero le falta el código.
  bool get needsCode {
    final auth = Supabase.instance.client.auth;
    if (auth.currentSession == null) return false;
    final level = _mfa.getAuthenticatorAssuranceLevel();
    return level.nextLevel == AuthenticatorAssuranceLevels.aal2 &&
        level.currentLevel != AuthenticatorAssuranceLevels.aal2;
  }

  Future<Factor?> activeFactor() async {
    final factors = await _mfa.listFactors();
    return factors.totp.isEmpty ? null : factors.totp.first;
  }

  /// Empieza a activar 2FA: devuelve la clave para la app de autenticación.
  Future<AuthMFAEnrollResponse> startEnroll() async {
    // Un intento anterior sin terminar impide crear otro.
    final factors = await _mfa.listFactors();
    for (final f in factors.all) {
      if (f.status != FactorStatus.verified) await _mfa.unenroll(f.id);
    }
    return _mfa.enroll(factorType: FactorType.totp, issuer: 'Nudge', friendlyName: 'Nudge');
  }

  /// Comprueba un código de 6 dígitos (al activar o al iniciar sesión).
  Future<void> verify(String factorId, String code) =>
      _mfa.challengeAndVerify(factorId: factorId, code: code.replaceAll(' ', ''));

  /// Comprueba el código del factor activo (pantalla de inicio de sesión).
  Future<void> verifyActive(String code) async {
    final factors = Supabase.instance.client.auth.currentUser?.factors ?? const [];
    final factor = factors.where((f) => f.status == FactorStatus.verified && f.factorType == FactorType.totp);
    if (factor.isEmpty) throw const AuthException('No hay verificación en dos pasos activa.');
    await verify(factor.first.id, code);
  }

  /// Desactiva 2FA tras pedir un código actual.
  Future<void> disable(String code) async {
    final factor = await activeFactor();
    if (factor == null) return;
    await verify(factor.id, code);
    await _mfa.unenroll(factor.id);
    await Supabase.instance.client.auth.refreshSession();
  }
}

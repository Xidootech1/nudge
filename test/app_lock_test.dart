import 'package:flutter_test/flutter_test.dart';
import 'package:nudge/services/app_lock_service.dart';

void main() {
  test('PIN: solo de 4 a 8 números', () {
    expect(AppLockService.validateSecret(LockKind.pin, '123'), isNotNull);
    expect(AppLockService.validateSecret(LockKind.pin, '12a4'), isNotNull);
    expect(AppLockService.validateSecret(LockKind.pin, '123456789'), isNotNull);
    expect(AppLockService.validateSecret(LockKind.pin, '1234'), isNull);
    expect(AppLockService.validateSecret(LockKind.password, 'abc12'), isNotNull);
    expect(AppLockService.validateSecret(LockKind.password, 'abc123'), isNull);
  });

  test('Ajustes: ida y vuelta por JSON y valores por defecto', () {
    const s = LockSettings(
      enabled: true,
      kind: LockKind.password,
      biometrics: true,
      lockAfterSeconds: 0,
      hidePreviews: true,
      failedAttempts: 3,
      lockedUntilMs: 42,
    );
    final back = LockSettings.fromJson(s.toJson());
    expect(back.toJson(), s.toJson());
    final empty = LockSettings.fromJson({});
    expect(empty.enabled, isFalse);
    expect(empty.lockAfterSeconds, 60);
  });
}

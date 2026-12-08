# Nudge — Contexto del Proyecto

## Resumen y Arquitectura
- **App:** Nudge (mensajería E2EE minimalista táctil para Android).
- **Stack:** Flutter (SDK ~3.47.0-pre) + Supabase (Auth, PostgreSQL con RLS, Realtime, Storage privado `encrypted-drawings`, Edge Function `delete-account`).
- **Criptografía (E2EE):** Intercambio de llaves `X25519` + cifrado simétrico `ChaCha20-Poly1305` (`package:cryptography`). Llave privada almacenada en `flutter_secure_storage`.
- **Almacenamiento local:** Bóveda SQLite cifrada con `sqflite_sqlcipher` (`nudge_vault.db`, versión 2 con columna `is_read`).
- **Retención cero en servidor:** El buzón `pending_messages` y el bucket `encrypted-drawings` eliminan cada sobre/archivo inmediatamente después de que el destinatario lo descarga y descifra.

## Estructura de Archivos (`lib/` y `android/`)
- `lib/main.dart`: Inicialización de Supabase (`--dart-define=SUPABASE_URL` y `SUPABASE_ANON_KEY`), `NotificationService`, y `WidgetsBindingObserver` para reconectar Realtime y sincronizar pendientes al volver de segundo plano.
- `lib/core/theme.dart`: Tema claro/oscuro ("Tactile Minimalism") y enum `NudgeStatus` (Disponible, En lo mío, Solo urgencias, Invisible).
- `lib/screens/login_screen.dart`: Registro/inicio de sesión con generación automática de par de llaves X25519.
- `lib/screens/contacts_screen.dart`: Perfil propio, cambio de estado/subnick, solicitudes por `@usuario`, contador de mensajes sin leer en vivo, bloqueo/reporte, exportación/restauración de respaldos `.nudgebackup` y eliminación definitiva de cuenta.
- `lib/screens/chat_screen.dart`: Chat bidireccional, envío/recepción de texto cifrado, lienzo de dibujo libre con recorte automático a PNG transparente, Nudge con vibración/sacudida y cooldown de 5s.
- `lib/services/crypto_service.dart`: Derivación de llave compartida X25519 y cifrado/descifrado de texto y bytes.
- `lib/services/local_db_service.dart`: Bóveda SQLCipher (`messages`, conteo de no leídos `getUnreadList`, `markChatAsRead`).
- `lib/services/chat_service.dart`: Suscripción Realtime a `pending_messages`, respaldo de sincronización cada 4s en primer plano, descarga/borrado de sobres y gestión de contactos/bloqueos/reportes.
- `lib/services/notification_service.dart`: Notificaciones locales (`flutter_local_notifications`) cuando llegan mensajes fuera del chat activo o con la app minimizada.
- `lib/services/backup_service.dart`: Exportación e importación de archivos `.nudgebackup` cifrados con PBKDF2 (100,000 iteraciones) + ChaCha20-Poly1305.
- `android/app/build.gradle.kts`: `applicationId = "com.nudge.app.nudge"`, `compileSdk = 37`, `isCoreLibraryDesugaringEnabled = true`.
- `android/app/src/main/AndroidManifest.xml`: Permisos `POST_NOTIFICATIONS` y `VIBRATE`.

## Comando de Compilación y Ejecución
```powershell
flutter run --dart-define=SUPABASE_URL=<SUPABASE_URL> --dart-define=SUPABASE_ANON_KEY=<SUPABASE_ANON_KEY>
```

## Reglas de Código (Evitar Regresiones)
1. En `chat_service.dart`, al insertar en `pending_messages`, NO encadenar `.select().single()` porque las políticas RLS solo permiten `SELECT` al destinatario.
2. En `file_picker` instalado (`^9.0.0`), usar `FilePicker.pickFiles(...)` directamente (devuelve `List<PlatformFile>?`, no existe `.platform`).
3. No guardar credenciales de Supabase hardcodeadas en el código; usar siempre `String.fromEnvironment`.

## Estado Actual y Siguiente Fase
- **Completado:** Fases 1, 2 y 3 (identidad E2EE, bóveda local SQLCipher, contactos, chat en vivo, dibujos PNG transparentes, Nudges, respaldos `.nudgebackup`, notificaciones locales en primer/segundo plano y contadores de no leídos).
- **Siguiente paso (Fase 4):** Implementar notificaciones push con **Firebase Cloud Messaging (FCM)** + Edge Function/Webhook en Supabase para despertar el dispositivo y mostrar alertas cuando la app esté completamente cerrada o suspendida por Android.

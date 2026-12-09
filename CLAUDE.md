# Nudge — Contexto del Proyecto

## Resumen y Arquitectura
- **App:** Nudge (mensajería E2EE minimalista táctil para Android).
- **Stack:** Flutter (SDK en rama `master` ~3.47.0-pre) + Supabase (Auth, PostgreSQL con RLS, Realtime, Storage privado `encrypted-drawings`, Edge Functions `push` y `delete-account`; el código de `delete-account` llega con el PR #7).
- **Criptografía (E2EE):** Protocolo Signal (`package:libsignal`, bindings del libsignal oficial en Rust; licencia AGPL-3.0): X3DH/PQXDH con Kyber + Double Ratchet. Identidad en `flutter_secure_storage`, una por cuenta (`nudge_signal_identity_v1_<uid>`); sesiones y pre-llaves en la bóveda SQLCipher. Supabase solo guarda llaves públicas (`signal_identities`, `signal_one_time_prekeys`, RPC `claim_prekey_bundle`). Archivos: ChaCha20-Poly1305 con llave aleatoria por archivo que viaja dentro del mensaje Signal. El cifrado X25519 anterior se eliminó: los sobres que no son Signal se descartan.
- **Almacenamiento local:** Bóveda SQLite cifrada con `sqflite_sqlcipher`, un archivo y una llave por cuenta (`nudge_vault_<uid>.db`, versión 4: `messages` con `media_remote/key/nonce` para dibujos pendientes, `media` con los PNG, tablas `signal_*` con `pending_identity`; `PRAGMA synchronous = FULL`). Fechas siempre en UTC con `utcStamp()`. `allowBackup=false`: nada viaja a la copia de Android.
- **Retención cero en servidor:** El buzón `pending_messages` y el bucket `encrypted-drawings` borran cada sobre/archivo inmediatamente después de que el destinatario lo descarga y descifra.
- **Un dispositivo por cuenta:** el último que inicia sesión publica su llave; el anterior lo detecta (`AccountMovedException`), deja de leer el buzón y cierra sesión.
- **Push (PR #2):** FCM con aviso vacío `{type:"sync"}`; trigger en `pending_messages` → Edge Function `push`. Firebase se configura con `--dart-define` `FIREBASE_*`. Un solo isolate descifra a la vez (`IsolateNameServer`).

## Estructura de Archivos Actual (`lib/`)
- `lib/main.dart`: Inicialización de Supabase (`--dart-define=SUPABASE_URL` y `SUPABASE_ANON_KEY`), `NotificationService`, y `WidgetsBindingObserver` para reconectar Realtime y sincronizar pendientes al volver de segundo plano.
- `lib/core/theme.dart`: Tema claro/oscuro ("Tactile Minimalism") y enum `NudgeStatus` (Disponible, En lo mío, Solo urgencias, Invisible).
- `lib/screens/login_screen.dart`: Registro/inicio de sesión. Comprueba el @usuario antes de crear la cuenta; si falta el perfil (correo por confirmar), `contacts_screen` lo pide al entrar.
- `lib/screens/reset_password_screen.dart`: "¿Olvidaste tu contraseña?" con código de 6 dígitos (`resetPasswordForEmail` → `verifyOTP(type: recovery)` → `updateUser`). Sin enlaces ni deep links: la plantilla "Reset Password" de Supabase debe mostrar `{{ .Token }}`.
- `lib/screens/contacts_screen.dart`: Perfil propio, cambio de estado/subnick, solicitudes por `@usuario`, bloqueo/reporte, exportación/restauración de respaldos y eliminación definitiva de cuenta.
- `lib/screens/chat_screen.dart`: Chat bidireccional, envío/recepción de texto cifrado, lienzo de dibujo libre con recorte automático a PNG transparente, Nudge con vibración/sacudida y cooldown de 5s.
- `lib/services/photo_service.dart` + `lib/screens/camera_screen.dart`: fotos. Cámara dentro de la app o el selector de fotos del sistema (`FilePicker.pickFiles(type: FileType.image)`, una sola foto, sin permiso de galería); cada foto se decodifica a píxeles y se vuelve a codificar como JPEG (máx. 2048 px) para borrar EXIF/GPS/XMP/miniatura. Viajan como `msg_type = 'drawing'` con `t: 'photo'` dentro del mensaje cifrado (el servidor no distingue foto de dibujo); localmente `msg_type = 'image'`.
- `lib/services/tor_connection.dart` + `android/.../TorBridge.kt` + `lib/screens/tor_boot_screen.dart` + `lib/screens/connection_screen.dart`: modo protegido. Tor dentro de la app (`info.guardianproject:tor-android`) con IPtProxy para Snowflake/obfs4/WebTunnel; canal `nudge/tor`. Modo (`off`, `direct`, `snowflake`, `custom`) y puentes en `nudge_connection.json` (soporte de la app), escrito con `flush` antes de reiniciar: `flutter_secure_storage` escribe en diferido y el reinicio lo perdía. Con Tor activo, `HttpOverrides.global = TorHttpOverrides` manda todo `dart:io` por el SOCKS local (DNS remoto) y Realtime usa `torWebSocket`. Sin FCM en modo protegido. Cambiar de modo reinicia la app.
- `lib/services/crypto_service.dart`: Cifrado de archivos con llave aleatoria (`encryptWithRandomKey`/`decryptWithKey`).
- `lib/services/signal/signal_service.dart`: Publica/rota llaves, abre sesiones, cifra/descifra por contacto (serializado por contacto), número de seguridad y cambio de identidad.
- `lib/services/signal/signal_store.dart`: Implementación persistente de los almacenes de libsignal.
- `supabase/migrations/20261208_signal_protocol.sql`: Tablas y RPC de llaves públicas de Signal. `20261209_audit_fixes.sql`: `signal_are_contacts` solo responde a una de las dos personas (ya incluido en el archivo anterior; no cambia nada en una instalación nueva). `20261209_prekey_block_check.sql`: `claim_prekey_bundle` se niega si hay bloqueo en cualquier dirección.
- `lib/services/push_service.dart` + `supabase/functions/push` + `20261208_push_notifications.sql`: avisos push.
- `lib/services/local_db_service.dart`: Bóveda SQLCipher por cuenta (`messages`, `media`, dibujos pendientes, no leídos, migraciones). Adopta la bóveda única de versiones anteriores para la cuenta que la creó.
- `lib/services/chat_service.dart`: Suscripción Realtime a `pending_messages`, respaldo de sincronización cada 60 s en primer plano (al volver de segundo plano sincroniza de inmediato), descarga/borrado de sobres y gestión de contactos/bloqueos/reportes.
- `lib/services/notification_service.dart`: Notificaciones locales (`flutter_local_notifications`) cuando llegan mensajes fuera del chat activo o con la app minimizada.
- `lib/services/backup_service.dart`: Respaldos `.nudgebackup` v2: clave de recuperación aleatoria de 256 bits (HKDF) o contraseña de 12+ caracteres (Argon2id 19 MiB × 2). Mensajes y dibujos; nunca llaves de Signal. Lee v1 (PBKDF2) por compatibilidad. Se guarda con "Guardar como" (`FilePicker.saveFile`) o se comparte; si la persona cancela, la app avisa que NO se guardó (desinstalar sin respaldo borra los chats). Lleva `owner` (uid) y solo se restaura en esa cuenta (en respaldos viejos el dueño es el `sender_id` de los mensajes propios); al abrir la bóveda se purgan solo los mensajes seguro ajenos (propios con otro `sender_id`, o con `peer_id` = uno mismo); los recibidos no se tocan.

## Configuración Android Importante
- `android/app/build.gradle.kts` usa `applicationId = "com.nudge.app.nudge"`, `compileSdk` 37.2 (`release(37) { minorApiLevel = 2 }`, lo exige tor-android) y `isCoreLibraryDesugaringEnabled = true`.
- `AndroidManifest.xml` declara `INTERNET`, `POST_NOTIFICATIONS`, `VIBRATE` y `CAMERA`, con `allowBackup="false"`.
- Comando de compilación/ejecución:
  `flutter run --dart-define=SUPABASE_URL=<URL> --dart-define=SUPABASE_ANON_KEY=<KEY>`
  Para push, agregar `--dart-define` `FIREBASE_API_KEY`, `FIREBASE_APP_ID`, `FIREBASE_SENDER_ID` y `FIREBASE_PROJECT_ID` (sin ellos la app funciona sin push).

## Reglas de Código (Evitar Regresiones)
1. En `chat_service.dart`, al insertar en `pending_messages`, NO encadenar `.select().single()` porque las políticas RLS solo permiten `SELECT` al destinatario.
2. En `file_picker` instalado, usar `FilePicker.pickFiles(...)` directamente (devuelve `List<PlatformFile>?`, no existe `.platform`).
3. No guardar credenciales de Supabase hardcodeadas en el código; usar siempre `String.fromEnvironment`.
4. Mensajes Signal en `pending_messages`: `ciphertext` = base64 del mensaje, `nonce` = `sig:<tipo>` (2 normal, 3 pre-key). No cambiar ese formato sin migración.
5. Nunca respaldar ni restaurar sesiones o pre-llaves de Signal (reutilizaría llaves). Nunca llamar a `SessionCipher` dos veces a la vez para el mismo contacto: usar `SignalService`.
6. Un descifrado fallido no prueba nada sobre el remitente: se descarta el sobre, no se reinicia la sesión. Una identidad cambiada solo se acepta con confirmación del usuario, y se acepta exactamente la llave guardada en `pending_identity`.
7. Guardar lo descifrado en la bóveda ANTES de cualquier paso que pueda fallar (descargar archivos, notificar): Signal no deja descifrar dos veces.
8. Nada de Google en tiempo de ejecución salvo FCM: tipografías en `assets/fonts`, sin `google_fonts`.
9. Toda imagen que salga del teléfono pasa por `PhotoService.sanitize`. No agregar botón de guardar en la galería ni pedir permiso de galería: solo cámara interna o el selector del sistema.
10. En modo protegido nada sale del teléfono sin Tor: ninguna conexión (Supabase, Firebase, archivos) antes de `TorConnection.connect`, y el manejador push en segundo plano no toca la red. Toda conexión nueva usa `dart:io`/`HttpClient` (para que la cubra `TorHttpOverrides`), nunca un cliente nativo propio.

## Estado Actual y Siguiente Fase
- **Unido en `main`:** protocolo Signal, respaldos v2 y números de seguridad (PR #1); push con FCM (PR #2); arreglos de auditoría (PR #3); fotos sin metadatos y cámara interna (PR #4); modo protegido con Tor (PR #5); recuperar contraseña con código y respaldos a carpeta ligados a su cuenta (PR #6).
- **Abierto:** PR #7 (seguridad y privacidad: candado, mensajes temporales, 2FA, multidispositivo; rompe compatibilidad) y PR #8 (habilidades EGM en `.claude/`).
- **Pendiente:** SMTP propio en Supabase con plantilla Reset Password que muestre `{{ .Token }}`, versionar el esquema base de Supabase en el repo, iOS, más funciones estilo MSN, remitente oculto (sealed sender).

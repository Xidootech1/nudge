# Nudge

Mensajería privada con cifrado de extremo a extremo, inspirada en MSN Messenger.
Flutter + Supabase. El servidor nunca ve el contenido de los mensajes y borra cada
sobre cifrado en cuanto el destinatario lo descarga.

## Características

- Cifrado de extremo a extremo (migrando al protocolo Signal con `libsignal`).
- Historial local en una bóveda SQLite cifrada (SQLCipher).
- Retención cero en el servidor: mensajes y dibujos se eliminan al entregarse.
- Contactos por `@usuario`, estados, subnick, bloqueo y reportes.
- Nudges (zumbidos) con vibración, dibujos a mano alzada y respaldos cifrados `.nudgebackup`.

## Ejecutar

```bash
flutter run --dart-define=SUPABASE_URL=<tu-url> --dart-define=SUPABASE_ANON_KEY=<tu-clave-publica>
```

Usa solo la clave pública (anon / publishable) de Supabase. Nunca subas la clave
secreta, `google-services.json` ni archivos de firma.

## Seguridad

Si encuentras una vulnerabilidad, repórtala en privado abriendo un
[aviso de seguridad](../../security/advisories/new) en este repositorio en lugar de un issue público.

## Licencia

[GNU AGPL v3](LICENSE). Nudge usa `libsignal`, que también es AGPL-3.0.

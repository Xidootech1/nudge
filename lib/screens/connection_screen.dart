import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/theme.dart';
import '../services/push_service.dart';
import '../services/tor_connection.dart';

/// Elegir cómo se conecta Nudge: normal, o protegido por Tor (oculta la IP y
/// pasa bloqueos). Cambiar de modo reinicia la app.
class ConnectionScreen extends StatefulWidget {
  const ConnectionScreen({super.key});

  static Future<void> open(BuildContext context) => Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => const ConnectionScreen()));

  @override
  State<ConnectionScreen> createState() => _ConnectionScreenState();
}

class _ConnectionScreenState extends State<ConnectionScreen> {
  final _tor = TorConnection.instance;
  final _bridgesCtrl = TextEditingController();
  TorMode? _saved;
  TorMode _mode = TorMode.off;
  bool _saving = false;

  static const _options = {
    TorMode.off: (
      'Normal',
      'La más rápida y con avisos aunque la app esté cerrada. Tus mensajes '
          'siguen cifrados, pero Supabase y tu proveedor de internet ven tu IP.',
    ),
    TorMode.snowflake: (
      'Protegido con Snowflake (recomendado)',
      'Pasa por Tor disfrazado de videollamada. Oculta tu IP y funciona en '
          'casi todos los países que bloquean Tor o las VPN.',
    ),
    TorMode.direct: (
      'Protegido con Tor',
      'Oculta tu IP. Más rápido que Snowflake, pero solo donde Tor no está bloqueado.',
    ),
    TorMode.custom: (
      'Protegido con mis puentes',
      'Para bloqueos fuertes: pega puentes obfs4 o WebTunnel que consigas en '
          'bridges.torproject.org, con el bot @GetBridgesBot de Telegram o '
          'escribiendo a bridges@torproject.org.',
    ),
  };

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _bridgesCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final mode = await _tor.mode();
    final bridges = await _tor.customBridges();
    if (!mounted) return;
    setState(() {
      _saved = mode;
      _mode = mode;
      _bridgesCtrl.text = bridges.join('\n');
    });
  }

  Future<void> _saveAndRestart() async {
    final messenger = ScaffoldMessenger.of(context);
    if (_mode == TorMode.custom && TorConnection.parseBridges(_bridgesCtrl.text).isEmpty) {
      messenger.showSnackBar(const SnackBar(content: Text('Pega al menos un puente.')));
      return;
    }
    setState(() => _saving = true);
    // Al pasar a modo protegido se borra el aviso push mientras aún hay
    // conexión normal: después ya no se usará Google.
    if (_saved == TorMode.off && _mode != TorMode.off && _supabaseReady) {
      await PushService.instance.unregister();
    }
    await _tor.save(_mode, bridgesText: _bridgesCtrl.text);
    await _tor.restartApp();
  }

  bool get _supabaseReady {
    try {
      return Supabase.instance.client.auth.currentSession != null;
    } catch (_) {
      return false; // abierto desde la pantalla de conexión, antes de Supabase
    }
  }

  @override
  Widget build(BuildContext context) {
    // Con puentes propios siempre se puede guardar: quizá cambiaron.
    final changed = _saved != null && (_mode != _saved || _mode == TorMode.custom);
    return Scaffold(
      appBar: AppBar(title: const Text('Conexión')),
      body: _saved == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text(
                  _tor.isActive ? 'AHORA: PROTEGIDO POR TOR' : 'AHORA: CONEXIÓN NORMAL',
                  style: TextStyle(
                    fontFamily: NudgeTheme.mono,
                    fontSize: 11,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                for (final entry in _options.entries)
                  ListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                    selected: _mode == entry.key,
                    leading: Icon(_mode == entry.key
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked),
                    title: Text(entry.value.$1),
                    subtitle: Text(entry.value.$2),
                    onTap: _saving ? null : () => setState(() => _mode = entry.key),
                  ),
                if (_mode == TorMode.custom) ...[
                  const SizedBox(height: 8),
                  TextField(
                    controller: _bridgesCtrl,
                    minLines: 3,
                    maxLines: 8,
                    style: TextStyle(fontFamily: NudgeTheme.mono, fontSize: 12),
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      labelText: 'Puentes (uno por línea)',
                      hintText: 'obfs4 1.2.3.4:443 FINGERPRINT cert=… iat-mode=0',
                    ),
                  ),
                ],
                if (_mode != TorMode.off) ...[
                  const SizedBox(height: 12),
                  Text(
                    'En modo protegido todo va más lento, la app tarda un poco en '
                    'abrir y no hay avisos con la app cerrada: los avisos push '
                    'pasan por Google y verían tu IP.',
                    style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                ],
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: changed && !_saving ? _saveAndRestart : null,
                  child: Text(_saving ? 'Reiniciando…' : 'Guardar y reiniciar Nudge'),
                ),
              ],
            ),
    );
  }
}

/// Aviso cuando Nudge no logra conectar de forma normal: puede estar bloqueado.
void suggestProtectedMode(BuildContext context, Object error) {
  if (TorConnection.instance.isActive || !isNetworkError(error)) return;
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
    duration: const Duration(seconds: 10),
    content: const Text(
      'No se pudo conectar con Nudge. Si tu red o tu país lo bloquean, prueba el modo protegido.',
    ),
    action: SnackBarAction(label: 'Modo protegido', onPressed: () => ConnectionScreen.open(context)),
  ));
}

import 'package:flutter/material.dart';

import '../services/device_service.dart';

/// Dispositivos con sesión abierta en la cuenta. Desde uno de confianza (más
/// de 24 h registrado) se puede cerrar la sesión de cualquier otro.
class DevicesScreen extends StatefulWidget {
  const DevicesScreen({super.key});

  static Future<void> open(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DevicesScreen()));

  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends State<DevicesScreen> {
  final _devices = DeviceService.instance;
  List<DeviceInfo>? _list;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final list = await _devices.list();
      if (mounted) {
        setState(() {
          _list = list;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'No se pudo cargar la lista. Revisa tu conexión.');
    }
  }

  void _snack(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  static String _date(DateTime d) {
    final l = d.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(l.day)}/${two(l.month)}/${l.year}';
  }

  static String _dateTime(DateTime d) {
    final l = d.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(l.day)}/${two(l.month)} a las ${two(l.hour)}:${two(l.minute)}';
  }

  Future<void> _remove(DeviceInfo d) async {
    if (!_devices.isTrusted) {
      final until = _devices.trustedAt;
      _snack(
        until == null
            ? 'Este dispositivo es nuevo: espera 24 horas para cerrar otras sesiones.'
            : 'Este dispositivo es nuevo: podrás cerrar otras sesiones desde el ${_dateTime(until)}.',
      );
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('¿Cerrar la sesión en "${d.name}"?'),
        content: const Text(
          'Ese dispositivo deja de recibir mensajes al instante y, la próxima vez que se abra, '
          'borra los chats y las llaves que tenga. Para volver a usarlo habrá que iniciar sesión '
          'y esperar 24 horas para hacer cambios.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error, foregroundColor: Theme.of(context).colorScheme.onError),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Cerrar sesión'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await _devices.remove(d.deviceId);
      _snack('Sesión cerrada en "${d.name}".');
      await _load();
    } on DeviceNotTrustedException catch (e) {
      _snack(e.toString());
    } catch (e) {
      _snack('No se pudo cerrar la sesión: $e');
    }
  }

  Future<void> _rename(DeviceInfo d) async {
    final ctrl = TextEditingController(text: d.name);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Nombre del dispositivo'),
        content: TextField(controller: ctrl, autofocus: true, maxLength: 60),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('Guardar')),
        ],
      ),
    );
    ctrl.dispose();
    if (name == null || name.trim().isEmpty) return;
    try {
      await _devices.rename(d.deviceId, name);
      await _load();
    } catch (_) {
      _snack('No se pudo cambiar el nombre.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = _list;
    final trustedUntil = _devices.trustedAt;
    return Scaffold(
      appBar: AppBar(title: const Text('Dispositivos')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          children: [
            if (!_devices.isTrusted)
              Container(
                margin: const EdgeInsets.all(12),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.orangeAccent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.orangeAccent.withValues(alpha: 0.5)),
                ),
                child: Text(
                  trustedUntil == null
                      ? 'Este dispositivo es nuevo. Durante 24 horas no puede cerrar otras sesiones ni hacer cambios de seguridad.'
                      : 'Este dispositivo es nuevo. Hasta el ${_dateTime(trustedUntil)} no puede cerrar otras sesiones ni hacer cambios de seguridad.',
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Text(
                'Cada dispositivo tiene su propia llave. Si ves uno que no reconoces, cierra su sesión y cambia tu contraseña.',
                style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
            ),
            if (_error != null) Padding(padding: const EdgeInsets.all(16), child: Text(_error!)),
            if (list == null && _error == null)
              const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: CircularProgressIndicator()),
              ),
            for (final d in list ?? const <DeviceInfo>[])
              ListTile(
                leading: Icon(
                  d.platform == 'ios' ? Icons.phone_iphone : Icons.phone_android,
                  color: d.isThis ? Theme.of(context).colorScheme.primary : null,
                ),
                title: Text(d.isThis ? '${d.name} (este)' : d.name),
                subtitle: Text(
                  [
                    'Desde el ${_date(d.createdAt)}',
                    'Último uso: ${_date(d.lastSeenOn)}',
                    if (!d.isTrusted) 'Nuevo: en espera hasta el ${_dateTime(d.trustedAt)}',
                  ].join(' · '),
                ),
                isThreeLine: !d.isTrusted,
                onLongPress: () => _rename(d),
                trailing: d.isThis
                    ? IconButton(
                        tooltip: 'Cambiar nombre',
                        icon: const Icon(Icons.edit_outlined),
                        onPressed: () => _rename(d),
                      )
                    : IconButton(
                        tooltip: 'Cerrar sesión',
                        icon: Icon(Icons.logout, color: Theme.of(context).colorScheme.error),
                        onPressed: () => _remove(d),
                      ),
              ),
          ],
        ),
      ),
    );
  }
}

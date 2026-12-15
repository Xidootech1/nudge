import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../features/nudge_space/secure_theme.dart';

/// Aviso de que cambió la llave de un contacto. Siempre con el tema base de
/// Nudge y opaco: el tema del contacto no puede esconderlo ni imitarlo.
class IdentityChangedBanner extends StatelessWidget {
  final String peerName;
  final VoidCallback onShowNumber;
  final VoidCallback onAccept;
  const IdentityChangedBanner({super.key, required this.peerName, required this.onShowNumber, required this.onAccept});

  static const heading = 'Llave de seguridad nueva';
  static const boxKey = ValueKey('identity-changed-banner');

  @override
  Widget build(BuildContext context) {
    return SecureTheme(
      child: Builder(
        builder: (context) {
          final theme = Theme.of(context);
          final fill = Color.alphaBlend(Colors.orange.withValues(alpha: 0.14), theme.colorScheme.surface);
          return Container(
            key: boxKey,
            width: double.infinity,
            margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.orange.shade700),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  heading,
                  style: TextStyle(
                    fontFamily: NudgeTheme.mono,
                    fontWeight: FontWeight.w600,
                    color: Colors.orange.shade900,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'El número de seguridad de $peerName cambió. '
                  'Sus mensajes nuevos esperarán hasta que lo aceptes.',
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: Wrap(
                    spacing: 8,
                    children: [
                      TextButton(onPressed: onShowNumber, child: const Text('Ver número')),
                      FilledButton.tonal(onPressed: onAccept, child: const Text('Aceptar')),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// Diálogo del número de seguridad, con el tema base y los números en
/// IBM Plex Mono, se abra desde donde se abra.
class SafetyNumberDialog extends StatelessWidget {
  final String peerName;
  final String? number;
  const SafetyNumberDialog({super.key, required this.peerName, required this.number});

  static Future<void> show(BuildContext context, {required String peerName, required String? number}) {
    return showDialog<void>(
      context: context,
      builder: (_) => SafetyNumberDialog(peerName: peerName, number: number),
    );
  }

  /// Grupos de 5 cifras, 4 grupos por línea.
  static String format(String digits) {
    final clean = digits.replaceAll(RegExp(r'\D'), '');
    final groups = <String>[
      for (var i = 0; i < clean.length; i += 5) clean.substring(i, math.min(i + 5, clean.length)),
    ];
    final rows = <String>[
      for (var i = 0; i < groups.length; i += 4) groups.sublist(i, math.min(i + 4, groups.length)).join('  '),
    ];
    return rows.join('\n');
  }

  @override
  Widget build(BuildContext context) {
    return SecureTheme(
      child: AlertDialog(
        title: const Text('Número de seguridad'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              number == null
                  ? 'Envía o recibe un mensaje primero para crear la sesión cifrada.'
                  : 'Compáralo en persona con $peerName. Si los dos ven '
                        'los mismos números, nadie está interceptando su conversación.',
            ),
            if (number != null) ...[
              const SizedBox(height: 16),
              SelectableText(
                format(number!),
                style: const TextStyle(fontFamily: NudgeTheme.mono, fontSize: 16, fontWeight: FontWeight.w600),
              ),
            ],
          ],
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cerrar'))],
      ),
    );
  }
}

/// "¿Confiar en la nueva llave?", también con el tema base.
Future<bool> confirmNewIdentity(BuildContext context, {required String peerName}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => SecureTheme(
      child: AlertDialog(
        title: const Text('¿Confiar en la nueva llave?'),
        content: Text(
          'Lo normal es que $peerName haya reinstalado Nudge o cambiado '
          'de teléfono. Si tienes dudas, pregúntale por otro medio antes de aceptar.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Todavía no')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Aceptar')),
        ],
      ),
    ),
  );
  return ok == true;
}

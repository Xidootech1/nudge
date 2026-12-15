import 'package:flutter/material.dart';

/// Cuánto ocupa el paquete que viaja cifrado frente a su límite (1.5 MB).
class BudgetMeter extends StatelessWidget {
  const BudgetMeter({super.key, required this.used, required this.limit});

  final int used;
  final int limit;

  static String kb(int bytes) => '${(bytes / 1024).toStringAsFixed(bytes < 10240 ? 1 : 0)} KB';

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final over = used > limit;
    final frac = limit == 0 ? 0.0 : (used / limit).clamp(0.0, 1.0);
    return Semantics(
      label: 'Peso del paquete: ${kb(used)} de ${kb(limit)}',
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Expanded(child: Text('Peso para compartir')),
              Text('${kb(used)} / ${kb(limit)}', style: TextStyle(color: over ? scheme.error : null)),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: frac,
              minHeight: 8,
              color: over ? scheme.error : scheme.primary,
              backgroundColor: scheme.surfaceContainerHighest,
            ),
          ),
        ],
      ),
    );
  }
}

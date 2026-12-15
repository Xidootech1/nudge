import 'package:flutter/material.dart';

import '../core/wcag.dart';

/// Medidor de contraste WCAG en vivo: muestra la relación y si cumple AA.
class ContrastMeter extends StatelessWidget {
  const ContrastMeter({
    super.key,
    required this.label,
    required this.foreground,
    required this.background,
    this.minimum = Wcag.textMin,
  });

  final String label;
  final Color foreground;
  final Color background;

  /// 4.5 para texto, 3.0 para bordes, iconos y botones.
  final double minimum;

  double get ratio {
    final bg = Color(background.toARGB32() | 0xFF000000);
    return Wcag.contrast(Wcag.over(foreground, bg), bg);
  }

  bool get passes => ratio >= minimum;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final r = ratio;
    final ok = passes;
    return Semantics(
      label: '$label: ${r.toStringAsFixed(1)} a 1, ${ok ? 'cumple' : 'no cumple'} AA',
      excludeSemantics: true,
      child: Row(
        children: [
          Container(
            width: 40,
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: background,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: Text('Aa', style: TextStyle(color: foreground, fontWeight: FontWeight.w700)),
          ),
          const SizedBox(width: 12),
          Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis)),
          Text('${r.toStringAsFixed(1)}:1', style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()])),
          const SizedBox(width: 8),
          // Forma y color: no depende solo del color.
          Icon(ok ? Icons.check_circle_rounded : Icons.error_rounded, color: ok ? scheme.primary : scheme.error, size: 20),
        ],
      ),
    );
  }
}

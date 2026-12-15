import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Campo HEX de un token de color (modo "Avanzado" del Estudio S26).
/// Acepta #RRGGBB o #RRGGBBAA; nada más se aplica hasta que es válido.
class HexTokenField extends StatefulWidget {
  const HexTokenField({super.key, required this.label, required this.color, required this.onChanged});

  final String label;
  final Color color;
  final ValueChanged<Color> onChanged;

  static String toHex(Color c) {
    final argb = c.toARGB32();
    final rgb = (argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase();
    final a = argb >>> 24;
    return a == 0xFF ? '#$rgb' : '#$rgb${a.toRadixString(16).padLeft(2, '0').toUpperCase()}';
  }

  /// null si no es un color válido.
  static Color? parse(String text) {
    final t = text.trim().replaceFirst('#', '');
    if (!RegExp(r'^([0-9a-fA-F]{6}|[0-9a-fA-F]{8})$').hasMatch(t)) return null;
    final rgb = int.parse(t.substring(0, 6), radix: 16);
    final a = t.length == 8 ? int.parse(t.substring(6), radix: 16) : 0xFF;
    return Color((a << 24) | rgb);
  }

  @override
  State<HexTokenField> createState() => _HexTokenFieldState();
}

class _HexTokenFieldState extends State<HexTokenField> {
  late final _ctrl = TextEditingController(text: HexTokenField.toHex(widget.color));
  bool _invalid = false;

  @override
  void didUpdateWidget(HexTokenField old) {
    super.didUpdateWidget(old);
    final parsed = HexTokenField.parse(_ctrl.text);
    if (old.color != widget.color && parsed != widget.color) {
      _ctrl.text = HexTokenField.toHex(widget.color);
      _invalid = false;
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _ctrl,
      decoration: InputDecoration(
        labelText: widget.label,
        errorText: _invalid ? 'Usa #RRGGBB' : null,
        prefixIcon: Padding(
          padding: const EdgeInsets.all(12),
          child: Container(
            width: 24,
            height: 24,
            decoration: BoxDecoration(
              color: widget.color,
              shape: BoxShape.circle,
              border: Border.all(color: Theme.of(context).colorScheme.outline),
            ),
          ),
        ),
      ),
      style: const TextStyle(fontFamily: 'IBMPlexMono'),
      inputFormatters: [
        FilteringTextInputFormatter.allow(RegExp('[#0-9a-fA-F]')),
        LengthLimitingTextInputFormatter(9),
      ],
      onChanged: (v) {
        final c = HexTokenField.parse(v);
        setState(() => _invalid = c == null);
        if (c != null) widget.onChanged(c);
      },
    );
  }
}

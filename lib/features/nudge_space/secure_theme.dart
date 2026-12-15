import 'package:flutter/material.dart';

import '../../core/theme.dart';

/// Guarda el tema base de la app (el de MaterialApp, sin nada del contacto).
/// Va en MaterialApp.builder, por encima de cualquier tema de Space.
class SecureBaseTheme extends InheritedWidget {
  final ThemeData data;
  const SecureBaseTheme({super.key, required this.data, required super.child});

  static ThemeData? maybeOf(BuildContext context) => context.getInheritedWidgetOfExactType<SecureBaseTheme>()?.data;

  @override
  bool updateShouldNotify(SecureBaseTheme oldWidget) => oldWidget.data != data;
}

/// Escudo: lo que va dentro se dibuja siempre con el tema base de Nudge,
/// aunque arriba haya un tema de contacto (colores, texto, iconos, fuente).
/// Lo usan el candado, el aviso de llave cambiada y el número de seguridad.
class SecureTheme extends StatelessWidget {
  final Widget child;
  const SecureTheme({super.key, required this.child});

  static ThemeData baseOf(BuildContext context) {
    final saved = SecureBaseTheme.maybeOf(context);
    if (saved != null) return saved;
    // Sin el ancla, el brillo del sistema: nunca el del tema que haya arriba.
    final dark = MediaQuery.maybePlatformBrightnessOf(context) == Brightness.dark;
    return dark ? NudgeTheme.dark : NudgeTheme.light;
  }

  @override
  Widget build(BuildContext context) {
    final base = baseOf(context);
    return Theme(
      data: base,
      child: DefaultTextStyle(
        style: (base.textTheme.bodyMedium ?? const TextStyle()).copyWith(color: base.colorScheme.onSurface),
        child: IconTheme(
          data: base.iconTheme.copyWith(color: base.colorScheme.onSurface),
          child: child,
        ),
      ),
    );
  }
}

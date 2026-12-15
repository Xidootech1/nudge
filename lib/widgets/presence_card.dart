import 'package:flutter/material.dart';

import '../core/nudge_theme_engine.dart';
import '../core/theme.dart';
import 'presence_glyph.dart';

/// S06: tarjeta superior con mi nombre, mi estado (color + forma) y mi
/// subnick, editables. Cada control tiene al menos 48 dp de área táctil.
class PresenceCard extends StatelessWidget {
  const PresenceCard({
    super.key,
    required this.displayName,
    required this.status,
    required this.subnick,
    required this.onStatus,
    required this.onEditSubnick,
    this.onOpenStudio,
  });

  final String displayName;
  final NudgeStatus status;
  final String subnick;
  final ValueChanged<NudgeStatus> onStatus;
  final VoidCallback onEditSubnick;
  final VoidCallback? onOpenStudio;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = status.colorOf(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(NudgeLayout.radiusCardPadding + 4),
        child: Row(
          children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(NudgeLayout.radiusCardInner + 2),
                border: Border.all(color: color, width: 2.5),
              ),
              child: Icon(Icons.person_rounded, color: color, size: 28),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    displayName,
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  PopupMenuButton<NudgeStatus>(
                    key: const Key('status-menu'),
                    tooltip: 'Cambiar estado',
                    initialValue: status,
                    onSelected: onStatus,
                    itemBuilder: (_) => [
                      for (final st in NudgeStatus.values)
                        PopupMenuItem(
                          value: st,
                          child: Row(
                            children: [
                              PresenceGlyph(status: st, size: 14),
                              const SizedBox(width: 10),
                              Text(st.label),
                            ],
                          ),
                        ),
                    ],
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: NudgeLayout.touchTarget),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          PresenceGlyph(status: status, size: 14),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              status.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontWeight: FontWeight.w600, color: color),
                            ),
                          ),
                          Icon(Icons.arrow_drop_down_rounded, color: scheme.onSurfaceVariant),
                        ],
                      ),
                    ),
                  ),
                  InkWell(
                    onTap: onEditSubnick,
                    borderRadius: BorderRadius.circular(8),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: NudgeLayout.touchTarget, minWidth: double.infinity),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          subnick.isEmpty ? '+ Toca para poner un subnick...' : subnick,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            color: scheme.onSurfaceVariant,
                            fontStyle: subnick.isEmpty ? FontStyle.italic : FontStyle.normal,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (onOpenStudio != null)
              IconButton(
                tooltip: 'Mi Nudge Space',
                icon: const Icon(Icons.auto_awesome_outlined),
                onPressed: onOpenStudio,
              ),
          ],
        ),
      ),
    );
  }
}

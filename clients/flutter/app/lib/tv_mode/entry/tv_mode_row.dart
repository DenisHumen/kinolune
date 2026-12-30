// SPDX-License-Identifier: MPL-2.0
//
// The way into the TV mode from the sidebar of a computer (moved out of
// app_shell.dart by DSN-061). It belongs to DSN-063.

import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../../platform/form_factor.dart';
import '../../services/app_services.dart';
import '../../theme/kinolune_theme.dart';
import '../../widgets/focusable.dart';

/// TV-005: «Режим ТВ» at the bottom of a computer's sidebar.
class TvModeRow extends StatelessWidget {
  const TvModeRow({super.key, required this.compact});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    final tv = Services.of(context).tvMode;
    if (!tv.supported || FormFactorScope.of(context) != FormFactor.desktop) {
      return const SizedBox.shrink();
    }
    final label = context.l10n.tvModeTitle;
    final icon = Icon(Icons.tv_rounded, size: 17, color: KColors.textSecondary);
    final item = KFocusable(
      key: const ValueKey('nav-tv-mode'),
      onActivate: tv.toggle,
      focusScale: 1,
      light: false,
      radius: 8,
      semanticLabel: label,
      builder: (context, hovered) => ExcludeSemantics(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: hovered ? KColors.overlay(.06) : null,
            borderRadius: BorderRadius.circular(8),
          ),
          child: compact
              ? icon
              : Row(
                  children: [
                    icon,
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyMedium
                            ?.copyWith(color: KColors.textSecondary),
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      // BUG-213: a node of its own; without it a screen reader took the button
      // to be as big as the window.
      child: Semantics(
        container: true,
        child: compact
            ? Tooltip(message: label, excludeFromSemantics: true, child: item)
            : item,
      ),
    );
  }
}

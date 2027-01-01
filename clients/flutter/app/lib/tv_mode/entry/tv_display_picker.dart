// SPDX-License-Identifier: MPL-2.0
//
// DSN-063: «Где показывать?», asked once when the TV mode is opened on a
// computer with several monitors (docs/design/tv-mode.md 7.4). They stand
// side by side as on the desk.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../../theme/kinolune_theme.dart';
import '../../widgets/focusable.dart';
import '../../widgets/form_window.dart';
import '../../widgets/glass_pill.dart' show MatteSurface;
import 'tv_displays.dart';

/// «LG TV», or its size when the monitor has not told its name.
String tvDisplayName(TvDisplay d) => d.name.isEmpty ? tvDisplaySize(d) : d.name;

String tvDisplaySize(TvDisplay d) => '${d.width} × ${d.height}';

/// The id of the chosen one; null when it was closed.
Future<String?> askTvDisplay(BuildContext context, List<TvDisplay> displays) =>
    showKForm<String>(
      context: context,
      maxWidth: math.min(920, 260.0 * displays.length + 60),
      builder: (context) => FormWindow(
        title: context.l10n.tvPickDisplay,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (final (i, d) in displays.indexed) ...[
                if (i > 0) const SizedBox(width: 16),
                Expanded(
                  child: _Monitor(
                    key: ValueKey('tv-display-$i'),
                    display: d,
                    // A television is hardly the monitor one sits at.
                    autofocus:
                        i ==
                        math.max(0, displays.indexWhere((d) => !d.current)),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );

class _Monitor extends StatelessWidget {
  const _Monitor({super.key, required this.display, required this.autofocus});

  final TvDisplay display;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final radius = BorderRadius.circular(14);
    final name = tvDisplayName(display), size = tvDisplaySize(display);
    return KFocusable(
      autofocus: autofocus,
      radius: 14,
      semanticLabel: name == size ? size : '$name, $size',
      onActivate: () => Navigator.of(context).pop(display.id),
      builder: (context, _) => ExcludeSemantics(
        child: AspectRatio(
          aspectRatio: (display.width / math.max(1, display.height)).clamp(
            .8,
            2.4,
          ),
          child: MatteSurface(
            borderRadius: radius,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Flexible(
                    child: Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: text.titleMedium,
                    ),
                  ),
                  if (name != size)
                    Text(
                      size,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodySmall?.copyWith(
                        color: KColors.textSecondary,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

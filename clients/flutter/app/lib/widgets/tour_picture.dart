// SPDX-License-Identifier: MPL-2.0
//
// The picture of a step of the tour (UI-058): a piece of the window, the menu
// or the terminal a person sees on the other computer, drawn in the glass of
// the app. Only the line that matters is lit. The step says the same in
// words, so a screen reader skips it.

import 'package:material_ui/material_ui.dart';

import '../sources/server_tour.dart';
import '../sync/device_sync.dart' show SyncDeviceKind;
import '../theme/kinolune_theme.dart';
import 'device_art.dart';

class TourPicture extends StatelessWidget {
  const TourPicture(this.sight, {super.key});

  final TourSight sight;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: switch (sight) {
      TourWindow(:final lines) => _Pane(lines: lines.split('\n')),
      TourTerminal(:final lines) => _Pane(
        lines: lines.split('\n'),
        terminal: true,
      ),
      TourDevices(:final box, :final alone) => TourPath(
        box: box,
        state: alone ? PathState.idle : PathState.open,
      ),
    },
  );
}

/// The place with the films, the way, and this device.
class TourPath extends StatelessWidget {
  const TourPath({super.key, required this.box, required this.state});

  final bool box;
  final PathState state;

  @override
  Widget build(BuildContext context) => DevicePath(
    maxWidth: 320,
    from: DeviceArt(
      kind: box ? SyncDeviceKind.server : SyncDeviceKind.desktop,
      height: 92,
    ),
    to: DeviceArt(
      kind: thisDeviceKind(context),
      height: 92,
      lit: state == PathState.open,
    ),
    state: state,
  );
}

class _Pane extends StatelessWidget {
  const _Pane({required this.lines, this.terminal = false});

  final List<String> lines;
  final bool terminal;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 320),
      // A picture: it does not grow with the text, the words beside it do.
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.15,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: terminal ? KColors.lens : KColors.overlay(.06),
            borderRadius: BorderRadius.circular(d.controlRadius),
            border: Border.all(color: KColors.overlay(.14)),
          ),
          child: Padding(
            padding: EdgeInsets.all(terminal ? 14 : 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, line) in lines.indexed)
                  _line(line, theme, lit: i == lines.length - 1),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _line(String line, TextTheme theme, {required bool lit}) {
    final words = Text(
      terminal && lit ? '$line▌' : line,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      textDirection: terminal ? TextDirection.ltr : null,
      style: (terminal ? theme.bodySmall : theme.bodyMedium)?.copyWith(
        // The terminal is black glass in the light theme too.
        color: terminal
            ? KColors.onArt.withValues(alpha: lit ? 1 : .62)
            : lit
            ? KColors.textPrimary
            : KColors.textSecondary,
        fontFamily: terminal ? 'monospace' : null,
        height: terminal ? 1.5 : null,
      ),
    );
    return terminal
        ? words
        : DecoratedBox(
            decoration: BoxDecoration(
              color: lit ? KColors.overlay(.12) : null,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: words,
            ),
          );
  }
}

// SPDX-License-Identifier: MPL-2.0

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

/// The room the mini player takes at the bottom of the shell (BUG-292). It
/// lies over the page and the [Scaffold] does not know about it: a message
/// («Музыка на паузе…») came out on top of the mini player.
///
/// It stands in the place of the floating button, which the messages keep
/// above. It draws nothing and takes no touches.
class MiniPlayerSpace extends StatelessWidget {
  const MiniPlayerSpace({super.key, required this.height, this.gap = 0});

  /// The mini player as it is laid out; null or 0 while nothing plays.
  final ValueListenable<double?> height;

  /// How far above the bottom edge it stands.
  final double gap;

  static const FloatingActionButtonLocation location = _Bottom();

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<double?>(
    valueListenable: height,
    builder: (context, h, _) => h == null || h <= 0
        ? const SizedBox.shrink()
        : IgnorePointer(child: SizedBox(width: 1, height: h + gap)),
  );
}

/// Adds what the mini player covers to the bottom padding of the pages under
/// it, so that the last thing of a page scrolls clear of it (BUG-402): the
/// pages end above their padding ([KDensity.bottomOf]). While nothing plays
/// the padding is as it was.
class ClearOfMiniPlayer extends StatelessWidget {
  const ClearOfMiniPlayer({
    super.key,
    required this.height,
    required this.gap,
    this.plate,
    required this.child,
  });

  /// The mini player as it is laid out; null or 0 while nothing plays.
  final ValueListenable<double?> height;

  /// How far above the end of the page it stands.
  final double gap;

  /// A part of [height] that the padding has already.
  final ValueListenable<double?>? plate;
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([height, plate]),
    builder: (context, child) {
      final media = MediaQuery.of(context);
      final own = (height.value ?? 0) - (plate?.value ?? 0);
      return MediaQuery(
        data: own <= 0
            ? media
            : media.copyWith(
                padding: media.padding.copyWith(
                  bottom: media.padding.bottom + own + gap,
                ),
              ),
        child: child!,
      );
    },
    child: child,
  );
}

class _Bottom extends FloatingActionButtonLocation {
  const _Bottom();

  @override
  Offset getOffset(ScaffoldPrelayoutGeometry g) =>
      Offset(0, g.contentBottom - g.floatingActionButtonSize.height);
}

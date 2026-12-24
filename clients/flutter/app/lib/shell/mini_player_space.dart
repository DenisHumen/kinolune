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

class _Bottom extends FloatingActionButtonLocation {
  const _Bottom();

  @override
  Offset getOffset(ScaffoldPrelayoutGeometry g) =>
      Offset(0, g.contentBottom - g.floatingActionButtonSize.height);
}

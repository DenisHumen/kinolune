// SPDX-License-Identifier: MPL-2.0
//
// «Главная: больше полок» (DSN-073, docs/design/tv-mode.md 10.1): for a large
// library. No large picture; the posters of every shelf are such that two
// shelves are whole on the screen.

import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../theme/kinolune_theme.dart' show KDensity;
import '../parts/tv_parts.dart';

/// Around the shelves of such a Home.
class TvDense extends InheritedWidget {
  const TvDense({super.key, required super.child});

  /// The width of a poster of a shelf here.
  static double posterWidth(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TvDense>() == null
      ? KDensity.of(context).posterWidth
      : posterHeight(MediaQuery.sizeOf(context).height) * 2 / 3;

  /// Under the bar; the row begins there.
  static final rowTop = tvPx(172);

  /// On a canvas [height] points high: 306, 264 and 213 of 1080, 939 and 831
  /// pixels (100, 115 and 130 %).
  static double posterHeight(double height) {
    final px = height * 2;
    final h = px >= 939
        ? 264 + (px - 939) * (306 - 264) / (1080 - 939)
        : 213 + (px - 831) * (264 - 213) / (939 - 831);
    return tvPx(math.min(306, math.max(180, h)));
  }

  @override
  bool updateShouldNotify(TvDense old) => false;
}

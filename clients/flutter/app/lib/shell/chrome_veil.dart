// SPDX-License-Identifier: MPL-2.0

import 'package:material_ui/material_ui.dart';

import '../theme/kinolune_theme.dart';

/// BUG-124: a veil of the page colour under the labels of the glass chrome:
/// the primary text keeps 4.5:1 on it even over a white frame.
class ChromeVeil extends StatelessWidget {
  const ChromeVeil({super.key, required this.radius, required this.child});

  /// Over pure white the veil is dark enough for the primary text.
  static const double opacity = .72;

  final double radius;
  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: KColors.bgBase.withValues(alpha: opacity),
      borderRadius: BorderRadius.circular(radius),
    ),
    child: child,
  );
}

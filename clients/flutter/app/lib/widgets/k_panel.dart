// SPDX-License-Identifier: MPL-2.0
//
// UI-073: a panel of page content (a group of settings, the technical
// details, a source): a flat raised surface, as grouped lists are on Apple
// platforms. Glass belongs to what floats over the content: the navigation,
// menus, sheets, the player.

import 'package:material_ui/material_ui.dart';

import '../theme/kinolune_theme.dart';

class KPanel extends StatelessWidget {
  const KPanel({
    super.key,
    required this.borderRadius,
    required this.child,
    this.padding,
  });

  final BorderRadius borderRadius;
  final EdgeInsetsGeometry? padding;
  final Widget child;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: borderRadius,
    child: ColoredBox(
      // DSN-053: a breath above the page, whatever light falls on it.
      color: KColors.overlay(.055),
      child: padding == null ? child : Padding(padding: padding!, child: child),
    ),
  );
}

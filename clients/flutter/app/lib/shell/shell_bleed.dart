// SPDX-License-Identifier: MPL-2.0
//
// DSN-040: how far a page's art may run past its start edge — under the
// floating glass sidebar or rail of a computer or tablet, which is drawn
// over the page. Heroes (Home, Detail) paint their backdrop that far out,
// so the picture goes edge to edge under the glass; everything else keeps
// to the page.

import 'package:material_ui/material_ui.dart';

/// The room on the start side under the shell's floating panel.
class ShellBleed extends InheritedWidget {
  const ShellBleed({super.key, required this.start, required super.child});

  /// Logical pixels from the page's start edge to the window's.
  final double start;

  /// The room for [context]'s page; 0 without a panel (phones, TVs).
  static double startOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellBleed>()?.start ?? 0;

  @override
  bool updateShouldNotify(ShellBleed old) => old.start != start;
}

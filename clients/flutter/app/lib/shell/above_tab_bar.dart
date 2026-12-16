// SPDX-License-Identifier: MPL-2.0

import 'package:flutter/widgets.dart';

/// Keeps a page's own bottom bar, and the floating button above it, clear of
/// the phone's glass tab bar the page runs under (DSN-043). Elsewhere the
/// inset is zero and nothing moves.
class AboveTabBar extends StatelessWidget {
  const AboveTabBar({super.key, this.child});

  final Widget? child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
    child: MediaQuery.removePadding(
      context: context,
      removeBottom: true,
      child: child ?? const SizedBox.shrink(),
    ),
  );
}

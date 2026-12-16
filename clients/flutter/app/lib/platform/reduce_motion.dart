// SPDX-License-Identifier: MPL-2.0

import 'package:flutter/widgets.dart';

/// BUG-134: the system's «Reduce Motion» of iOS for every screen.
///
/// Flutter reports Android's «Remove animations» as
/// [MediaQueryData.disableAnimations] and Apple's «Reduce Motion» only as
/// [MediaQueryData.reduceMotion]. The app, `PaMotion` and the player ask for
/// the first one, so on an iPhone and an iPad the setting did nothing. Under
/// this widget either of them sets `disableAnimations`.
class SystemReduceMotion extends StatelessWidget {
  const SystemReduceMotion({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final data = MediaQuery.of(context);
    // Always the same tree: turning the setting on keeps every state.
    return MediaQuery(
      data: data.copyWith(
        disableAnimations: data.disableAnimations || data.reduceMotion,
      ),
      child: child,
    );
  }
}

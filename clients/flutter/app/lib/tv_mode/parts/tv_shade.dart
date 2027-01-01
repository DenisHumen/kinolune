// SPDX-License-Identifier: MPL-2.0
//
// The dark around the card in the focus (DSN-062, docs/design/tv-mode.md
// 3.4): on a TV every other picture is a little darker, so the eye finds the
// one the remote is on from across the room. A step changes two cards, the
// one left and the one reached. A veil over the picture and no filter: a
// shelf of filters would cost a layer for every card.

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../../theme/kinolune_theme.dart';

class TvShade extends StatelessWidget {
  const TvShade({super.key, required this.focused, required this.child});

  final bool focused;

  /// A picture without words of its own: names and marks stand over it.
  final Widget child;

  /// How much of black lies over the others.
  static const depth = .28;

  @override
  Widget build(BuildContext context) {
    final dark = KDensity.of(context).isTv && !focused;
    return TweenAnimationBuilder<double>(
      tween: Tween(end: dark ? depth : 0),
      duration: PaMotion.of(context).duration(KMotion.focus),
      curve: Curves.easeOut,
      // The same tree on a computer: it enters the TV mode with its pages.
      builder: (context, dark, child) => DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          color: dark <= 0 ? null : KColors.sunken.withValues(alpha: dark),
        ),
        child: child,
      ),
      child: child,
    );
  }
}

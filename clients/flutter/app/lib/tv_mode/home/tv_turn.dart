// SPDX-License-Identifier: MPL-2.0
//
// Home on a TV turns like a page (DSN-065, docs/design/tv-mode.md 10.1): one
// «Down» puts the next shelf at the top of the screen, name and all, and the
// one after it stays in sight.

import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/widgets.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../../theme/kinolune_theme.dart' show KMotion;
import '../../widgets/focusable.dart' show PlacedByPage;
import '../parts/tv_parts.dart';

/// Every shelf below stands at the top while the focus is in it.
class TvTurns extends InheritedWidget {
  const TvTurns({super.key, required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TvTurns>() != null;

  @override
  bool updateShouldNotify(TvTurns old) => false;
}

/// A shelf of such a page.
class TvTurn extends StatelessWidget {
  const TvTurn({super.key, required this.child});

  final Widget child;

  /// The upper edge of the name of the shelf.
  static final top = tvPx(60);

  @override
  Widget build(BuildContext context) => PlacedByPage(
    child: Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (inside) {
        if (inside) _turn(context);
      },
      child: child,
    ),
  );

  static void _turn(BuildContext context) {
    // The move of the focus brings the card into view by itself: after it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!context.mounted) return;
      final page = Scrollable.maybeOf(context, axis: Axis.vertical)?.position;
      final box = context.findRenderObject();
      if (page == null || box == null || !box.attached) return;
      final to =
          (RenderAbstractViewport.of(box).getOffsetToReveal(box, 0).offset -
                  top)
              .clamp(page.minScrollExtent, page.maxScrollExtent);
      if ((to - page.pixels).abs() < .5) return;
      if (PaMotion.of(context).reduceMotion) {
        page.jumpTo(to);
      } else {
        page
            .animateTo(to, duration: KMotion.page, curve: Curves.easeOutCubic)
            .ignore();
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }
}

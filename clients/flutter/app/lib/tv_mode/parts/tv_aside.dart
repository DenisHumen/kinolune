// SPDX-License-Identifier: MPL-2.0
//
// Something above the cards that the remote reaches only from them (DSN-065,
// DSN-066): from the menu «Down» goes past it, right to the first card.

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Stands round such an element. Leaving it for the menu, the page has to
/// remember a card as what had the focus last: it could not give the focus
/// back to an element that is out of reach by then.
class TvAside extends StatelessWidget {
  const TvAside({super.key, required this.last, required this.child});

  /// The card the remote stood on before.
  final FocusNode? Function() last;
  final Widget child;

  /// The cards are new ones (another choice): the first of them.
  static FocusNode? _under(FocusNode node) {
    FocusNode? first;
    for (final n in node.nearestScope!.traversalDescendants) {
      final r = n.rect;
      if (n is FocusScopeNode || r.isEmpty || r.top < node.rect.bottom) {
        continue;
      }
      final f = first?.rect;
      if (f == null ||
          r.top < f.top - 1 ||
          (r.top < f.top + 1 && r.left < f.left)) {
        first = n;
      }
    }
    return first;
  }

  static final _away = {
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.escape,
    LogicalKeyboardKey.goBack,
    LogicalKeyboardKey.gameButtonB,
  };

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (node, event) {
      if (event is KeyDownEvent &&
          node.hasFocus &&
          _away.contains(event.logicalKey)) {
        final card = last();
        ((card?.context?.mounted ?? false) ? card : _under(node))
            ?.requestFocus();
      }
      return KeyEventResult.ignored;
    },
    child: child,
  );
}

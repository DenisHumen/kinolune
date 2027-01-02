// SPDX-License-Identifier: MPL-2.0
//
// BUG-685: the card in focus leaves while another page is over this one (an
// episode is finished in the player). The focus is given to its neighbour
// when this page has it back, and is never taken from the page above.

import 'package:flutter/widgets.dart';

class FocusReturn {
  FocusReturn(this._give);

  /// Called with [owed] when the page has the focus back.
  final ValueChanged<String> _give;

  BuildContext? _page;
  FocusScopeNode? _scope;

  /// The card the focus is to be given to when it comes back. By itself it
  /// comes to one that had it before.
  String? owed;

  /// From `didChangeDependencies`.
  void watch(BuildContext context) {
    _page = context;
    final scope = FocusScope.of(context);
    if (identical(scope, _scope)) return;
    _scope?.removeListener(_changed);
    _scope = scope..addListener(_changed);
  }

  /// Another page is over this one, in whichever navigator: the player opens
  /// in the root one, and the route of a section does not hear of it.
  bool get covered {
    BuildContext? at = _page;
    while (at != null && at.mounted) {
      if (!(ModalRoute.of(at)?.isCurrent ?? true)) return true;
      // `Navigator.of` of a navigator is that one, not the one around it.
      at = at.findAncestorStateOfType<NavigatorState>()?.context;
    }
    return false;
  }

  /// The node the page comes back to.
  FocusNode? get last => _scope?.focusedChild;

  void _changed() {
    final to = owed;
    if (to == null || !_scope!.hasFocus || covered) return;
    owed = null;
    _give(to);
  }

  void dispose() {
    _scope?.removeListener(_changed);
    _page = null;
  }
}

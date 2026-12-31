// SPDX-License-Identifier: MPL-2.0
//
// Which popups are open (DSN-034): dialogs, sheets, menus and the glass
// long-press menu are popup routes on the root navigator or on a
// section's navigator. Things drawn above the navigators (the floating
// update banner in app.dart) step aside while one is open, so a modal
// barrier is never under them and the remote cannot wander to them.

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../platform/form_factor.dart';

/// Watches one navigator; every navigator needs its own instance, all of
/// them share [open].
class PopupRouteWatch extends NavigatorObserver {
  /// Popup routes open in any watched navigator.
  static final ValueNotifier<int> open = ValueNotifier<int>(0);

  static final Set<Route<dynamic>> _routes = {};

  /// A navigator that goes away with a popup open does not report it.
  static void _forgetGone() => _routes.removeWhere((r) => r.navigator == null);

  static void _sync() {
    _forgetGone();
    if (open.value == _routes.length) return;
    // Pushes and pops are reported during the navigator's build.
    SchedulerBinding.instance
      ..addPostFrameCallback((_) => open.value = _routes.length)
      ..ensureVisualUpdate();
  }

  static void _add(Route<dynamic>? r) {
    if (r is PopupRoute) _routes.add(r);
    _sync();
  }

  static void _drop(Route<dynamic>? r) {
    if (r != null) _routes.remove(r);
    _sync();
  }

  /// Whether a popup other than [own] is on top; [own] is the route of the
  /// widget that asks, which may be a popup itself.
  static bool covers(Route<dynamic>? own) {
    _forgetGone();
    return _routes.isNotEmpty && _routes.last != own;
  }

  /// Forgets every route (tests).
  @visibleForTesting
  static void reset() {
    _routes.clear();
    open.value = 0;
  }

  /// On a phone or a tablet the field that was being typed in is let go when
  /// something opens over it: closed, it would call the keyboard up again and
  /// the page would jump to the field (BUG-448). The remote and a keyboard on
  /// a desk need their place back.
  static void _letGoOfField() {
    if (defaultTargetPlatform != TargetPlatform.android &&
        defaultTargetPlatform != TargetPlatform.iOS) {
      return;
    }
    final focus = FocusManager.instance.primaryFocus;
    final context = focus?.context;
    if (focus == null || context == null || !context.mounted) return;
    if (context.findAncestorWidgetOfExactType<EditableText>() == null) return;
    final scope = context.getInheritedWidgetOfExactType<FormFactorScope>();
    if (scope?.formFactor == FormFactor.tv) return;
    focus.unfocus();
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null) _letGoOfField();
    _add(route);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _drop(route);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _drop(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    _drop(oldRoute);
    _add(newRoute);
  }
}

/// A card that floats over the page without a route of its own: a notice,
/// the update card. A trailer in the page's banner steps aside while one is
/// there, because a desktop's native web view lies over Flutter and would
/// hide the card (BUG-299).
class FloatingCard extends StatefulWidget {
  const FloatingCard({super.key, required this.child});

  /// The cards shown now.
  static final ValueNotifier<int> shown = ValueNotifier<int>(0);

  final Widget child;

  @override
  State<FloatingCard> createState() => _FloatingCardState();
}

class _FloatingCardState extends State<FloatingCard> {
  static void _add(int n) {
    // Cards come and go during a build.
    SchedulerBinding.instance
      ..addPostFrameCallback((_) => FloatingCard.shown.value += n)
      ..ensureVisualUpdate();
  }

  @override
  void initState() {
    super.initState();
    _add(1);
  }

  @override
  void dispose() {
    _add(-1);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

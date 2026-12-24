// SPDX-License-Identifier: MPL-2.0
//
// Which popups are open (DSN-034): dialogs, sheets, menus and the glass
// long-press menu are popup routes on the root navigator or on a
// section's navigator. Things drawn above the navigators (the floating
// update banner in app.dart) step aside while one is open, so a modal
// barrier is never under them and the remote cannot wander to them.

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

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

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _add(route);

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

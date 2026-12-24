// SPDX-License-Identifier: MPL-2.0
//
// A press of a key that no keyboard made: the phone as a remote (UI-050),
// a gamepad on a computer (TV-005).

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Told of every such key before the widgets are, as the handlers of
/// [HardwareKeyboard] are of the keys of a keyboard, which these never pass:
/// whoever watches for «a key moved the focus» listens to both.
final keyPressWatchers = <void Function(KeyEvent event)>{};

/// Gives [event] to the focused widget first, then to those around it, as
/// Flutter does with a key. True when one of them took it.
bool sendKeyEvent(KeyEvent event) {
  for (final watcher in [...keyPressWatchers]) {
    watcher(event);
  }
  final focus = FocusManager.instance;
  final node = focus.primaryFocus;
  if (node == null) return false;
  var handled = false;
  for (final n in [node, ...node.ancestors]) {
    if (n.context == null && n != focus.rootScope) continue;
    final result = n.onKeyEvent?.call(n, event) ?? KeyEventResult.ignored;
    if (result == KeyEventResult.handled) handled = true;
    if (result != KeyEventResult.ignored) break;
  }
  return handled;
}

/// Down and up at once.
bool pressKey(LogicalKeyboardKey key, PhysicalKeyboardKey physical) {
  final down = sendKeyEvent(
    KeyDownEvent(
      physicalKey: physical,
      logicalKey: key,
      timeStamp: Duration.zero,
    ),
  );
  final up = sendKeyEvent(
    KeyUpEvent(
      physicalKey: physical,
      logicalKey: key,
      timeStamp: Duration.zero,
    ),
  );
  return down || up;
}

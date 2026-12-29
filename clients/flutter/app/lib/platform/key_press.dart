// SPDX-License-Identifier: MPL-2.0
//
// A press of a key that no keyboard made: the phone as a remote (UI-050),
// a gamepad on a computer (TV-005).

import 'dart:ui' show KeyEventDeviceType;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Told of every such key before the widgets are, as the handlers of
/// [HardwareKeyboard] are of the keys of a keyboard, which these never pass:
/// whoever watches for «a key moved the focus» listens to both.
final keyPressWatchers = <void Function(KeyEvent event)>{};

/// Asked before the widgets whether such a key is theirs, as the early
/// handlers of [FocusManager] are of the keys of a keyboard: the keyboard on
/// the screen of the TV mode (DSN-070).
final keyPressFirst = <bool Function(KeyEvent event)>{};

/// A key by both of its names.
typedef KeyPair = (LogicalKeyboardKey, PhysicalKeyboardKey);

/// The key was held long enough, whatever the time between the events: a
/// phone sends «hold OK» as one message (BUG-257).
class WholeHoldEvent extends KeyRepeatEvent {
  const WholeHoldEvent({
    required super.physicalKey,
    required super.logicalKey,
    required super.timeStamp,
  });
}

/// The key is up, but nobody let it go: the gamepad is gone or the window
/// is behind another one. Nothing may be opened by it (BUG-257).
class CancelledKeyUpEvent extends KeyUpEvent {
  const CancelledKeyUpEvent({
    required super.physicalKey,
    required super.logicalKey,
    required super.timeStamp,
    super.deviceType,
  }) : super(synthesized: true);
}

/// Gives [event] to the focused widget first, then to those around it, as
/// Flutter does with a key. True when one of them took it.
bool sendKeyEvent(KeyEvent event) {
  for (final watcher in [...keyPressWatchers]) {
    watcher(event);
  }
  for (final first in [...keyPressFirst]) {
    if (first(event)) return true;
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
bool pressKey(
  LogicalKeyboardKey key,
  PhysicalKeyboardKey physical, {
  KeyEventDeviceType deviceType = KeyEventDeviceType.keyboard,
}) => _press(key, physical, deviceType, hold: false);

/// A whole hold at once: down, held long enough, up.
bool holdKey(LogicalKeyboardKey key, PhysicalKeyboardKey physical) =>
    _press(key, physical, KeyEventDeviceType.keyboard, hold: true);

bool _press(
  LogicalKeyboardKey key,
  PhysicalKeyboardKey physical,
  KeyEventDeviceType deviceType, {
  required bool hold,
}) {
  final down = sendKeyEvent(
    KeyDownEvent(
      physicalKey: physical,
      logicalKey: key,
      timeStamp: Duration.zero,
      deviceType: deviceType,
    ),
  );
  final held =
      hold &&
      sendKeyEvent(
        WholeHoldEvent(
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
      deviceType: deviceType,
    ),
  );
  return down || held || up;
}

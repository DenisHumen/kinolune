// SPDX-License-Identifier: MPL-2.0
//
// BUG-257: a press or a hold of OK on an element that has both. A press
// works on release, a hold as soon as it is long enough.
//
// Some remotes that come through HDMI never say that a key was let go. Such
// a press must not turn into a hold, so time alone is not enough: a hold is
// a key that also repeats. Neither a repeat nor a release came — it was a
// press, a little late; after two of those in a row the device is known and
// its presses work at once.

import 'dart:async';
import 'dart:ui' show KeyEventDeviceType;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';

import '../platform/key_press.dart';

/// How long OK / Select is held to open the context menu (QA-015), as a
/// long press on Android.
const kLongSelect = Duration(milliseconds: 500);

/// A key without a repeat and without a release was a press after this.
/// Longer than [kLongSelect]: a keyboard begins to repeat after 250 ms to
/// 1 s on Windows and 660 ms on X11, and until then a key that is still held
/// looks exactly like one whose release is lost.
const kNoRelease = Duration(milliseconds: 1100);

class KeyHold {
  KeyHold({
    required this.onPress,
    required this.onHold,
    this.after = kLongSelect,
  });

  /// How long a hold is.
  final Duration after;

  final void Function() onPress;
  final void Function() onHold;

  Timer? _timer;
  bool _long = false, _repeated = false;

  /// Presses in a row that ended without a release, by key and device.
  static final _unreleased = <(LogicalKeyboardKey, KeyEventDeviceType), int>{};

  @visibleForTesting
  static void forgetDevices() => _unreleased.clear();

  void handle(KeyEvent e) {
    final device = (e.logicalKey, e.deviceType);
    switch (e) {
      case KeyDownEvent():
        // The one before is still open: its release never came.
        if (_timer != null) _lost(device);
        if ((_unreleased[device] ?? 0) >= 2) {
          onPress();
          return;
        }
        _long = _repeated = false;
        _timer = Timer(after, () {
          _long = true;
          _timer = Timer(kNoRelease - after, () => _lost(device));
          _holdIfHeld();
        });
      case KeyRepeatEvent():
        if (_timer == null) return;
        _repeated = true;
        if (e is WholeHoldEvent) _long = true;
        _holdIfHeld();
      case KeyUpEvent():
        final open = _timer != null;
        cancel();
        // Flutter makes up a release before the next press of a key whose
        // own release is lost: a press, but no proof of a release.
        if (!e.synthesized) {
          _unreleased.remove(device);
        } else if (open && e is! CancelledKeyUpEvent) {
          _unreleased.update(device, (n) => n + 1, ifAbsent: () => 1);
        }
        if (open && e is! CancelledKeyUpEvent) onPress();
    }
  }

  void _holdIfHeld() {
    if (!_long || !_repeated) return;
    cancel();
    onHold();
  }

  void _lost((LogicalKeyboardKey, KeyEventDeviceType) device) {
    cancel();
    _unreleased.update(device, (n) => n + 1, ifAbsent: () => 1);
    onPress();
  }

  /// The element lost focus or is gone.
  void cancel() {
    _timer?.cancel();
    _timer = null;
  }
}

// SPDX-License-Identifier: MPL-2.0
//
// «There was input» of the TV mode (DSN-061), one signal for every device:
// the remote and the keyboard, a gamepad, the phone as a remote, the mouse.
// The idle dim, the idle screen and the walk along a row listen here and
// never ask a device themselves. It only tells; it takes nothing.

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';

import '../platform/key_press.dart';

/// Whose input it was.
enum TvInputSource {
  /// The remote of the TV, a keyboard.
  keys,

  /// A key nobody's keyboard made: a gamepad, the phone as a remote; also
  /// what they do without a key ([TvInputSignal.report]).
  made,

  /// The mouse, a finger.
  pointer,
}

class TvInputSignal extends ChangeNotifier {
  @visibleForTesting
  TvInputSignal();

  static final instance = TvInputSignal();

  /// The input that was told of last; null before the first one.
  TvInputSource? get last => _last;
  TvInputSource? _last;

  int _users = 0;

  /// Listens to the devices until [detach]; every user attaches for itself.
  void attach() {
    if (_users++ > 0) return;
    HardwareKeyboard.instance.addHandler(_onKey);
    keyPressWatchers.add(_onMade);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
  }

  void detach() {
    assert(_users > 0, 'detached more often than attached');
    if (--_users > 0) return;
    HardwareKeyboard.instance.removeHandler(_onKey);
    keyPressWatchers.remove(_onMade);
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
  }

  /// Input that is no key and no pointer: the stick that scrolls the page,
  /// a button of the gamepad with an action of its own, a phone that seeks.
  void report([TvInputSource source = TvInputSource.made]) {
    if (_users == 0) return;
    _last = source;
    notifyListeners();
  }

  bool _onKey(KeyEvent event) {
    report(TvInputSource.keys);
    return false; // Never consumes the key.
  }

  void _onMade(KeyEvent event) {
    // Nobody let go of it: the gamepad is gone.
    if (event is! CancelledKeyUpEvent) report();
  }

  void _onPointer(PointerEvent event) {
    switch (event) {
      case PointerDownEvent() ||
          PointerMoveEvent() ||
          PointerSignalEvent() ||
          PointerPanZoomStartEvent() ||
          PointerPanZoomUpdateEvent():
      // A layout that changes under a mouse at rest is no input.
      case PointerHoverEvent(:final delta) when delta != Offset.zero:
        report(TvInputSource.pointer);
      default:
    }
  }
}

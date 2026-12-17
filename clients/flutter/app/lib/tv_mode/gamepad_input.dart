// SPDX-License-Identifier: MPL-2.0
//
// TV-005: a gamepad on a computer. Android gives it as keys by itself; here
// the plugin reports buttons and sticks, and they become the same keys, so
// every screen that works with a remote works with a gamepad:
//
// * the D-pad and the left stick move (held — they repeat);
// * A — OK, B — Back, Y — the menu of the card, X — play / pause;
// * LB and RB — the section before and after, in the player — the track;
// * LT and RT — back and forward in the player;
// * Start — Settings; the centre button — the TV mode on and off.
//
// Only while the app's window is in front: a game has the gamepad otherwise.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:gamepads/gamepads.dart';

import '../platform/key_press.dart';

/// One change of a button (0 or 1), a trigger (0…1) or a stick (−1…1).
@immutable
class PadInput {
  const PadInput.button(GamepadButton this.button, this.value) : axis = null;
  const PadInput.axis(GamepadAxis this.axis, this.value) : button = null;

  final GamepadButton? button;
  final GamepadAxis? axis;
  final double value;
}

/// What the plugin reports, in our words.
Stream<PadInput> systemPadInput() => Gamepads.normalizedEvents
    .map(
      (e) => e.button != null
          ? PadInput.button(e.button!, e.value)
          : PadInput.axis(e.axis!, e.value),
    )
    .handleError((Object e) => debugPrint('Gamepad: $e'));

/// What does not become a key.
abstract class PadActions {
  /// [by] −1 or 1: the section before or after.
  void section(int by);
  void settings();

  /// Music, while no video is open.
  void playPause();
  void toggleTvMode();

  /// The video player is open.
  bool get playing;
}

class GamepadInput {
  GamepadInput({required this.actions, this._input, this.focused});

  final PadActions actions;
  final Stream<PadInput>? _input;

  /// Whether the window is in front; by default the app's lifecycle.
  final bool Function()? focused;

  StreamSubscription<PadInput>? _sub;
  Timer? _repeat;
  (LogicalKeyboardKey, PhysicalKeyboardKey)? _held;
  final _stick = <GamepadAxis, double>{};
  final _pressed = <Object>{};

  static const firstRepeat = Duration(milliseconds: 420);
  static const nextRepeat = Duration(milliseconds: 110);

  /// The stick counts from here and stops counting a little closer to the
  /// middle, so that it does not tremble on the edge.
  static const _press = .6, _release = .4;

  static const _left = (
    LogicalKeyboardKey.arrowLeft,
    PhysicalKeyboardKey.arrowLeft,
  );
  static const _right = (
    LogicalKeyboardKey.arrowRight,
    PhysicalKeyboardKey.arrowRight,
  );
  static const _up = (LogicalKeyboardKey.arrowUp, PhysicalKeyboardKey.arrowUp);
  static const _down = (
    LogicalKeyboardKey.arrowDown,
    PhysicalKeyboardKey.arrowDown,
  );

  void start() => _sub ??= (_input ?? systemPadInput()).listen(_on);

  void stop() {
    _letGo();
    unawaited(_sub?.cancel());
    _sub = null;
  }

  bool get _front =>
      focused?.call() ??
      switch (WidgetsBinding.instance.lifecycleState) {
        null || AppLifecycleState.resumed => true,
        _ => false,
      };

  void _on(PadInput e) {
    if (!_front) {
      _letGo();
      return;
    }
    if (e.axis case final axis?) return _axis(axis, e.value);
    final button = e.button!;
    final arrow = switch (button) {
      GamepadButton.dpadLeft => _left,
      GamepadButton.dpadRight => _right,
      GamepadButton.dpadUp => _up,
      GamepadButton.dpadDown => _down,
      _ => null,
    };
    final down = e.value >= .5;
    if (arrow != null) {
      down ? _hold(arrow) : _letGo(arrow);
      return;
    }
    if (down) {
      if (_pressed.add(button)) _button(button);
    } else {
      _pressed.remove(button);
    }
  }

  void _button(GamepadButton button) {
    switch (button) {
      case GamepadButton.a:
        pressKey(
          LogicalKeyboardKey.gameButtonA,
          PhysicalKeyboardKey.gameButtonA,
        );
      case GamepadButton.b:
        pressKey(
          LogicalKeyboardKey.gameButtonB,
          PhysicalKeyboardKey.gameButtonB,
        );
      case GamepadButton.y:
        pressKey(
          LogicalKeyboardKey.gameButtonY,
          PhysicalKeyboardKey.gameButtonY,
        );
      case GamepadButton.x when !actions.playing:
        actions.playPause();
      case GamepadButton.x:
        pressKey(
          LogicalKeyboardKey.mediaPlayPause,
          PhysicalKeyboardKey.mediaPlayPause,
        );
      case GamepadButton.leftBumper:
        _bumper(-1);
      case GamepadButton.rightBumper:
        _bumper(1);
      case GamepadButton.leftTrigger:
        _trigger(-1);
      case GamepadButton.rightTrigger:
        _trigger(1);
      case GamepadButton.start:
        if (!actions.playing) actions.settings();
      case GamepadButton.home:
        actions.toggleTvMode();
      default:
        break;
    }
  }

  void _bumper(int by) {
    if (!actions.playing) return actions.section(by);
    by < 0
        ? pressKey(
            LogicalKeyboardKey.mediaTrackPrevious,
            PhysicalKeyboardKey.mediaTrackPrevious,
          )
        : pressKey(
            LogicalKeyboardKey.mediaTrackNext,
            PhysicalKeyboardKey.mediaTrackNext,
          );
  }

  void _trigger(int by) {
    if (!actions.playing) return;
    by < 0
        ? pressKey(
            LogicalKeyboardKey.mediaRewind,
            PhysicalKeyboardKey.mediaRewind,
          )
        : pressKey(
            LogicalKeyboardKey.mediaFastForward,
            PhysicalKeyboardKey.mediaFastForward,
          );
  }

  void _axis(GamepadAxis axis, double value) {
    switch (axis) {
      case GamepadAxis.leftTrigger || GamepadAxis.rightTrigger:
        if (value >= _press) {
          if (_pressed.add(axis)) {
            _trigger(axis == GamepadAxis.leftTrigger ? -1 : 1);
          }
        } else if (value < _release) {
          _pressed.remove(axis);
        }
      case GamepadAxis.leftStickX || GamepadAxis.leftStickY:
        _stick[axis] = value;
        _moveStick();
      default:
        break;
    }
  }

  void _moveStick() {
    final x = _stick[GamepadAxis.leftStickX] ?? 0;
    final y = _stick[GamepadAxis.leftStickY] ?? 0;
    final far = x.abs() > y.abs() ? x.abs() : y.abs();
    final arrow = x.abs() > y.abs()
        ? (x < 0 ? _left : _right)
        : (y < 0 ? _down : _up);
    if (far >= _press) {
      if (_held != arrow) _hold(arrow);
    } else if (far < _release) {
      _letGo();
    }
  }

  void _hold((LogicalKeyboardKey, PhysicalKeyboardKey) arrow) {
    _letGo();
    _held = arrow;
    sendKeyEvent(
      KeyDownEvent(
        logicalKey: arrow.$1,
        physicalKey: arrow.$2,
        timeStamp: Duration.zero,
      ),
    );
    _repeat = Timer(firstRepeat, () => _again(arrow));
  }

  void _again((LogicalKeyboardKey, PhysicalKeyboardKey) arrow) {
    if (!_front) return _letGo();
    sendKeyEvent(
      KeyRepeatEvent(
        logicalKey: arrow.$1,
        physicalKey: arrow.$2,
        timeStamp: Duration.zero,
      ),
    );
    _repeat = Timer(nextRepeat, () => _again(arrow));
  }

  /// Lets [arrow] go, or whatever is held.
  void _letGo([(LogicalKeyboardKey, PhysicalKeyboardKey)? arrow]) {
    final held = _held;
    if (held == null || (arrow != null && arrow != held)) return;
    _repeat?.cancel();
    _repeat = null;
    _held = null;
    sendKeyEvent(
      KeyUpEvent(
        logicalKey: held.$1,
        physicalKey: held.$2,
        timeStamp: Duration.zero,
      ),
    );
  }
}

// SPDX-License-Identifier: MPL-2.0
//
// TV-005: a gamepad on a computer. Android gives it as keys by itself; here
// the plugin reports buttons and sticks, and they become the same keys, so
// every screen that works with a remote works with a gamepad:
//
// * the D-pad and the left stick move (held — they repeat, faster after a
//   second);
// * A — OK, held — the menu of the card; B — Back;
// * X — the menu of the card, where there is none — the music; in the
//   player — play / pause;
// * Y — Search;
// * LB and RB — the section before and after, in the player — the chapter;
// * LT and RT — back and forward in the player, held — on and on;
// * the right stick scrolls the page, the focus stays;
// * Start — Settings; View held — the TV mode on and off, the centre button
//   too where the system gives it (Windows does not).
//
// BUG-257: a button is a real key: down, repeated, up. A gamepad that is
// gone and a window that is no longer in front let go of everything.
//
// Only while the app's window is in front: a game has the gamepad otherwise.

import 'dart:async';
import 'dart:ui' show KeyEventDeviceType;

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

/// A gamepad was unplugged, ran out of power or went out of reach. No
/// button of it is reported as let go.
Stream<void> systemPadLost() => Gamepads.onDisconnected.handleError(
  (Object e) => debugPrint('Gamepad: $e'),
);

/// What does not become a key.
abstract class PadActions {
  /// [by] −1 or 1: the section before or after.
  void section(int by);
  void settings();
  void search();

  /// Music, while no video is open.
  void playPause();
  void toggleTvMode();

  /// Back that nothing under the focus took.
  void back();

  /// Moves the page by [by] points, down when positive.
  void scroll(double by);

  /// The video player is open.
  bool get playing;
}

/// A key that is down.
class _Held {
  _Held(this.key);

  final KeyPair key;
  Duration time = Duration.zero;
  Timer? timer;
}

class GamepadInput {
  GamepadInput({required this.actions, this._input, this._lost, this.focused});

  final PadActions actions;
  final Stream<PadInput>? _input;
  final Stream<void>? _lost;

  /// Whether the window is in front; by default the app's lifecycle.
  final bool Function()? focused;

  StreamSubscription<PadInput>? _sub;
  StreamSubscription<void>? _lostSub;
  AppLifecycleListener? _lifecycle;

  /// What is held, by the button; the D-pad and the stick are one, [_move].
  final _held = <Object, _Held>{};
  static const _move = #move;

  final _stick = <GamepadAxis, double>{};
  final _pressed = <Object>{};
  Timer? _view;
  Timer? _scroll;

  static const firstRepeat = Duration(milliseconds: 400);
  static const nextRepeat = Duration(milliseconds: 110);

  /// An arrow held for [fastAfter] goes on this fast; not in the player,
  /// where each one is a seek.
  static const fastRepeat = Duration(milliseconds: 60);
  static const fastAfter = Duration(seconds: 1);

  /// How long View is held.
  static const viewHold = Duration(milliseconds: 800);

  /// The triggers count from here and stop counting a little closer to the
  /// middle, so that they do not tremble on the edge.
  static const _press = .6, _release = .4;

  /// The same of the sticks: within it the stick is at rest.
  static const _stickPress = .35, _stickRelease = .25;

  /// How much further the other axis has to be for the arrow to change.
  static const _turn = 1.2;

  /// Points a second with the right stick all the way.
  static const _scrollSpeed = 1100.0;
  static const _scrollTick = Duration(milliseconds: 16);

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

  void start() {
    if (_sub != null) return;
    _sub = (_input ?? systemPadInput()).listen(_on);
    // Its own input comes with its own losses.
    final lost = _lost ?? (_input == null ? systemPadLost() : null);
    _lostSub = lost?.listen((_) => _letAllGo());
    // Behind another window the buttons may not be reported at all.
    _lifecycle = AppLifecycleListener(
      onStateChange: (_) {
        if (!_front) _letAllGo();
      },
    );
  }

  void stop() {
    _letAllGo();
    unawaited(_sub?.cancel());
    unawaited(_lostSub?.cancel());
    _lifecycle?.dispose();
    _sub = null;
    _lostSub = null;
    _lifecycle = null;
  }

  bool get _front =>
      focused?.call() ??
      switch (WidgetsBinding.instance.lifecycleState) {
        null || AppLifecycleState.resumed => true,
        _ => false,
      };

  void _on(PadInput e) {
    if (!_front) return _letAllGo();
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
      if (down) {
        _hold(_move, arrow);
      } else if (_held[_move]?.key == arrow) {
        _letGo(_move);
      }
      return;
    }
    if (down) {
      if (_pressed.add(button)) _button(button);
    } else {
      _pressed.remove(button);
      if (button == GamepadButton.back) _view?.cancel();
      _letGo(button);
    }
  }

  void _button(GamepadButton button) {
    switch (button) {
      case GamepadButton.a:
        _hold(button, (
          LogicalKeyboardKey.gameButtonA,
          PhysicalKeyboardKey.gameButtonA,
        ));
      case GamepadButton.b:
        final taken = _hold(button, (
          LogicalKeyboardKey.gameButtonB,
          PhysicalKeyboardKey.gameButtonB,
        ));
        if (!taken) actions.back();
      case GamepadButton.x when !actions.playing:
        final menu = _tap((
          LogicalKeyboardKey.gameButtonX,
          PhysicalKeyboardKey.gameButtonX,
        ));
        if (!menu) actions.playPause();
      case GamepadButton.x:
        _tap((
          LogicalKeyboardKey.mediaPlayPause,
          PhysicalKeyboardKey.mediaPlayPause,
        ));
      case GamepadButton.y:
        if (!actions.playing) actions.search();
      case GamepadButton.leftBumper:
        _bumper(-1);
      case GamepadButton.rightBumper:
        _bumper(1);
      case GamepadButton.leftTrigger:
        _trigger(button, -1);
      case GamepadButton.rightTrigger:
        _trigger(button, 1);
      case GamepadButton.start:
        if (!actions.playing) actions.settings();
      case GamepadButton.back:
        _view?.cancel();
        _view = Timer(viewHold, () {
          if (_front) actions.toggleTvMode();
        });
      case GamepadButton.home:
        actions.toggleTvMode();
      default:
        break;
    }
  }

  void _bumper(int by) {
    if (!actions.playing) return actions.section(by);
    _tap(
      by < 0
          ? (
              LogicalKeyboardKey.mediaTrackPrevious,
              PhysicalKeyboardKey.mediaTrackPrevious,
            )
          : (
              LogicalKeyboardKey.mediaTrackNext,
              PhysicalKeyboardKey.mediaTrackNext,
            ),
    );
  }

  void _trigger(Object source, int by) {
    if (!actions.playing) return;
    _hold(
      source,
      by < 0
          ? (LogicalKeyboardKey.mediaRewind, PhysicalKeyboardKey.mediaRewind)
          : (
              LogicalKeyboardKey.mediaFastForward,
              PhysicalKeyboardKey.mediaFastForward,
            ),
    );
  }

  void _axis(GamepadAxis axis, double value) {
    switch (axis) {
      case GamepadAxis.leftTrigger || GamepadAxis.rightTrigger:
        if (value >= _press) {
          if (_pressed.add(axis)) {
            _trigger(axis, axis == GamepadAxis.leftTrigger ? -1 : 1);
          }
        } else if (value < _release) {
          _pressed.remove(axis);
          _letGo(axis);
        }
      case GamepadAxis.leftStickX || GamepadAxis.leftStickY:
        _stick[axis] = value;
        _moveStick();
      case GamepadAxis.rightStickY:
        _stick[axis] = value;
        if (value.abs() >= _stickPress) {
          _scroll ??= Timer.periodic(_scrollTick, (_) => _scrollOn());
        }
      default:
        break;
    }
  }

  void _moveStick() {
    final x = _stick[GamepadAxis.leftStickX] ?? 0;
    final y = _stick[GamepadAxis.leftStickY] ?? 0;
    final held = _held[_move]?.key;
    // Near the diagonal the arrow that is held stays.
    final across = switch (held) {
      _left || _right => x.abs() * _turn >= y.abs(),
      _up || _down => x.abs() > y.abs() * _turn,
      _ => x.abs() > y.abs(),
    };
    final far = x.abs() > y.abs() ? x.abs() : y.abs();
    if (far >= _stickPress) {
      final arrow = across ? (x < 0 ? _left : _right) : (y < 0 ? _down : _up);
      if (held != arrow) _hold(_move, arrow);
    } else if (far < _stickRelease) {
      _letGo(_move);
    }
  }

  void _scrollOn() {
    if (!_front) return _letAllGo();
    final y = _stick[GamepadAxis.rightStickY] ?? 0;
    if (y.abs() < _stickPress || actions.playing) {
      _scroll?.cancel();
      _scroll = null;
      return;
    }
    // Slow from the edge of the rest zone, so a page can be read.
    final part = (y.abs() - _stickPress) / (1 - _stickPress);
    actions.scroll(
      -y.sign *
          (.1 + .9 * part) *
          _scrollSpeed *
          _scrollTick.inMilliseconds /
          1000,
    );
  }

  /// Down and up at once: nothing is held on this button.
  bool _tap(KeyPair key) =>
      pressKey(key.$1, key.$2, deviceType: KeyEventDeviceType.gamepad);

  /// Presses [key] and repeats it until [source] is let go. True when
  /// something took it.
  bool _hold(Object source, KeyPair key) {
    _letGo(source);
    final held = _held[source] = _Held(key);
    held.timer = Timer(firstRepeat, () => _again(source, held, firstRepeat));
    return sendKeyEvent(
      KeyDownEvent(
        logicalKey: key.$1,
        physicalKey: key.$2,
        timeStamp: Duration.zero,
        deviceType: KeyEventDeviceType.gamepad,
      ),
    );
  }

  void _again(Object source, _Held held, Duration waited) {
    if (!_front) return _letAllGo();
    held.time += waited;
    final next = source == _move && held.time >= fastAfter && !actions.playing
        ? fastRepeat
        : nextRepeat;
    held.timer = Timer(next, () => _again(source, held, next));
    sendKeyEvent(
      KeyRepeatEvent(
        logicalKey: held.key.$1,
        physicalKey: held.key.$2,
        timeStamp: Duration.zero,
        deviceType: KeyEventDeviceType.gamepad,
      ),
    );
  }

  /// Lets go of what [source] holds; [cancelled]: not the person did.
  void _letGo(Object source, {bool cancelled = false}) {
    final held = _held.remove(source);
    if (held == null) return;
    held.timer?.cancel();
    sendKeyEvent(
      cancelled
          ? CancelledKeyUpEvent(
              logicalKey: held.key.$1,
              physicalKey: held.key.$2,
              timeStamp: Duration.zero,
              deviceType: KeyEventDeviceType.gamepad,
            )
          : KeyUpEvent(
              logicalKey: held.key.$1,
              physicalKey: held.key.$2,
              timeStamp: Duration.zero,
              deviceType: KeyEventDeviceType.gamepad,
            ),
    );
  }

  void _letAllGo() {
    _view?.cancel();
    _scroll?.cancel();
    _scroll = null;
    _pressed.clear();
    _stick.clear();
    for (final source in _held.keys.toList()) {
      _letGo(source, cancelled: true);
    }
  }
}

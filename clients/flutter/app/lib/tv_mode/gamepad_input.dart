// SPDX-License-Identifier: MPL-2.0
//
// TV-005: a gamepad on a computer. Android gives it as keys by itself; here
// the plugin reports buttons and sticks, and they become the same keys, so
// every screen that works with a remote works with a gamepad:
//
// * the D-pad and the left stick move (held — they repeat, faster after a
//   second);
// * A — OK, held — the menu of the card; B — Back; the other way round for
//   who is used to that (DSN-073);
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
// gone lets go of what it held, a window that is no longer in front of
// everything. Each gamepad and, on it, the D-pad and the stick are apart: a
// stick at rest never stops sending tiny changes.
//
// Only while the app's window is in front: a game has the gamepad otherwise.

import 'dart:async';
import 'dart:ui' show KeyEventDeviceType;

import 'package:flutter/rendering.dart' show RendererBinding;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:gamepads/gamepads.dart';

import '../platform/key_press.dart';
import 'gamepad_battery.dart';
import 'tv_input_signal.dart';

/// One change of a button (0 or 1), a trigger (0…1) or a stick (−1…1).
@immutable
class PadInput {
  const PadInput.button(
    GamepadButton this.button,
    this.value, {
    this.gamepad = '',
  }) : axis = null;
  const PadInput.axis(GamepadAxis this.axis, this.value, {this.gamepad = ''})
    : button = null;

  /// Which gamepad, by the system's name for it.
  final String gamepad;
  final GamepadButton? button;
  final GamepadAxis? axis;
  final double value;
}

/// What the plugin reports, in our words.
Stream<PadInput> systemPadInput() => Gamepads.normalizedEvents
    .map(
      (e) => e.button != null
          ? PadInput.button(e.button!, e.value, gamepad: e.gamepadId)
          : PadInput.axis(e.axis!, e.value, gamepad: e.gamepadId),
    )
    .handleError((Object e) => debugPrint('Gamepad: $e'));

/// A gamepad was unplugged, ran out of power or went out of reach. No
/// button of it is reported as let go. Gives [PadInput.gamepad].
Stream<String> systemPadLost() => Gamepads.onDisconnected
    .map((e) => e.gamepadId)
    .handleError((Object e) => debugPrint('Gamepad: $e'));

/// A gamepad was connected. One that was there before the app is told of too,
/// at once.
Stream<void> systemPadFound() => Gamepads.onConnected
    .map<void>((_) {})
    .handleError((Object e) => debugPrint('Gamepad: $e'));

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

  /// «OK» is the right button and Back the lower one (DSN-073).
  bool get okRight;

  /// A gamepad was connected while the app runs.
  void padFound();

  /// A gamepad that was used is gone; [drove]: the last thing the person
  /// pressed was on it.
  void padLost({required bool drove});

  /// The battery of a gamepad that is used runs out.
  void padLow();
}

/// A gamepad is in the hands: it was what the person pressed last (DSN-068).
/// The signs of the buttons on the screen follow it.
final gamepadDrives = ValueNotifier<bool>(false);

/// A key that is down.
class _Held {
  _Held(this.key, this.gamepad, {this.stick = false});

  final KeyPair key;

  /// Who holds it: a gamepad and, for an arrow, its stick or its D-pad.
  final String gamepad;
  final bool stick;
  Duration time = Duration.zero;
  Timer? timer;
}

/// What one gamepad says.
class _Pad {
  _Pad(this.id);

  final String id;
  final stick = <GamepadAxis, double>{};

  /// Buttons and triggers that are down.
  final pressed = <Object>{};

  /// What «A» and «B» were when they went down: the setting may change under
  /// the thumb.
  final meant = <GamepadButton, GamepadButton>{};
  Timer? view;
}

class GamepadInput {
  GamepadInput({
    required this.actions,
    this._input,
    this._lost,
    this._runsOut,
    this._found,
    this.focused,
    this.now = DateTime.now,
  });

  final PadActions actions;
  final Stream<PadInput>? _input;
  final Stream<String>? _lost;
  final Stream<void>? _found;

  /// Whether the battery of some gamepad runs out; null: the system tells,
  /// unless the input is a test's.
  final Future<bool> Function()? _runsOut;

  /// Whether the window is in front; by default the app's lifecycle.
  final bool Function()? focused;

  StreamSubscription<PadInput>? _sub;
  StreamSubscription<String>? _lostSub;
  StreamSubscription<void>? _foundSub;
  final DateTime Function() now;
  AppLifecycleListener? _lifecycle;

  /// What is held, by the button. There is one arrow at a time, [_move]; only
  /// who pressed it lets go of it.
  final _held = <Object, _Held>{};
  static const _move = #move;

  final _pads = <String, _Pad>{};

  /// The gamepad whose button was pressed last, and all that were used: a
  /// stick at rest trembles on one that nobody holds.
  String? _latest;
  final _used = <String>{};
  Timer? _scroll;

  /// Asks for the battery from the first press on.
  Timer? _battery;

  /// Answers «low» in a row: a gamepad that has just come may say so first and
  /// think better of it, so the second one counts.
  int _low = 0;

  /// How often the battery is asked for.
  static const batteryEvery = Duration(minutes: 2);

  /// The system tells of gamepads that were there all along within this time.
  static const alreadyThere = Duration(seconds: 5);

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
  static const _triggerPress = .6, _triggerRelease = .4;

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

  void _otherInput() {
    if (TvInputSignal.instance.last
        case TvInputSource.keys || TvInputSource.pointer) {
      gamepadDrives.value = false;
    }
  }

  void start() {
    if (_sub != null) return;
    TvInputSignal.instance.addListener(_otherInput);
    _sub = (_input ?? systemPadInput()).listen(_on);
    // Its own input comes with its own losses.
    final lost = _lost ?? (_input == null ? systemPadLost() : null);
    _lostSub = lost?.listen((gamepad) {
      _padLost(gamepad);
      if (!_used.remove(gamepad)) return;
      if (_used.isEmpty) {
        _battery?.cancel();
        _battery = null;
        _low = 0;
      }
      // The remote or the phone may have taken over since.
      final drove =
          _latest == gamepad &&
          TvInputSignal.instance.last != TvInputSource.keys &&
          TvInputSignal.instance.last != TvInputSource.pointer;
      if (_latest == gamepad) gamepadDrives.value = false;
      actions.padLost(drove: drove);
    });
    final started = now();
    final found = _found ?? (_input == null ? systemPadFound() : null);
    _foundSub = found?.listen((_) {
      // Behind another window it is for a game.
      if (_front && now().difference(started) >= alreadyThere) {
        actions.padFound();
      }
    });
    // Behind another window the buttons may not be reported at all.
    _lifecycle = AppLifecycleListener(
      onStateChange: (_) {
        if (!_front) _letAllGo();
      },
    );
  }

  void stop() {
    _letAllGo();
    _battery?.cancel();
    _battery = null;
    TvInputSignal.instance.removeListener(_otherInput);
    gamepadDrives.value = false;
    unawaited(_sub?.cancel());
    unawaited(_lostSub?.cancel());
    unawaited(_foundSub?.cancel());
    _foundSub = null;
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

  /// BUG-407: a gamepad may speak as soon as it is listened to, before the
  /// first frame. Nothing has a place on the screen yet, so an arrow has
  /// nowhere to go, and nobody has seen what a button would press.
  static bool get _laidOut => RendererBinding.instance.renderViews.any(
    (view) => view.child?.hasSize ?? false,
  );

  void _on(PadInput e) {
    if (!_laidOut) return;
    if (!_front) return _letAllGo();
    final pad = _pads.putIfAbsent(e.gamepad, () => _Pad(e.gamepad));
    if (e.axis case final axis?) return _axis(pad, axis, e.value);
    final button = _meant(pad, e.button!, down: e.value >= .5);
    final arrow = switch (button) {
      GamepadButton.dpadLeft => _left,
      GamepadButton.dpadRight => _right,
      GamepadButton.dpadUp => _up,
      GamepadButton.dpadDown => _down,
      _ => null,
    };
    final down = e.value >= .5;
    if (arrow != null) {
      final held = _held[_move];
      final own = held != null && held.gamepad == pad.id && !held.stick;
      if (down) {
        // One gamepad that the system shows as two presses once.
        if (held?.key != arrow || own) _hold(_move, arrow, pad);
      } else if (own && held.key == arrow) {
        _letGo(_move);
      }
      return;
    }
    if (down) {
      if (_press(pad, button)) _button(pad, button);
    } else {
      pad.pressed.remove(button);
      if (button == GamepadButton.back) pad.view?.cancel();
      _letGoOf(pad, button);
    }
  }

  GamepadButton _meant(_Pad pad, GamepadButton button, {required bool down}) {
    if (button != GamepadButton.a && button != GamepadButton.b) return button;
    final now = !actions.okRight
        ? button
        : button == GamepadButton.a
        ? GamepadButton.b
        : GamepadButton.a;
    return down
        ? pad.meant.putIfAbsent(button, () => now)
        : pad.meant.remove(button) ?? now;
  }

  /// Notes that [control] is down on [pad]. True when it was not, there and
  /// on any other gamepad: a key is down once, as on a keyboard.
  bool _press(_Pad pad, Object control) {
    final first = !_pads.values.any((p) => p.pressed.contains(control));
    pad.pressed.add(control);
    _use(pad);
    return first;
  }

  void _use(_Pad pad) {
    _latest = pad.id;
    _used.add(pad.id);
    gamepadDrives.value = true;
    final ask = _runsOut ?? (_input == null ? systemPadRunsOut : null);
    if (ask == null || _battery != null) return;
    _battery = Timer.periodic(batteryEvery, (_) => unawaited(_askBattery(ask)));
    unawaited(_askBattery(ask));
  }

  /// Said once, and again only after the battery was changed.
  Future<void> _askBattery(Future<bool> Function() ask) async {
    final low = await ask();
    if (_battery == null) return;
    _low = low ? _low + 1 : 0;
    if (_low == 2) actions.padLow();
  }

  void _button(_Pad pad, GamepadButton button) {
    switch (button) {
      case GamepadButton.a:
        _hold(button, (
          LogicalKeyboardKey.gameButtonA,
          PhysicalKeyboardKey.gameButtonA,
        ), pad);
      case GamepadButton.b:
        final taken = _hold(button, (
          LogicalKeyboardKey.gameButtonB,
          PhysicalKeyboardKey.gameButtonB,
        ), pad);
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
        _trigger(pad, button, -1);
      case GamepadButton.rightTrigger:
        _trigger(pad, button, 1);
      case GamepadButton.start:
        actions.settings();
      case GamepadButton.back:
        pad.view?.cancel();
        pad.view = Timer(viewHold, () {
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

  /// Rewinds the film; over a wall of posters it is the next mark (DSN-066).
  void _trigger(_Pad pad, Object source, int by) {
    _hold(
      source,
      by < 0
          ? (LogicalKeyboardKey.mediaRewind, PhysicalKeyboardKey.mediaRewind)
          : (
              LogicalKeyboardKey.mediaFastForward,
              PhysicalKeyboardKey.mediaFastForward,
            ),
      pad,
    );
  }

  void _axis(_Pad pad, GamepadAxis axis, double value) {
    switch (axis) {
      case GamepadAxis.leftTrigger || GamepadAxis.rightTrigger:
        if (value >= _triggerPress) {
          if (_press(pad, axis)) {
            _trigger(pad, axis, axis == GamepadAxis.leftTrigger ? -1 : 1);
          }
        } else if (value < _triggerRelease) {
          pad.pressed.remove(axis);
          _letGoOf(pad, axis);
        }
      case GamepadAxis.leftStickX || GamepadAxis.leftStickY:
        pad.stick[axis] = value;
        _moveStick(pad);
      case GamepadAxis.rightStickY:
        pad.stick[axis] = value;
        if (value.abs() >= _stickPress) {
          _scroll ??= Timer.periodic(_scrollTick, (_) => _scrollOn());
        }
      default:
        break;
    }
  }

  void _moveStick(_Pad pad) {
    final move = _held[_move];
    // The arrow of a D-pad or of another gamepad is not the stick's to take
    // or to let go of.
    if (move != null && !(move.stick && move.gamepad == pad.id)) return;
    final x = pad.stick[GamepadAxis.leftStickX] ?? 0;
    final y = pad.stick[GamepadAxis.leftStickY] ?? 0;
    final held = move?.key;
    // Near the diagonal the arrow that is held stays.
    final across = switch (held) {
      _left || _right => x.abs() * _turn >= y.abs(),
      _up || _down => x.abs() > y.abs() * _turn,
      _ => x.abs() > y.abs(),
    };
    final far = x.abs() > y.abs() ? x.abs() : y.abs();
    if (far >= _stickPress) {
      final arrow = across ? (x < 0 ? _left : _right) : (y < 0 ? _down : _up);
      if (held != arrow) _hold(_move, arrow, pad, stick: true);
    } else if (far < _stickRelease) {
      _letGo(_move);
    }
  }

  void _scrollOn() {
    if (!_front) return _letAllGo();
    // The stick that is furthest from the middle.
    final y = _pads.values
        .map((p) => p.stick[GamepadAxis.rightStickY] ?? 0.0)
        .fold(0.0, (a, b) => b.abs() > a.abs() ? b : a);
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
  bool _hold(Object source, KeyPair key, _Pad pad, {bool stick = false}) {
    _use(pad);
    _letGo(source);
    final held = _held[source] = _Held(key, pad.id, stick: stick);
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

  /// Lets go of [source] if it is [pad] that holds it.
  void _letGoOf(_Pad pad, Object source) {
    if (_held[source]?.gamepad == pad.id) _letGo(source);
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

  /// [gamepad] is gone; what the others hold goes on.
  void _padLost(String gamepad) {
    _pads.remove(gamepad)?.view?.cancel();
    for (final MapEntry(key: source, value: held) in _held.entries.toList()) {
      if (held.gamepad == gamepad) _letGo(source, cancelled: true);
    }
  }

  void _letAllGo() {
    for (final gamepad in _pads.keys.toList()) {
      _padLost(gamepad);
    }
    _scroll?.cancel();
    _scroll = null;
  }
}

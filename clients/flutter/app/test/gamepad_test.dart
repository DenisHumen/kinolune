// SPDX-License-Identifier: MPL-2.0
//
// TV-005, BUG-257: what a gamepad on a computer becomes. A button is a real
// key (down, repeated, up); a gamepad that is gone and a window that is
// behind another one let go of everything and open nothing.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gamepads/gamepads.dart' show GamepadAxis, GamepadButton;
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/platform/key_press.dart';
import 'package:kinolune/tv_mode/gamepad_input.dart';
import 'package:kinolune/tv_mode/tv_input_signal.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:kinolune/widgets/tv_focus.dart';
import 'package:material_ui/material_ui.dart';

class _Actions implements PadActions {
  _Actions({this.playing = false});

  @override
  bool playing;
  final calls = <String>[];
  double scrolled = 0;

  @override
  void section(int by) => calls.add('section $by');
  @override
  void settings() => calls.add('settings');
  @override
  void search() => calls.add('search');
  @override
  void playPause() => calls.add('playPause');
  @override
  void toggleTvMode() => calls.add('tv');
  @override
  void back() => calls.add('back');
  @override
  bool okRight = false;
  @override
  void padFound() => calls.add('found');
  @override
  void padLost({required bool drove}) => calls.add('lost $drove');
  @override
  void padLow() => calls.add('low');
  @override
  void scroll(double by) => scrolled += by;
}

void main() {
  late StreamController<PadInput> pad;
  late StreamController<String> lost;
  late StreamController<void> found;
  var now = DateTime(2027);
  late GamepadInput input;
  late List<String> keys;
  late _Actions actions;
  var front = true, take = true, low = false;

  void down(GamepadButton b, [String id = '']) =>
      pad.add(PadInput.button(b, 1, gamepad: id));
  void up(GamepadButton b, [String id = '']) =>
      pad.add(PadInput.button(b, 0, gamepad: id));
  void axis(GamepadAxis a, double v, [String id = '']) =>
      pad.add(PadInput.axis(a, v, gamepad: id));
  int count(String key) => keys.where((k) => k == key).length;

  void listen({bool playing = false}) {
    front = true;
    low = false;
    actions = _Actions(playing: playing);
    pad = StreamController<PadInput>.broadcast(sync: true);
    lost = StreamController<String>.broadcast(sync: true);
    found = StreamController<void>.broadcast(sync: true);
    input = GamepadInput(
      actions: actions,
      input: pad.stream,
      lost: lost.stream,
      runsOut: () async => low,
      found: found.stream,
      now: () => now,
      focused: () => front,
    )..start();
    addTearDown(input.stop);
  }

  Future<void> start(WidgetTester t, {bool playing = false}) async {
    take = true;
    keys = [];
    listen(playing: playing);
    await t.pumpWidget(
      Focus(
        autofocus: true,
        onKeyEvent: (_, e) {
          final kind = switch (e) {
            KeyDownEvent() => '+',
            KeyRepeatEvent() => '=',
            CancelledKeyUpEvent() => 'x',
            _ => '-',
          };
          keys.add('$kind${e.logicalKey.keyLabel}');
          return take ? KeyEventResult.handled : KeyEventResult.ignored;
        },
        child: const SizedBox(),
      ),
    );
    await t.pump();
  }

  // DSN-068: the signs of the buttons follow what the person holds.
  testWidgets('the screen knows whether a gamepad is in the hands', (t) async {
    TvInputSignal.instance.attach();
    addTearDown(TvInputSignal.instance.detach);
    await start(t);
    expect(gamepadDrives.value, isFalse);
    down(GamepadButton.a);
    up(GamepadButton.a);
    await t.pump();
    expect(gamepadDrives.value, isTrue);
    // The remote or the keyboard takes over.
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    expect(gamepadDrives.value, isFalse);
    down(GamepadButton.dpadDown, 'one');
    up(GamepadButton.dpadDown, 'one');
    await t.pump();
    down(GamepadButton.a, 'one');
    up(GamepadButton.a, 'one');
    await t.pump();
    expect(gamepadDrives.value, isTrue);
    // It ran out of power.
    lost.add('one');
    await t.pump();
    expect(gamepadDrives.value, isFalse);
  });

  testWidgets('DSN-073: «OK» is the right button for who wants it', (t) async {
    await start(t);
    actions.okRight = true;
    down(GamepadButton.b);
    // The setting changes under the thumb: what went down comes up.
    actions.okRight = false;
    up(GamepadButton.b);
    await t.pump();
    final ok = LogicalKeyboardKey.gameButtonA.keyLabel;
    final back = LogicalKeyboardKey.gameButtonB.keyLabel;
    expect(keys, ['+$ok', '-$ok']);
    keys.clear();
    actions.okRight = true;
    down(GamepadButton.a);
    up(GamepadButton.a);
    await t.pump();
    expect(keys, ['+$back', '-$back']);
  });

  testWidgets('DSN-073: a gamepad that was there all along is not new', (
    t,
  ) async {
    await start(t);
    found.add(null);
    expect(actions.calls, isEmpty);
    now = now.add(GamepadInput.alreadyThere);
    // Behind a game.
    front = false;
    found.add(null);
    expect(actions.calls, isEmpty);
    front = true;
    found.add(null);
    expect(actions.calls, ['found']);
  });

  // BUG-407: the app listens while its widgets are made; the first of them
  // get a place only with the first frame.
  testWidgets('a gamepad that speaks before the first frame breaks nothing', (
    t,
  ) async {
    listen();
    final nodes = [FocusNode(), FocusNode()];
    for (final node in nodes) {
      addTearDown(node.dispose);
    }
    t.binding.attachRootWidget(
      t.binding.wrapWithDefaultView(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Shortcuts(
            shortcuts: WidgetsApp.defaultShortcuts,
            child: Actions(
              actions: WidgetsApp.defaultActions,
              child: FocusTraversalGroup(
                child: Row(
                  children: [
                    for (final node in nodes)
                      FittedBox(
                        child: Focus(
                          focusNode: node,
                          child: const SizedBox(width: 50, height: 50),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    // Built, as runApp does, and not laid out: that is the first frame's.
    t.binding.buildOwner!.buildScope(t.binding.rootElement!);
    // The focus is given in a microtask.
    nodes.first.requestFocus();
    await t.idle();
    expect(nodes.first.hasPrimaryFocus, isTrue);
    expect(
      (nodes.first.context!.findRenderObject()! as RenderBox).hasSize,
      isFalse,
    );

    axis(GamepadAxis.leftStickX, 1);
    down(GamepadButton.dpadRight);
    down(GamepadButton.y);
    expect(t.takeException(), isNull);
    expect(actions.calls, isEmpty);

    up(GamepadButton.dpadRight);
    axis(GamepadAxis.leftStickX, 0);
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(nodes.first.hasPrimaryFocus, isTrue);
    axis(GamepadAxis.leftStickX, 1);
    await t.pump();
    expect(nodes.last.hasPrimaryFocus, isTrue, reason: 'then it works');
    axis(GamepadAxis.leftStickX, 0);
    input.stop();
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a held D-pad repeats, faster after a second', (t) async {
    await start(t);
    down(GamepadButton.dpadRight);
    expect(keys, ['+Arrow Right']);
    await t.pump(const Duration(milliseconds: 399));
    expect(count('=Arrow Right'), 0);
    // 400, 510, …, 950, 1060; then every 60 ms.
    await t.pump(const Duration(milliseconds: 661));
    expect(count('=Arrow Right'), 7);
    await t.pump(const Duration(milliseconds: 600));
    expect(count('=Arrow Right'), 17);
    up(GamepadButton.dpadRight);
    expect(keys.last, '-Arrow Right');
    final n = keys.length;
    await t.pump(const Duration(seconds: 2));
    expect(keys.length, n);
  });

  testWidgets('A and B are down for as long as they are held', (t) async {
    await start(t);
    down(GamepadButton.a);
    expect(keys, ['+Game Button A']);
    await t.pump(const Duration(milliseconds: 520));
    up(GamepadButton.a);
    expect(keys, [
      '+Game Button A',
      '=Game Button A',
      '=Game Button A',
      '-Game Button A',
    ]);
    keys.clear();
    down(GamepadButton.b);
    up(GamepadButton.b);
    expect(keys, ['+Game Button B', '-Game Button B']);
    expect(actions.calls, isEmpty);
  });

  testWidgets('B that nothing took goes to the root Back', (t) async {
    await start(t);
    take = false;
    down(GamepadButton.b);
    up(GamepadButton.b);
    expect(actions.calls, ['back']);
  });

  testWidgets('a battery that runs out is said once', (t) async {
    await start(t);
    Future<void> ask([int times = 1]) async {
      for (var i = 0; i < times; i++) {
        await t.pump(GamepadInput.batteryEvery);
      }
    }

    low = true;
    await ask(3);
    expect(actions.calls, isEmpty, reason: 'nobody holds a gamepad');

    low = false;
    down(GamepadButton.x);
    up(GamepadButton.x);
    await ask();
    actions.calls.clear();
    low = true;
    await ask();
    expect(actions.calls, isEmpty, reason: 'one answer may be a mistake');
    await ask(5);
    expect(actions.calls, ['low']);

    // Another battery, and it runs out too.
    low = false;
    await ask();
    low = true;
    await ask(3);
    expect(actions.calls, ['low', 'low']);

    // Gone: nobody is asked.
    lost.add('');
    actions.calls.clear();
    low = false;
    await ask();
    low = true;
    await ask(3);
    expect(actions.calls, isEmpty);
  });

  testWidgets('a lost gamepad lets go of all it held', (t) async {
    await start(t);
    down(GamepadButton.dpadDown);
    down(GamepadButton.a);
    down(GamepadButton.back);
    await t.pump(const Duration(milliseconds: 420));
    lost.add('');
    expect(keys.toSet(), containsAll(['xArrow Down', 'xGame Button A']));
    final n = keys.length;
    await t.pump(const Duration(seconds: 5));
    expect(keys.length, n, reason: 'the arrow does not go on by itself');
    expect(actions.calls, ['lost true'], reason: 'nor does View');
    // Back again: the first press counts.
    down(GamepadButton.a);
    expect(keys.last, '+Game Button A');
  });

  testWidgets('a lost gamepad stops a held stick too', (t) async {
    await start(t);
    axis(GamepadAxis.leftStickX, 1);
    axis(GamepadAxis.rightStickY, -1);
    await t.pump(const Duration(milliseconds: 100));
    lost.add('');
    final n = keys.length, at = actions.scrolled;
    expect(at, greaterThan(0));
    await t.pump(const Duration(seconds: 3));
    expect((keys.length, actions.scrolled), (n, at));
  });

  testWidgets('a window behind another gets nothing, also what is held', (
    t,
  ) async {
    await start(t);
    down(GamepadButton.dpadDown);
    front = false;
    await t.pump(GamepadInput.firstRepeat);
    expect(keys, ['+Arrow Down', 'xArrow Down']);
    down(GamepadButton.a);
    down(GamepadButton.home);
    expect(keys.length, 2);
    expect(actions.calls, isEmpty);
  });

  testWidgets('a button let go behind another window works the first time', (
    t,
  ) async {
    await start(t);
    down(GamepadButton.x);
    // The release is not reported there at all.
    front = false;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    front = true;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    keys.clear();
    down(GamepadButton.x);
    expect(keys, ['+Game Button X', '-Game Button X']);
  });

  testWidgets('the stick: a rest zone, no trembling, no flicker of arrows', (
    t,
  ) async {
    await start(t);
    axis(GamepadAxis.leftStickY, .3);
    expect(keys, isEmpty);
    axis(GamepadAxis.leftStickY, .4);
    axis(GamepadAxis.leftStickY, .3);
    axis(GamepadAxis.leftStickY, .4);
    expect(keys, ['+Arrow Up']);
    // About the diagonal the arrow stays, further on it changes.
    axis(GamepadAxis.leftStickX, .42);
    expect(keys, ['+Arrow Up']);
    axis(GamepadAxis.leftStickX, .8);
    expect(keys, ['+Arrow Up', '-Arrow Up', '+Arrow Right']);
    axis(GamepadAxis.leftStickY, 0);
    axis(GamepadAxis.leftStickX, 0);
    expect(keys.last, '-Arrow Right');
    axis(GamepadAxis.leftStickY, -1);
    expect(keys.last, '+Arrow Down');
  });

  testWidgets('a stick at rest does not stop a held D-pad', (t) async {
    await start(t);
    down(GamepadButton.dpadDown);
    for (var i = 0; i < 100; i++) {
      axis(GamepadAxis.leftStickX, .012 + (i % 5) * .04);
      axis(GamepadAxis.leftStickY, -.2 + (i % 3) * .1);
      await t.pump(const Duration(milliseconds: 8));
    }
    // 400, 510, 620, 730.
    expect(count('=Arrow Down'), 4);
    expect(count('-Arrow Down'), 0);
    // Nor is the arrow the stick's while the D-pad holds it.
    axis(GamepadAxis.leftStickX, 1);
    axis(GamepadAxis.leftStickX, 0);
    expect(keys.where((k) => k.contains('Right')), isEmpty);
    up(GamepadButton.dpadDown);
    expect(keys.last, '-Arrow Down');
    axis(GamepadAxis.leftStickX, 1);
    expect(keys.last, '+Arrow Right');
    // The D-pad takes it over; the release of the stick is not its own.
    down(GamepadButton.dpadUp);
    axis(GamepadAxis.leftStickX, 0);
    axis(GamepadAxis.leftStickY, 0);
    expect(keys.last, '+Arrow Up');
    up(GamepadButton.dpadUp);
    expect(keys.last, '-Arrow Up');
  });

  testWidgets('a second gamepad does not disturb the first', (t) async {
    await start(t);
    axis(GamepadAxis.leftStickY, -1, 'one');
    axis(GamepadAxis.rightStickY, -1, 'one');
    for (var i = 0; i < 20; i++) {
      axis(GamepadAxis.leftStickY, .01 * (i % 3), 'two');
      axis(GamepadAxis.rightStickY, .01 * (i % 3), 'two');
      await t.pump(const Duration(milliseconds: 20));
      axis(GamepadAxis.leftStickY, -1, 'one');
    }
    expect(count('+Arrow Down'), 1);
    expect(count('-Arrow Down'), 0);
    expect(actions.scrolled, greaterThan(300));
    // The other one is unplugged: what this one holds goes on.
    down(GamepadButton.a, 'one');
    down(GamepadButton.y, 'two');
    lost.add('two');
    final n = count('=Arrow Down');
    await t.pump(const Duration(seconds: 1));
    expect(count('=Arrow Down'), greaterThan(n + 5));
    expect(count('xGame Button A'), 0);
    // This one is: only now it stops.
    lost.add('one');
    expect(count('xArrow Down'), 1);
    expect(count('xGame Button A'), 1);
    final all = keys.length, at = actions.scrolled;
    await t.pump(const Duration(seconds: 2));
    expect((keys.length, actions.scrolled), (all, at));
  });

  testWidgets('one gamepad that the system shows as two presses once', (
    t,
  ) async {
    await start(t);
    for (final b in [GamepadButton.a, GamepadButton.dpadDown]) {
      keys.clear();
      down(b, 'one');
      down(b, 'two');
      up(b, 'one');
      up(b, 'two');
      expect(keys.length, 2, reason: '$b: $keys');
    }
  });

  testWidgets('View switches the TV mode when held, a tap does nothing', (
    t,
  ) async {
    await start(t);
    down(GamepadButton.back);
    await t.pump(const Duration(milliseconds: 700));
    up(GamepadButton.back);
    await t.pump(const Duration(seconds: 1));
    expect(actions.calls, isEmpty);
    down(GamepadButton.back);
    await t.pump(GamepadInput.viewHold);
    expect(actions.calls, ['tv']);
    await t.pump(const Duration(seconds: 2));
    up(GamepadButton.back);
    expect(actions.calls, ['tv'], reason: 'once a hold');
  });

  testWidgets('the buttons outside the player', (t) async {
    await start(t);
    down(GamepadButton.leftBumper);
    axis(GamepadAxis.rightTrigger, 1);
    down(GamepadButton.y);
    down(GamepadButton.start);
    expect(actions.calls, ['section -1', 'search', 'settings']);
    // The rewind key is there too: a wall of posters jumps by it (DSN-066).
    expect(keys, ['+Media Fast Forward']);
    axis(GamepadAxis.rightTrigger, 0);
    keys.clear();
    down(GamepadButton.x);
    expect(keys.first, '+Game Button X');
    expect(actions.calls.length, 3);
    up(GamepadButton.x);
    take = false;
    down(GamepadButton.x);
    expect(actions.calls.last, 'playPause', reason: 'no menu here: music');
  });

  testWidgets('the buttons in the player; a held trigger goes on', (t) async {
    await start(t, playing: true);
    down(GamepadButton.leftBumper);
    axis(GamepadAxis.rightTrigger, .9);
    axis(GamepadAxis.rightTrigger, 1);
    down(GamepadButton.x);
    down(GamepadButton.y);
    expect(actions.calls, isEmpty);
    // The quick menu is there over a film, too (DSN-064).
    down(GamepadButton.start);
    expect(actions.calls, ['settings']);
    expect(keys.where((k) => k.startsWith('+')), [
      '+Media Track Previous',
      '+Media Fast Forward',
      '+Media Play Pause',
    ]);
    // Each repeat is a seek: never faster than the usual one.
    await t.pump(const Duration(milliseconds: 1500));
    expect(count('=Media Fast Forward'), 11);
    axis(GamepadAxis.rightTrigger, 0);
    expect(keys.last, '-Media Fast Forward');
    axis(GamepadAxis.rightStickY, -1);
    await t.pump(const Duration(milliseconds: 200));
    expect(actions.scrolled, 0);
  });

  group('A on what is in focus', () {
    late int opened, menus;

    Future<void> card(
      WidgetTester t, {
      required bool menu,
      FormFactor formFactor = FormFactor.tv,
    }) async {
      opened = menus = 0;
      listen();
      await t.pumpWidget(
        MaterialApp(
          builder: (_, child) => FormFactorScope(
            formFactor: formFactor,
            child: TvFocusEngine(
              enabled: formFactor == FormFactor.tv,
              child: child!,
            ),
          ),
          home: Center(
            child: KFocusable(
              autofocus: true,
              onActivate: () => opened++,
              onContextMenu: menu ? (_) => menus++ : null,
              builder: (_, _) => const SizedBox(width: 120, height: 80),
            ),
          ),
        ),
      );
      await t.pump();
    }

    Future<void> end(WidgetTester t) => t.pumpWidget(const SizedBox());

    testWidgets('held it opens the menu, tapped it opens the card', (t) async {
      await card(t, menu: true);
      down(GamepadButton.a);
      await t.pump(const Duration(milliseconds: 100));
      up(GamepadButton.a);
      expect((opened, menus), (1, 0));
      down(GamepadButton.a);
      await t.pump(const Duration(milliseconds: 520));
      expect((opened, menus), (1, 1));
      up(GamepadButton.a);
      expect((opened, menus), (1, 1));
      await end(t);
    });

    testWidgets('X opens the menu', (t) async {
      await card(t, menu: true);
      down(GamepadButton.x);
      expect((opened, menus), (0, 1));
      expect(actions.calls, isEmpty);
      await end(t);
    });

    testWidgets('a gamepad lost with A down opens nothing', (t) async {
      await card(t, menu: true);
      down(GamepadButton.a);
      lost.add('');
      await t.pump(const Duration(seconds: 3));
      expect((opened, menus), (0, 0));
      await end(t);
    });

    testWidgets('without a menu a held A presses once', (t) async {
      for (final formFactor in [FormFactor.tv, FormFactor.desktop]) {
        await card(t, menu: false, formFactor: formFactor);
        down(GamepadButton.a);
        await t.pump(const Duration(seconds: 2));
        up(GamepadButton.a);
        expect(opened, 1, reason: '$formFactor');
        input.stop();
        await end(t);
      }
    });
  });
}

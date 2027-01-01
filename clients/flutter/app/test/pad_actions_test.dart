// SPDX-License-Identifier: MPL-2.0
//
// BUG-257: the gamepad all the way, from what the plugin sends over its
// channel to the app on the screen: the right stick scrolls a real page, a
// gamepad that is gone stops, App Lock keeps what is under it as it is, and
// in a window B closes a menu before its page.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gamepads/gamepads.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/screens/playback.dart' show playVideo;
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' show PlayerScreen;
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

const _codec = StandardMethodCodec();

Future<void> _plugin(WidgetTester t, String method, Object arguments) async {
  await t.binding.defaultBinaryMessenger.handlePlatformMessage(
    'xyz.luan/gamepads',
    _codec.encodeMethodCall(MethodCall(method, arguments)),
    (_) {},
  );
  await t.pump();
}

Future<void> _send(
  WidgetTester t,
  String type,
  String key,
  double value, {
  String id = 'one',
}) => _plugin(t, 'onGamepadEvent', {
  'gamepadId': id,
  'time': 0,
  'type': type,
  'key': key,
  'value': value,
});

Future<void> _press(WidgetTester t, String button) async {
  await _send(t, 'button', button, 1);
  await _send(t, 'button', button, 0);
  await settle(t, 6);
}

Future<void> _lost(WidgetTester t, String id) => _plugin(
  t,
  'onGamepadConnectionEvent',
  {'gamepadId': id, 'name': 'Pad', 'type': 'disconnected'},
);

NavigatorState _root(WidgetTester t) =>
    t.state<NavigatorState>(find.byType(Navigator).first);

AppShellState _shell(WidgetTester t) =>
    t.state<AppShellState>(find.byType(AppShell, skipOffstage: false));

void main() {
  setUp(
    () => Gamepads.normalizer = GamepadNormalizer.forPlatform(
      GamepadPlatform.windows,
    ),
  );

  Future<void> open(WidgetTester t, AppServices s, {bool tv = false}) async {
    setSurface(t, const Size(1440, 900));
    await t.pumpWidget(testApp(s));
    await settle(t);
    if (tv) s.tvMode.set(true);
    await settle(t);
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  /// A page of forty rows; the first has the focus.
  Future<ScrollController> list(WidgetTester t) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    _root(t)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => Scaffold(
              body: ListView(
                controller: scroll,
                children: [
                  for (var i = 0; i < 40; i++)
                    SizedBox(
                      height: 80,
                      child: TextButton(
                        autofocus: i == 0,
                        onPressed: () {},
                        child: Text('row $i'),
                      ),
                    ),
                ],
              ),
            ),
          ),
        )
        .ignore();
    await settle(t, 6);
    return scroll;
  }

  for (final tv in [true, false]) {
    testWidgets('the right stick scrolls the page, tv: $tv', (t) async {
      await open(t, await demoServices(), tv: tv);
      final scroll = await list(t);
      final focus = FocusManager.instance.primaryFocus;
      await _send(t, 'analog', 'rightThumbstickY', -1);
      await t.pump(const Duration(milliseconds: 100));
      final some = scroll.offset;
      expect(some, greaterThan(50));
      await t.pump(const Duration(milliseconds: 100));
      expect(scroll.offset, greaterThan(some));
      expect(FocusManager.instance.primaryFocus, focus);
      await _send(t, 'analog', 'rightThumbstickY', 1);
      await t.pump(const Duration(seconds: 1));
      expect(scroll.offset, 0);
      await _send(t, 'analog', 'rightThumbstickY', -1);
      await _lost(t, 'one');
      final at = scroll.offset;
      await t.pump(const Duration(seconds: 1));
      expect(scroll.offset, at, reason: 'the gamepad is gone');
      await close(t);
    });
  }

  testWidgets('a gamepad unplugged with the D-pad down stops', (t) async {
    await open(t, await demoServices(), tv: true);
    await list(t);
    Object? row() => FocusManager.instance.primaryFocus;
    final first = row();
    await _send(t, 'button', 'dpadDown', 1);
    await t.pump(const Duration(milliseconds: 700));
    expect(row(), isNot(first));
    // Another one is not this one.
    await _lost(t, 'two');
    final before = row();
    await t.pump(const Duration(milliseconds: 400));
    await t.pump();
    expect(row(), isNot(before));
    await _lost(t, 'one');
    await t.pump();
    final last = row();
    await t.pump(const Duration(seconds: 1));
    await t.pump();
    expect(row(), last);
    await close(t);
  });

  testWidgets('the gamepad in use is gone: the film waits, the screen says '
      'why; another one says nothing', (t) async {
    final engine = FakePlayerEngine(loadedDuration: const Duration(hours: 1));
    final s = await demoServices(
      engineFactory: ({bool video = true}) => engine,
    );
    await open(t, s, tv: true);
    final said = find.byKey(const ValueKey('tv-message'));
    // Never touched: a stick that trembles is no use of it.
    await _send(t, 'analog', 'leftThumbstickX', .05, id: 'two');
    await _lost(t, 'two');
    await settle(t, 2);
    expect(said, findsNothing);

    final film = (await s.library.movies().first).first;
    playVideo(t.element(find.byType(AppShell)), film);
    await settle(t, 14);
    expect(PlayerScreen.anyOpen.value, isTrue);
    expect(engine.state.value.playing, isTrue);
    await _press(t, 'dpadDown');
    await _lost(t, 'one');
    await settle(t, 4);
    expect(engine.state.value.playing, isFalse);
    expect(said, findsOneWidget);
    await capture(t, 'dsn-074-pad-lost');
    await t.pump(const Duration(seconds: 8));
    await settle(t, 2);
    expect(said, findsNothing);
    await close(t);
  });

  testWidgets('under App Lock the buttons change nothing', (t) async {
    final prefs = MemoryPreferences()
      ..values[Preferences.profilesPickerOnStart] = 'false'
      ..values[Preferences.profilesAppLock] = 'true';
    final s = await demoServices(
      preferences: prefs,
      profiles: FakeProfiles.demo(),
    );
    await open(t, s);
    for (final d in ['1', '2', '3', '4', 'ok']) {
      await t.tap(find.byKey(ValueKey('pin-key-$d')).last);
      await settle(t, 4);
    }
    expect(s.profileControl.locked, isFalse);
    final section = _shell(t).section;

    s.profileControl.onBackground();
    await settle(t, 6);
    expect(s.profileControl.locked, isTrue);
    for (final button in ['rightShoulder', 'leftShoulder', 'y', 'menu']) {
      await _press(t, button);
      expect(_shell(t).section, section, reason: button);
    }
    await s.profileControl.unlockApp('1234');
    await settle(t, 6);

    final scroll = await list(t);
    s.profileControl.onBackground();
    await settle(t, 6);
    await _press(t, 'b');
    expect(_root(t).canPop(), isTrue, reason: 'B');
    await _send(t, 'analog', 'rightThumbstickY', -1);
    await t.pump(const Duration(milliseconds: 300));
    await _send(t, 'analog', 'rightThumbstickY', 0);
    expect(scroll.offset, 0, reason: 'the right stick');

    // Unlocked they work again.
    await s.profileControl.unlockApp('1234');
    await settle(t, 6);
    await _press(t, 'b');
    expect(_root(t).canPop(), isFalse);
    await _press(t, 'rightShoulder');
    expect(_shell(t).section, isNot(section));
    await close(t);
  });

  for (final tv in [true, false]) {
    testWidgets('B closes the menu, then the page, tv: $tv', (t) async {
      await open(t, await demoServices(), tv: tv);
      final menu = MenuController();
      _root(t)
          .push(
            MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                body: MenuAnchor(
                  controller: menu,
                  menuChildren: [
                    MenuItemButton(
                      autofocus: true,
                      onPressed: () {},
                      child: const Text('one'),
                    ),
                  ],
                  builder: (_, _, _) => TextButton(
                    autofocus: true,
                    onPressed: menu.open,
                    child: const Text('menu'),
                  ),
                ),
              ),
            ),
          )
          .ignore();
      await settle(t, 6);
      await _press(t, 'a');
      expect(menu.isOpen, isTrue);
      await _press(t, 'b');
      expect((menu.isOpen, _root(t).canPop()), (false, true));
      await _press(t, 'b');
      expect(_root(t).canPop(), isFalse);
      await close(t);
    });
  }
}

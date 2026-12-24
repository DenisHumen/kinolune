// SPDX-License-Identifier: MPL-2.0
//
// TV-005: «Режим ТВ» of a computer and a gamepad in it. With
// KINOLUNE_SCREENSHOTS_DIR set the frames go there.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gamepads/gamepads.dart' show GamepadAxis, GamepadButton;
import 'package:kinolune/features/music/music_queue_store.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/platform/app_menu.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/tv_mode/gamepad_input.dart';
import 'package:kinolune/tv_mode/pad_actions.dart';
import 'package:kinolune/tv_mode/tv_mode.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:pa_player/pa_player.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

AppShellState _shell(WidgetTester t) => t.state(find.byType(AppShell));
final _tvMenu = find.byKey(const ValueKey('nav-top-menu'));

class _Actions implements PadActions {
  _Actions({this.playing = false});

  @override
  bool playing;
  final calls = <String>[];

  @override
  void section(int by) => calls.add('section $by');
  @override
  void settings() => calls.add('settings');
  @override
  void playPause() => calls.add('playPause');
  @override
  void toggleTvMode() => calls.add('tv');
}

void main() {
  setUpAll(loadAppFonts);

  Future<AppServices> open(
    WidgetTester t, {
    Size size = const Size(1440, 900),
    FormFactor ff = FormFactor.desktop,
  }) async {
    setSurface(t, size);
    final s = await demoServices();
    s.locale.value = const Locale('ru');
    await t.pumpWidget(testApp(s, formFactor: ff));
    await settle(t);
    return s;
  }

  testWidgets('BUG-213: a screen reader sees the button at its own size', (
    t,
  ) async {
    final handle = t.ensureSemantics();
    await open(t);
    final button = find.byKey(const ValueKey('nav-tv-mode'));
    final node = t.getSemantics(button);
    expect(node.label, 'Режим ТВ');
    expect(node.rect.size, t.getSize(button));
    handle.dispose();
  });

  testWidgets('opens and closes while the app runs; the section stays', (
    t,
  ) async {
    final s = await open(t);
    expect(_tvMenu, findsNothing);
    _shell(t).select(Section.movies);
    await settle(t);
    await t.tap(find.byKey(const ValueKey('nav-tv-mode')));
    await settle(t);
    expect(_tvMenu, findsOneWidget);
    expect(_shell(t).section, Section.movies);
    // Drawn as on a TV 720 points high, whatever the monitor.
    final page = t.element(_tvMenu);
    expect(MediaQuery.sizeOf(page).height, TvModeScale.height);
    expect(FormFactorScope.of(page), FormFactor.tv);
    expect(t.takeException(), isNull);
    await capture(t, 'tv-005-movies');
    _shell(t).select(Section.home);
    await settle(t);
    await capture(t, 'tv-005-home');
    await t.tap(find.byKey(const ValueKey('nav-tv-mode-leave')));
    await settle(t);
    expect(_tvMenu, findsNothing);
    expect(s.tvMode.on, isFalse);
    expect(MediaQuery.sizeOf(t.element(find.byType(AppShell))).height, 900);
  });

  testWidgets('Ctrl+Shift+T both ways', (t) async {
    setSurface(t, const Size(1440, 900));
    final s = await demoServices();
    await t.pumpWidget(testApp(s));
    await settle(t);
    ShellMenuActions(AppMenuModel.instance).toggleTvMode();
    await settle(t);
    expect(s.tvMode.on, isTrue);
    ShellMenuActions(AppMenuModel.instance).toggleTvMode();
    await settle(t);
    expect(s.tvMode.on, isFalse);
  });

  testWidgets('a gamepad walks the app: sections, a card, its page and back', (
    t,
  ) async {
    final s = await open(t);
    s.tvMode.set(true);
    await settle(t);
    final pad = StreamController<PadInput>.broadcast(sync: true);
    final input = GamepadInput(
      actions: ShellPadActions(() => s.tvMode),
      input: pad.stream,
      focused: () => true,
    )..start();
    Future<void> press(GamepadButton b) async {
      pad.add(PadInput.button(b, 1));
      pad.add(PadInput.button(b, 0));
      await settle(t, 6);
    }

    await press(GamepadButton.rightBumper);
    expect(_shell(t).section, Section.movies);
    await press(GamepadButton.leftBumper);
    expect(_shell(t).section, Section.home);
    await press(GamepadButton.rightBumper);
    // Into the page and onto a card.
    for (var i = 0; i < 4; i++) {
      await press(GamepadButton.dpadDown);
    }
    final nav = _shell(t).navigatorOf(Section.movies)!;
    expect(nav.canPop(), isFalse);
    await press(GamepadButton.a);
    expect(nav.canPop(), isTrue, reason: 'A opened the film');
    await press(GamepadButton.b);
    expect(nav.canPop(), isFalse, reason: 'B went back');
    input.stop();
    await pad.close();
  });

  testWidgets('BUG-287: Down from the menu goes to the page, not to the music '
      'over it', (t) async {
    final s = await open(t);
    s.tvMode.set(true);
    final tracks = await libraryMusic(s.library).musicTracks().first;
    await s.music.play([musicRequest(tracks.first)]);
    await settle(t);
    final mini = find.byType(NowPlayingBar);
    expect(mini, findsWidgets);
    bool inside(Finder f) {
      final ctx = FocusManager.instance.primaryFocus!.context! as Element;
      return find
          .descendant(
            of: f,
            matching: find.byElementPredicate((e) => identical(e, ctx)),
          )
          .evaluate()
          .isNotEmpty;
    }

    // The tabs of the sections; a focused one opens its section.
    List<FocusNode> tabs() => [
      for (final w in t.widgetList<KFocusable>(
        find.descendant(
          of: find.byKey(const ValueKey('nav-top-glass')),
          matching: find.byType(KFocusable),
        ),
      ))
        ?w.focusNode,
    ];
    final missed = <String>[];
    expect(tabs().length, greaterThan(3));
    for (var i = 0; i < tabs().length; i++) {
      final tab = tabs()[i]..requestFocus();
      await settle(t, 6);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(t, 4);
      expect(tab.hasFocus, isFalse, reason: _shell(t).section.name);
      if (inside(mini)) missed.add(_shell(t).section.name);
    }
    expect(missed, isEmpty);

    // The music is still within reach: down to the end of the page.
    _shell(t).select(Section.home);
    await settle(t, 6);
    FocusNode? last;
    for (var i = 0; i < 40 && !inside(mini); i++) {
      last = FocusManager.instance.primaryFocus;
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(t, 2);
    }
    expect(inside(mini), isTrue, reason: 'the end of the page');
    // Up returns to the card it was left from.
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(t, 2);
    expect(FocusManager.instance.primaryFocus, same(last));

    // And from the end of the menu, without going through the page.
    tabs().first.requestFocus();
    await settle(t, 2);
    for (var i = 0; i < 15 && !inside(mini); i++) {
      last = FocusManager.instance.primaryFocus;
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await settle(t, 2);
    }
    expect(inside(mini), isTrue, reason: 'the end of the menu');
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(t, 2);
    expect(FocusManager.instance.primaryFocus, same(last));
    s.music.pause();
    await settle(t, 2);
  });

  group('keys', () {
    late StreamController<PadInput> pad;
    late GamepadInput input;
    late List<String> keys;
    late _Actions actions;
    var front = true;

    Future<void> start(WidgetTester t, {bool playing = false}) async {
      front = true;
      keys = [];
      actions = _Actions(playing: playing);
      pad = StreamController<PadInput>.broadcast(sync: true);
      input = GamepadInput(
        actions: actions,
        input: pad.stream,
        focused: () => front,
      )..start();
      await t.pumpWidget(
        Focus(
          autofocus: true,
          onKeyEvent: (_, e) {
            final kind = switch (e) {
              KeyDownEvent() => '+',
              KeyRepeatEvent() => '=',
              _ => '-',
            };
            keys.add('$kind${e.logicalKey.keyLabel}');
            return KeyEventResult.handled;
          },
          child: const SizedBox(),
        ),
      );
      await t.pump();
    }

    testWidgets('a held D-pad repeats until let go', (t) async {
      await start(t);
      pad.add(const PadInput.button(GamepadButton.dpadRight, 1));
      expect(keys, ['+Arrow Right']);
      await t.pump(GamepadInput.firstRepeat);
      await t.pump(GamepadInput.nextRepeat);
      expect(keys.where((k) => k == '=Arrow Right').length, 2);
      pad.add(const PadInput.button(GamepadButton.dpadRight, 0));
      expect(keys.last, '-Arrow Right');
      final n = keys.length;
      await t.pump(const Duration(seconds: 2));
      expect(keys.length, n);
      input.stop();
    });

    testWidgets('the stick: one direction, no trembling near the edge', (
      t,
    ) async {
      await start(t);
      pad.add(const PadInput.axis(GamepadAxis.leftStickY, .5));
      expect(keys, isEmpty);
      pad.add(const PadInput.axis(GamepadAxis.leftStickY, .7));
      pad.add(const PadInput.axis(GamepadAxis.leftStickY, .5));
      pad.add(const PadInput.axis(GamepadAxis.leftStickY, .65));
      expect(keys, ['+Arrow Up']);
      pad.add(const PadInput.axis(GamepadAxis.leftStickY, 0));
      expect(keys, ['+Arrow Up', '-Arrow Up']);
      pad.add(const PadInput.axis(GamepadAxis.leftStickY, -1));
      expect(keys.last, '+Arrow Down');
      input.stop();
    });

    testWidgets('a window behind another gets nothing, also what is held', (
      t,
    ) async {
      await start(t);
      pad.add(const PadInput.button(GamepadButton.dpadDown, 1));
      front = false;
      await t.pump(GamepadInput.firstRepeat);
      expect(keys, ['+Arrow Down', '-Arrow Down']);
      pad.add(const PadInput.button(GamepadButton.a, 1));
      pad.add(const PadInput.button(GamepadButton.home, 1));
      expect(keys.length, 2);
      expect(actions.calls, isEmpty);
      input.stop();
    });

    testWidgets('bumpers and triggers: the app and the player', (t) async {
      await start(t);
      pad.add(const PadInput.button(GamepadButton.leftBumper, 1));
      pad.add(const PadInput.axis(GamepadAxis.rightTrigger, 1));
      pad.add(const PadInput.button(GamepadButton.x, 1));
      pad.add(const PadInput.button(GamepadButton.start, 1));
      expect(actions.calls, ['section -1', 'playPause', 'settings']);
      expect(keys, isEmpty);
      input.stop();
      await start(t, playing: true);
      pad.add(const PadInput.button(GamepadButton.leftBumper, 1));
      pad.add(const PadInput.axis(GamepadAxis.rightTrigger, .9));
      pad.add(const PadInput.axis(GamepadAxis.rightTrigger, 1));
      pad.add(const PadInput.button(GamepadButton.x, 1));
      pad.add(const PadInput.button(GamepadButton.start, 1));
      expect(actions.calls, isEmpty);
      expect(keys.where((k) => k.startsWith('+')), [
        '+Media Track Previous',
        '+Media Fast Forward',
        '+Media Play Pause',
      ]);
      input.stop();
    });
  });

  test('starts by the setting or by --tv; never where it is not for', () async {
    final prefs = MemoryPreferences();
    final changes = <bool>[];
    TvMode mode({bool supported = true}) => TvMode(
      preferences: prefs,
      supported: supported,
      fullscreen: (on) async => changes.add(on),
    );
    final plain = mode();
    await plain.load();
    expect(plain.on, isFalse);
    final asked = mode();
    await asked.load(arguments: ['--tv']);
    expect(asked.on, isTrue);
    expect(changes, [true]);
    await plain.setOnStart(true);
    final again = mode();
    await again.load();
    expect(again.on, isTrue);
    final phone = mode(supported: false);
    await phone.load(arguments: ['--tv']);
    phone.toggle();
    expect(phone.on, isFalse);
  });
}

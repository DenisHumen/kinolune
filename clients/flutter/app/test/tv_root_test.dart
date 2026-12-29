// SPDX-License-Identifier: MPL-2.0
//
// DSN-061: the frame of the TV mode. What stands over the pages takes the
// remote and gives the focus back to where it was; a message never takes it;
// «Back» closes the highest one, whoever sends it. One signal of input for
// every device. «Interface size» works on a TV box too.

import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gamepads/gamepads.dart' show GamepadAxis, GamepadButton;
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/platform/key_press.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/tv_mode/gamepad_input.dart';
import 'package:kinolune/tv_mode/keyboard/tv_keyboard.dart';
import 'package:kinolune/tv_mode/pad_actions.dart';
import 'package:kinolune/tv_mode/tv_input_signal.dart';
import 'package:kinolune/tv_mode/tv_root.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:kinolune/widgets/tv_idle.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart' hide pressKey;

TvRootState _root(WidgetTester t) => t.state(find.byType(TvRoot));

FocusNode get _focus => FocusManager.instance.primaryFocus!;

/// Whether what has the focus is inside [f].
bool _in(Finder f) {
  final ctx = _focus.context! as Element;
  return find
      .descendant(
        of: f,
        matching: find.byElementPredicate((e) => identical(e, ctx)),
      )
      .evaluate()
      .isNotEmpty;
}

Widget _panel(String name, {void Function(String)? onPick}) => Center(
  child: Row(
    key: ValueKey('panel-$name'),
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final i in [0, 1, 2])
        KFocusable(
          key: ValueKey('$name-$i'),
          autofocus: i == 1,
          onActivate: () => onPick?.call('$name-$i'),
          builder: (_, _) => const SizedBox(width: 80, height: 40),
        ),
    ],
  ),
);

Future<void> _systemBack(WidgetTester t) async {
  await t.binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/navigation',
    const JSONMethodCodec().encodeMethodCall(const MethodCall('popRoute')),
    (_) {},
  );
  await settle(t, 4);
}

void main() {
  Future<AppServices> open(
    WidgetTester t, {
    FormFactor ff = FormFactor.tv,
    Size size = const Size(960, 540),
    Preferences? preferences,
  }) async {
    setSurface(t, size);
    final s = await demoServices(preferences: preferences);
    await s.tvMode.load();
    await t.pumpWidget(testApp(s, formFactor: ff));
    await settle(t);
    return s;
  }

  /// A card of Home with the focus of the remote on it.
  Future<FocusNode> onCard(WidgetTester t) async {
    for (var i = 0; i < 3; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(t, 4);
    }
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle(t, 4);
    return _focus;
  }

  testWidgets('a menu over the pages has the remote and gives it back', (
    t,
  ) async {
    await open(t);
    final card = await onCard(t);
    final picked = <String>[];
    _root(t).show(TvSlot.quickMenu, (_) => _panel('menu', onPick: picked.add));
    await settle(t, 4);
    expect(_in(find.byKey(const ValueKey('menu-1'))), isTrue);

    // It never leaves the menu, whatever the arrow.
    for (final key in [
      LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.arrowUp,
      LogicalKeyboardKey.arrowRight,
    ]) {
      await t.sendKeyEvent(key);
      await settle(t, 2);
      expect(_in(find.byKey(const ValueKey('panel-menu'))), isTrue);
    }
    expect(_in(find.byKey(const ValueKey('menu-2'))), isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await settle(t, 2);
    expect(picked, ['menu-2']);

    final shell = t.state<AppShellState>(find.byType(AppShell));
    await t.sendKeyEvent(
      LogicalKeyboardKey.goBack,
      physicalKey: PhysicalKeyboardKey.escape,
    );
    await settle(t, 4);
    expect(_root(t).shows(TvSlot.quickMenu), isFalse);
    expect(_focus, same(card), reason: 'the same card');
    expect(shell.section, Section.home);
  });

  for (final (name, back) in <(String, Future<void> Function(WidgetTester))>[
    (
      'the remote',
      (t) => t.sendKeyEvent(
        LogicalKeyboardKey.goBack,
        physicalKey: PhysicalKeyboardKey.escape,
      ),
    ),
    ('a keyboard', (t) => t.sendKeyEvent(LogicalKeyboardKey.escape)),
    (
      'a gamepad or a phone',
      (t) async => pressKey(
        LogicalKeyboardKey.gameButtonB,
        PhysicalKeyboardKey.gameButtonB,
      ),
    ),
    ('the system', _systemBack),
  ]) {
    testWidgets('«Back» of $name closes one place at a time', (t) async {
      await open(t);
      final card = await onCard(t);
      final root = _root(t)..show(TvSlot.quickMenu, (_) => _panel('menu'));
      await settle(t, 4);
      root.show(TvSlot.sheet, (_) => _panel('keys'));
      await settle(t, 4);
      // The sheet is lower than the menu: the menu keeps the remote.
      expect(_in(find.byKey(const ValueKey('panel-menu'))), isTrue);
      root.show(TvSlot.ambient, (_) => _panel('idle'));
      await settle(t, 4);
      expect(_in(find.byKey(const ValueKey('panel-idle'))), isTrue);

      await back(t);
      await settle(t, 4);
      expect(root.shows(TvSlot.ambient), isFalse);
      expect(_in(find.byKey(const ValueKey('panel-menu'))), isTrue);
      await back(t);
      await settle(t, 4);
      expect(_in(find.byKey(const ValueKey('panel-keys'))), isTrue);
      await back(t);
      await settle(t, 4);
      expect(_focus, same(card));
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('a place may take «Back» for a step of its own', (t) async {
    await open(t);
    var steps = 0;
    final root = _root(t)
      ..show(TvSlot.sheet, (_) => _panel('keys'), onBack: () => ++steps < 2);
    await settle(t, 4);
    await t.sendKeyEvent(
      LogicalKeyboardKey.goBack,
      physicalKey: PhysicalKeyboardKey.escape,
    );
    await settle(t, 4);
    expect(root.shows(TvSlot.sheet), isTrue);
    await t.sendKeyEvent(
      LogicalKeyboardKey.goBack,
      physicalKey: PhysicalKeyboardKey.escape,
    );
    await settle(t, 4);
    expect(root.shows(TvSlot.sheet), isFalse);
    expect(steps, 2);
  });

  testWidgets('a message never takes the focus', (t) async {
    await open(t);
    final card = await onCard(t);
    _root(t).show(TvSlot.notice, (_) => _panel('note'));
    await settle(t, 4);
    expect(find.byKey(const ValueKey('panel-note')), findsOneWidget);
    expect(_focus, same(card));
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle(t, 4);
    expect(_in(find.byKey(const ValueKey('panel-note'))), isFalse);
    // Nor does «Back» go to it.
    expect(_root(t).handleBack(), isFalse);
  });

  testWidgets('leaving the TV mode closes what was over the pages', (t) async {
    final s = await open(
      t,
      ff: FormFactor.desktop,
      size: const Size(1440, 900),
    );
    // Not in the TV mode: nothing opens.
    _root(t).show(TvSlot.quickMenu, (_) => _panel('menu'));
    await settle(t, 2);
    expect(find.byKey(const ValueKey('panel-menu')), findsNothing);
    s.tvMode.set(true);
    await settle(t);
    _root(t).show(TvSlot.quickMenu, (_) => _panel('menu'));
    await settle(t, 4);
    expect(find.byKey(const ValueKey('panel-menu')), findsOneWidget);
    s.tvMode.set(false);
    await settle(t);
    expect(find.byKey(const ValueKey('panel-menu')), findsNothing);
    expect(t.takeException(), isNull);
  });

  group('one signal of input', () {
    late TvInputSignal signal;
    final heard = <TvInputSource?>[];
    void hear() => heard.add(signal.last);

    Future<void> listen(WidgetTester t) async {
      signal = TvInputSignal.instance..addListener(hear);
      addTearDown(() => signal.removeListener(hear));
      heard.clear();
    }

    testWidgets('of the remote, a gamepad, a phone and the mouse', (t) async {
      final s = await open(t);
      await listen(t);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      expect(heard.toSet(), {TvInputSource.keys});
      heard.clear();

      // The phone as a remote sends keys nobody's keyboard made.
      pressKey(LogicalKeyboardKey.arrowUp, PhysicalKeyboardKey.arrowUp);
      expect(heard.toSet(), {TvInputSource.made});
      heard.clear();

      final pad = StreamController<PadInput>.broadcast(sync: true);
      final input = GamepadInput(
        actions: ShellPadActions(() => s.tvMode),
        input: pad.stream,
        focused: () => true,
      )..start();
      // The bumper presses no key.
      pad.add(const PadInput.button(GamepadButton.rightBumper, 1));
      pad.add(const PadInput.button(GamepadButton.rightBumper, 0));
      expect(heard, isNotEmpty);
      await settle(t, 4);
      heard.clear();
      // Nor does the stick that scrolls.
      pad.add(const PadInput.axis(GamepadAxis.rightStickY, -1));
      await t.pump(const Duration(milliseconds: 40));
      pad.add(const PadInput.axis(GamepadAxis.rightStickY, 0));
      await t.pump(const Duration(milliseconds: 40));
      expect(heard, isNotEmpty);
      input.stop();
      await pad.close();
      heard.clear();

      final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(400, 300));
      await mouse.moveTo(const Offset(420, 300));
      await t.pump();
      expect(heard.toSet(), {TvInputSource.pointer});
      await mouse.removePointer();
      await settle(t, 4);
    });

    testWidgets('a gamepad wakes a TV that dimmed', (t) async {
      addTearDown(TvIdle.reset);
      await open(t);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pump(tvIdleAfter + const Duration(seconds: 1));
      expect(TvIdle.idle.value, isTrue);
      pressKey(LogicalKeyboardKey.arrowDown, PhysicalKeyboardKey.arrowDown);
      expect(TvIdle.idle.value, isFalse);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('silent on a computer out of the TV mode', (t) async {
      await open(t, ff: FormFactor.desktop, size: const Size(1440, 900));
      await listen(t);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      expect(heard, isEmpty);
    });
  });

  group('«Interface size» on a TV box', () {
    testWidgets('130 % makes its canvas smaller, 100 % leaves it', (t) async {
      final s = await open(t);
      Size canvas() => MediaQuery.sizeOf(t.element(find.byType(AppShell)));
      expect(canvas(), const Size(960, 540));
      await s.tvMode.setInterfaceSize(1.3);
      await settle(t);
      expect(canvas().width, closeTo(960 / 1.3, .01));
      expect(canvas().height, closeTo(540 / 1.3, .01));
      expect(t.takeException(), isNull);
      await s.tvMode.setInterfaceSize(1);
      await settle(t);
      expect(canvas(), const Size(960, 540));
    });

    testWidgets('kept, and chosen in Settings with the remote', (t) async {
      final prefs = MemoryPreferences();
      await prefs.write(Preferences.tvModeSize, '115');
      final s = await open(t, preferences: prefs);
      expect(s.tvMode.on, isFalse);
      expect(s.tvMode.interfaceSize, 1.15);
      expect(
        MediaQuery.sizeOf(t.element(find.byType(AppShell))).width,
        closeTo(960 / 1.15, .01),
      );
    });
  });

  testWidgets('App Lock: what is open closes, nothing opens until the PIN', (
    t,
  ) async {
    setSurface(t, const Size(960, 540));
    final words = TextEditingController(text: 'secret');
    addTearDown(words.dispose);
    Widget app({required bool locked}) => MaterialApp(
      theme: buildKinoluneTheme(FormFactor.tv),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: kLocalizationsDelegates,
      builder: (_, page) =>
          TvRoot(enabled: true, keys: true, locked: locked, child: page!),
      home: Scaffold(
        body: locked
            ? Center(
                child: TextButton(
                  key: const ValueKey('unlock'),
                  autofocus: true,
                  onPressed: () {},
                  child: const Text('PIN'),
                ),
              )
            : TextField(controller: words, autofocus: true),
      ),
    );
    await t.pumpWidget(app(locked: false));
    await settle(t, 6);
    expect(TvKeyboard.current.value!.open, isTrue);
    expect(find.byKey(const ValueKey('tv-keyboard')), findsOneWidget);
    for (final slot in TvSlot.values) {
      expect(_root(t).show(slot, (_) => _panel(slot.name)), isTrue);
    }
    await settle(t, 6);

    await t.pumpWidget(app(locked: true));
    await settle(t, 6);
    for (final slot in TvSlot.values) {
      expect(_root(t).shows(slot), isFalse, reason: slot.name);
      expect(find.byKey(ValueKey('panel-${slot.name}')), findsNothing);
      expect(_root(t).show(slot, (_) => _panel(slot.name)), isFalse);
    }
    expect(TvKeyboard.current.value!.open, isFalse);
    expect(find.byKey(const ValueKey('tv-keyboard')), findsNothing);
    // The remote is with the lock.
    expect(_in(find.byKey(const ValueKey('unlock'))), isTrue);

    await t.pumpWidget(app(locked: false));
    await settle(t, 6);
    expect(_root(t).shows(TvSlot.quickMenu), isFalse, reason: 'not by itself');
    expect(_root(t).show(TvSlot.quickMenu, (_) => _panel('menu')), isTrue);
    await settle(t, 4);
    expect(find.byKey(const ValueKey('panel-menu')), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await settle(t, 4);
    expect(t.takeException(), isNull);
  });
}

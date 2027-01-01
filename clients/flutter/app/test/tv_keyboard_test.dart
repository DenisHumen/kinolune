// SPDX-License-Identifier: MPL-2.0
//
// DSN-070: the keyboard on the screen of the TV mode of a computer. It writes
// into whatever field has the focus, by the remote, a gamepad and the mouse,
// and gives way to a real keyboard. With KINOLUNE_SCREENSHOTS_DIR set the
// frames go there.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/platform/key_press.dart' as made;
import 'package:kinolune/profiles/pin_pad.dart';
import 'package:kinolune/profiles/profile_controller.dart' show PinCheck;
import 'package:kinolune/profiles/profiles_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/tv_mode/keyboard/tv_keyboard.dart';
import 'package:kinolune/tv_mode/keyboard/tv_keys.dart';
import 'package:kinolune/tv_mode/pad_actions.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

final _panel = find.byKey(const ValueKey('tv-keyboard'));

class _Form extends StatelessWidget {
  const _Form({required this.name, required this.pass, this.onDone});

  final TextEditingController name, pass;
  final ValueChanged<String>? onDone;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Padding(
      padding: const EdgeInsets.all(40),
      child: Column(
        children: [
          TextField(
            key: const ValueKey('name'),
            controller: name,
            autofocus: true,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Имя профиля'),
          ),
          TextField(
            key: const ValueKey('pass'),
            controller: pass,
            obscureText: true,
            onSubmitted: onDone,
            decoration: const InputDecoration(labelText: 'Пароль'),
          ),
          TextButton(onPressed: () {}, child: const Text('OK')),
        ],
      ),
    ),
  );
}

void main() {
  setUpAll(loadAppFonts);

  TvKeyboard keyboard() => TvKeyboard.current.value!;

  Future<AppServices> start(
    WidgetTester t, {
    double size = 1,
    String lang = 'ru',
  }) async {
    setSurface(t, const Size(1920, 1080), dpr: 1);
    final s = await demoServices();
    await s.setLocale(Locale(lang));
    await s.tvMode.load();
    await s.tvMode.setInterfaceSize(size);
    await t.pumpWidget(testApp(s, formFactor: FormFactor.desktop));
    await settle(t);
    s.tvMode.set(true);
    await settle(t);
    return s;
  }

  Future<void> show(WidgetTester t, Widget page) async {
    Navigator.of(
      t.element(find.byType(AppShell)),
      rootNavigator: true,
    ).push(MaterialPageRoute<void>(builder: (_) => page)).ignore();
    await settle(t, 10);
  }

  Future<void> press(WidgetTester t, LogicalKeyboardKey key) async {
    await t.sendKeyEvent(key);
    await settle(t, 2);
  }

  /// Walks to the key that writes [c] and presses «OK».
  Future<void> type(WidgetTester t, String text) async {
    for (final c in text.split('')) {
      final rows = keyboard().plan!.rows;
      final r = rows.indexWhere((row) => row.any((k) => k.text == c));
      expect(r, isNonNegative, reason: c);
      final i = rows[r].indexWhere((k) => k.text == c);
      while (keyboard().row != r) {
        await press(
          t,
          keyboard().row < r
              ? LogicalKeyboardKey.arrowDown
              : LogicalKeyboardKey.arrowUp,
        );
      }
      while (keyboard().at != i) {
        await press(t, LogicalKeyboardKey.arrowRight);
      }
      await press(t, LogicalKeyboardKey.select);
    }
  }

  Future<void> close(WidgetTester t) async {
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  testWidgets('writes into the field with the remote; «Done» goes on to the '
      'next one, a password is hidden', (t) async {
    await start(t);
    final name = TextEditingController(), pass = TextEditingController();
    String? sent;
    await show(t, _Form(name: name, pass: pass, onDone: (v) => sent = v));
    expect(_panel, findsOneWidget, reason: 'the window opened on a field');
    expect(find.text('Имя профиля'), findsWidgets);
    await type(t, 'дом');
    expect(name.text, 'дом');
    await capture(t, 'dsn-070-words');
    // The field kept the focus all along.
    expect(
      FocusManager.instance.primaryFocus!.context!
          .findAncestorWidgetOfExactType<TextField>()!
          .controller,
      name,
    );

    await t.tap(find.byKey(const ValueKey('tv-key-done')));
    await settle(t, 6);
    expect(_panel, findsOneWidget);
    expect(keyboard().kind, TvKeysKind.password);
    expect(keyboard().alphabet, TvAlphabet.en);
    await type(t, 'q7');
    expect(pass.text, 'q7');
    String said() => t
        .widget<Text>(find.byKey(const ValueKey('tv-keyboard-text')))
        .textSpan!
        .toPlainText(includePlaceholders: false);
    expect(said(), '•7', reason: 'the last letter for a moment');
    await t.pump(const Duration(milliseconds: 1600));
    expect(said(), '••');
    await t.tap(find.byKey(const ValueKey('tv-key-show')));
    await settle(t, 2);
    expect(said(), 'q7');
    await capture(t, 'dsn-070-password');
    await t.tap(find.byKey(const ValueKey('tv-key-done')));
    await settle(t, 6);
    expect(sent, 'q7');
    expect(_panel, findsNothing);
    await close(t);
  });

  testWidgets('«Back» closes it once, an arrow goes through a field, «OK» '
      'brings it', (t) async {
    await start(t);
    final name = TextEditingController(), pass = TextEditingController();
    await show(t, _Form(name: name, pass: pass));
    await press(t, LogicalKeyboardKey.escape);
    expect(_panel, findsNothing);
    expect(find.byType(_Form), findsOneWidget, reason: 'the page is there');
    await press(t, LogicalKeyboardKey.arrowDown);
    expect(_panel, findsNothing, reason: 'only on the way');
    await press(t, LogicalKeyboardKey.select);
    expect(_panel, findsOneWidget);
    expect(keyboard().kind, TvKeysKind.password);
    await close(t);
  });

  testWidgets('a real keyboard puts it away and types by itself', (t) async {
    await start(t);
    final name = TextEditingController(), pass = TextEditingController();
    await show(t, _Form(name: name, pass: pass));
    await t.sendKeyEvent(LogicalKeyboardKey.keyA, character: 'a');
    await settle(t, 2);
    expect(_panel, findsNothing);
    // The remote again.
    await press(t, LogicalKeyboardKey.select);
    expect(_panel, findsOneWidget);
    // A click of the mouse into a field asks for nothing.
    await press(t, LogicalKeyboardKey.escape);
    await t.tap(find.byKey(const ValueKey('pass')));
    await settle(t, 4);
    expect(_panel, findsNothing);
    await close(t);
  });

  testWidgets('a gamepad: letters, capitals, the language, the caret', (
    t,
  ) async {
    final s = await start(t);
    final name = TextEditingController(), pass = TextEditingController();
    await show(t, _Form(name: name, pass: pass));
    final pad = ShellPadActions(() => s.tvMode);
    Future<void> button(LogicalKeyboardKey k, PhysicalKeyboardKey p) async {
      made.pressKey(k, p);
      await settle(t, 2);
    }

    const a = (LogicalKeyboardKey.gameButtonA, PhysicalKeyboardKey.gameButtonA);
    await button(a.$1, a.$2);
    expect(name.text, 'й');
    pad.section(-1); // The left bumper: one capital.
    await settle(t, 2);
    await button(a.$1, a.$2);
    await button(a.$1, a.$2);
    expect(name.text, 'йЙй');
    pad.search(); // Y: a space.
    pad.section(1); // The right bumper: the next alphabet.
    await settle(t, 2);
    expect(keyboard().alphabet, TvAlphabet.uk);
    expect(name.text, 'йЙй ');
    await button(
      LogicalKeyboardKey.mediaRewind,
      PhysicalKeyboardKey.mediaRewind,
    );
    await button(
      LogicalKeyboardKey.gameButtonX,
      PhysicalKeyboardKey.gameButtonX,
    );
    expect(name.text, 'йЙ ', reason: 'before the caret');
    expect(s.tvMode.on, isTrue);
    pad.settings(); // Start: done, not the menu.
    await settle(t, 6);
    expect(find.byKey(const ValueKey('tv-quick-menu')), findsNothing);
    await close(t);
  });

  for (final (size, name) in const [
    (1.0, '100'),
    (1.15, '115'),
    (1.3, '130'),
  ]) {
    testWidgets('$name %: every key is on the screen, none lower than 60', (
      t,
    ) async {
      await start(t, size: size);
      await show(
        t,
        _Form(name: TextEditingController(), pass: TextEditingController()),
      );
      final screen = Offset.zero & const Size(1920, 1080);
      for (final (r, row) in keyboard().plan!.rows.indexed) {
        for (final (i, k) in row.indexed) {
          final f = find.byKey(
            ValueKey(
              'tv-key-${k.does == TvKeyDoes.type ? k.text : k.does.name}',
            ),
          );
          final rect = t.getRect(f);
          expect(screen.contains(rect.topLeft), isTrue, reason: '$r $i');
          expect(rect.right, lessThanOrEqualTo(1920 - 60));
          expect(rect.bottom, lessThanOrEqualTo(1080 - 58));
          expect(rect.height, greaterThanOrEqualTo(59));
        }
      }
      await capture(t, 'dsn-070-$name');
      await close(t);
    });
  }

  for (final (size, name) in const [(1.0, ''), (1.3, '-130')]) {
    testWidgets(
      'Search$name: what is found is over the keys, «Up» goes to it',
      (t) async {
        await start(t, size: size);
        t.state<AppShellState>(find.byType(AppShell)).openSearch();
        await settle(t, 10);
        expect(_panel, findsOneWidget);
        expect(find.byKey(const ValueKey('tv-keyboard-text')), findsNothing);
        await press(t, LogicalKeyboardKey.gameButtonX); // Nothing to erase.
        keyboard().press(const TvKey(TvKeyDoes.language));
        keyboard().press(const TvKey(TvKeyDoes.language));
        await settle(t, 2);
        expect(keyboard().alphabet, TvAlphabet.en);
        await capture(t, 'dsn-070-search-empty$name');
        await type(t, 'qui');
        await settle(t, 14);
        final found = find.byKey(const ValueKey('search-while-typing'));
        expect(found, findsOneWidget);
        expect(
          t.getRect(found).bottom,
          lessThan(t.getRect(find.byKey(const ValueKey('tv-key-q'))).top),
        );
        await capture(t, 'dsn-070-search$name');
        while (keyboard().row > 0) {
          await press(t, LogicalKeyboardKey.arrowUp);
        }
        await press(t, LogicalKeyboardKey.arrowUp);
        await settle(t, 6);
        expect(_panel, findsNothing);
        expect(
          FocusManager.instance.primaryFocus!.context!
              .findAncestorWidgetOfExactType<TextField>(),
          isNull,
          reason: 'on a result',
        );
        await capture(t, 'dsn-070-search-results$name');
        await close(t);
      },
    );
  }

  testWidgets('a TV box has the system\'s: ours is not there', (t) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    await t.pumpWidget(
      testApp(await demoServices(), formFactor: FormFactor.tv),
    );
    await settle(t);
    expect(TvKeyboard.current.value, isNull);
    await show(
      t,
      _Form(name: TextEditingController(), pass: TextEditingController()),
    );
    expect(_panel, findsNothing);
    await close(t);
  });

  testWidgets('BUG-699: «Done» of the system\'s keyboard goes to what is under '
      'the field, which stands over the keys', (t) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    await t.pumpWidget(
      testApp(await demoServices(), formFactor: FormFactor.tv),
    );
    await settle(t);
    await show(
      t,
      Scaffold(
        body: SingleChildScrollView(
          child: Column(
            children: [
              const SizedBox(height: 300),
              const TextField(key: ValueKey('name'), autofocus: true),
              for (var i = 0; i < 12; i++)
                TextButton(
                  key: ValueKey('b$i'),
                  onPressed: () {},
                  child: Text('$i'),
                ),
            ],
          ),
        ),
      ),
    );
    await settle(t, 20);
    expect(t.getRect(find.byKey(const ValueKey('name'))).bottom, lessThan(270));
    await t.testTextInput.receiveAction(TextInputAction.done);
    await settle(t);
    expect(
      FocusManager.instance.primaryFocus!.context!
          .findAncestorWidgetOfExactType<TextButton>()!
          .key,
      const ValueKey('b0'),
    );
    await close(t);
  });

  testWidgets('BUG-699: the name of a new profile stands over the keys', (
    t,
  ) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    await t.pumpWidget(
      testApp(await demoServices(), formFactor: FormFactor.tv),
    );
    await settle(t);
    await show(t, const ProfileEditorScreen(kid: true));
    await settle(t, 20);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(t, 30);
    final name = find.byKey(const ValueKey('profile-name'));
    expect(t.testTextInput.hasAnyClients, isTrue);
    expect(t.getRect(name).bottom, lessThan(270));

    // What is no field stands clear of the lower edge, as before.
    await t.testTextInput.receiveAction(TextInputAction.done);
    await settle(t);
    for (var i = 0; i < 4; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(t, 20);
    }
    expect(
      FocusManager.instance.primaryFocus!.rect.bottom,
      lessThanOrEqualTo(540 - 10),
    );
    await close(t);
  });

  for (final ff in const [FormFactor.tv, FormFactor.desktop]) {
    testWidgets('BUG-731: «OK» twice at once opens one window ($ff)', (
      t,
    ) async {
      setSurface(t, const Size(960, 540), dpr: 2);
      await t.pumpWidget(testApp(await demoServices(), formFactor: ff));
      await settle(t);
      var opened = 0;
      await show(
        t,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              autofocus: true,
              onPressed: () {
                opened++;
                showPinDialog(
                  context,
                  title: 'PIN',
                  check: (_) async => PinCheck.wrong,
                ).ignore();
              },
              child: const Text('open'),
            ),
          ),
        ),
      );
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(t, 10);
      expect(opened, 1);
      expect(find.byKey(const ValueKey('pin-dialog')), findsOneWidget);
      await close(t);
    });
  }

  test('the rows: twelve letters each, and nothing twice', () {
    for (final kind in TvKeysKind.values) {
      for (final a in TvAlphabet.values) {
        for (final symbols in [false, true]) {
          final rows = tvKeyRows(kind, a, symbols: symbols);
          if (kind != TvKeysKind.digits) {
            for (final row in rows) {
              expect(
                row.fold(0.0, (w, k) => w + k.width),
                closeTo(tvKeysInRow, .01),
                reason: '$kind $a $symbols',
              );
            }
          }
          for (final row in rows.take(4)) {
            final all = [for (final k in row) '${k.does}${k.text}'];
            expect(all.toSet(), hasLength(all.length));
          }
        }
      }
    }
  });
}

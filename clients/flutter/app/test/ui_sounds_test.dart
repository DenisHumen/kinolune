// SPDX-License-Identifier: MPL-2.0
//
// UI-065: which interface sound plays for which action on TV (a fake
// backend records them), the setting «Звуки интерфейса» (on by default on
// TV, off on phones, ru/en/uk) and silence where it is off.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/errors/error_view.dart';
import 'package:kinolune/errors/friendly_errors.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/settings_tiles.dart';
import 'package:kinolune/widgets/tv_focus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_ui_sounds/pa_ui_sounds.dart';

import 'support/test_app.dart';

/// The app's sounds service recording into a fake backend; restored after
/// the test. [onByDefault] is what main() sets on TV; a [computer] has the
/// sounds in its TV mode.
FakeUiSoundsBackend _fakeSounds({
  bool supported = true,
  bool enabled = true,
  bool onByDefault = true,
  bool computer = false,
}) {
  final fake = FakeUiSoundsBackend(available: supported);
  var now = DateTime(2026, 12, 4);
  final sounds =
      UiSounds(
          backend: fake,
          // A second between sounds: the throttle never drops one here.
          clock: () => now = now.add(const Duration(seconds: 1)),
        )
        ..onByDefault = onByDefault
        ..supported = !computer
        ..enabled.value = enabled;
  final previous = UiSounds.debugReplace(sounds);
  addTearDown(() => UiSounds.debugReplace(previous));
  return fake;
}

Widget _host(Widget child, {bool tv = true}) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: TvFocusEngine(
    enabled: tv,
    child: Scaffold(body: Center(child: child)),
  ),
);

Widget _buttons() => Column(
  mainAxisSize: MainAxisSize.min,
  children: [
    for (final k in ['a', 'b', 'c'])
      TextButton(
        key: ValueKey(k),
        autofocus: k == 'a',
        onPressed: () {},
        child: Text(k),
      ),
    const SizedBox(width: 200, child: TextField(key: ValueKey('field'))),
  ],
);

Finder _page() => settingsContent();

void main() {
  group('TV remote', () {
    testWidgets('a D-pad move ticks, OK selects, Back goes back', (t) async {
      final fake = _fakeSounds();
      await t.pumpWidget(_host(_buttons()));
      await t.pump();
      fake.clear();

      await pressKey(t, LogicalKeyboardKey.arrowDown);
      await t.pump();
      expect(fake.sounds, [UiSound.focus]);

      fake.clear();
      await pressKey(t, LogicalKeyboardKey.select);
      await t.pump();
      await pressKey(t, LogicalKeyboardKey.enter);
      await t.pump();
      expect(fake.sounds, [UiSound.select, UiSound.select]);

      fake.clear();
      await pressKey(t, LogicalKeyboardKey.escape);
      await t.pump();
      await pressKey(t, LogicalKeyboardKey.gameButtonB);
      await t.pump();
      // The remote's Back (goBack) is the same handler; flutter_test cannot
      // simulate that key.
      expect(fake.sounds, [UiSound.back, UiSound.back]);
    });

    testWidgets('Enter in a text field is not a select', (t) async {
      final fake = _fakeSounds();
      await t.pumpWidget(_host(_buttons()));
      await t.tap(find.byKey(const ValueKey('field')));
      await t.pump();
      fake.clear();
      await pressKey(t, LogicalKeyboardKey.enter);
      await t.pump();
      expect(fake.sounds, isEmpty);
    });

    testWidgets('a held arrow: three steps are heard, the next press again', (
      t,
    ) async {
      final fake = _fakeSounds();
      await t.pumpWidget(
        _host(
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < 9; i++)
                TextButton(
                  autofocus: i == 0,
                  onPressed: () {},
                  child: Text('$i'),
                ),
            ],
          ),
        ),
      );
      await t.pump();
      fake.clear();
      await t.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
      await t.pump();
      for (var i = 0; i < 5; i++) {
        await t.sendKeyRepeatEvent(LogicalKeyboardKey.arrowDown);
        await t.pump();
      }
      await t.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
      await t.pump();
      expect(fake.sounds, List.filled(3, UiSound.focus));
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      await t.pump();
      expect(fake.sounds, List.filled(4, UiSound.focus));
    });

    testWidgets('a move that stays put is silent', (t) async {
      final fake = _fakeSounds();
      await t.pumpWidget(
        _host(
          TextButton(
            key: const ValueKey('only'),
            autofocus: true,
            onPressed: () {},
            child: const Text('only'),
          ),
        ),
      );
      await t.pump();
      fake.clear();
      await pressKey(t, LogicalKeyboardKey.arrowLeft);
      await t.pump();
      expect(fake.sounds, isEmpty);
    });

    testWidgets('without the TV engine (phone, desktop): no key sounds', (
      t,
    ) async {
      final fake = _fakeSounds();
      await t.pumpWidget(_host(_buttons(), tv: false));
      await t.pump();
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      await pressKey(t, LogicalKeyboardKey.enter);
      await pressKey(t, LogicalKeyboardKey.escape);
      await t.pump();
      expect(fake.sounds, isEmpty);
    });

    testWidgets('the setting off: silence', (t) async {
      final fake = _fakeSounds(enabled: false);
      await t.pumpWidget(_host(_buttons()));
      await t.pump();
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      await t.pump();
      await pressKey(t, LogicalKeyboardKey.enter);
      await pressKey(t, LogicalKeyboardKey.escape);
      await t.pump();
      expect(fake.played, isEmpty);
    });

    testWidgets('under a video: silence', (t) async {
      final fake = _fakeSounds();
      final release = UiSounds.instance.holdQuiet();
      await t.pumpWidget(_host(_buttons()));
      await t.pump();
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      await t.pump();
      await pressKey(t, LogicalKeyboardKey.enter);
      await t.pump();
      expect(fake.played, isEmpty);
      release();
      await pressKey(t, LogicalKeyboardKey.enter);
      await t.pump();
      expect(fake.sounds, [UiSound.select]);
    });
  });

  group('widgets', () {
    testWidgets('a switch: on and off', (t) async {
      final fake = _fakeSounds();
      var value = false;
      await t.pumpWidget(
        _host(
          StatefulBuilder(
            builder: (context, setState) => SettingsSwitchTile(
              key: const ValueKey('switch'),
              icon: Icons.volume_up,
              title: 'Switch',
              value: value,
              onChanged: (v) => setState(() => value = v),
            ),
          ),
        ),
      );
      await t.tap(find.byKey(const ValueKey('switch')));
      await t.pump();
      await t.tap(find.byType(Switch));
      await t.pump();
      expect(value, isFalse);
      expect(fake.sounds, [UiSound.toggleOn, UiSound.toggleOff]);
    });

    testWidgets('an error page sounds once, a card error does not', (t) async {
      final fake = _fakeSounds();
      await t.pumpWidget(
        _host(
          const Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              FriendlyErrorView(text: 'Failed', fix: ErrorFix.retry),
              FriendlyErrorView(
                text: 'In a card',
                fix: ErrorFix.retry,
                compact: true,
              ),
            ],
          ),
        ),
      );
      await t.pump();
      expect(fake.sounds, [UiSound.error]);
    });
  });

  group('app', () {
    testWidgets('TV: another section is a page change', (t) async {
      final fake = _fakeSounds();
      final s = await demoServices();
      setSurface(t, const Size(1920, 1080));
      await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
      await settle(t, 10);
      final shell = t.state<AppShellState>(find.byType(AppShell));
      fake.clear();
      shell.select(Section.home);
      await t.pump();
      expect(fake.sounds, isEmpty, reason: 'the section already open');
      shell.select(Section.settings);
      await settle(t, 4);
      expect(fake.sounds, contains(UiSound.page));
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    for (final (lang, title) in [
      ('en', 'Interface sounds'),
      ('ru', 'Звуки интерфейса'),
      ('uk', 'Звуки інтерфейсу'),
    ]) {
      testWidgets('TV ($lang): «Звуки интерфейса» on by default', (t) async {
        final fake = _fakeSounds(enabled: false);
        final prefs = MemoryPreferences();
        final s = await demoServices(preferences: prefs);
        await s.setLocale(Locale(lang));
        expect(s.uiSounds.enabled.value, isTrue, reason: 'on by default');
        setSurface(t, const Size(1920, 1080));
        await t.pumpWidget(
          testApp(s, section: Section.settings, formFactor: FormFactor.tv),
        );
        await settle(t, 8);
        const tile = ValueKey('settings-ui-sounds');
        // DSN-029: in the «interface» group of Settings.
        await openSettingsGroup(t, 'interface');
        await t.scrollUntilVisible(
          find.byKey(tile),
          200,
          scrollable: _page(),
          maxScrolls: 60,
        );
        await settle(t, 2);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('settings-section-ui-sounds')),
            matching: find.text(title),
          ),
          findsWidgets,
        );

        // Off: the switch's own sound plays, then nothing; kept.
        fake.clear();
        await t.tap(find.byKey(tile));
        await settle(t, 3);
        expect(s.uiSounds.enabled.value, isFalse);
        expect(prefs.values[Preferences.uiSounds], 'false');
        expect(fake.sounds, isEmpty, reason: 'off before the sound plays');
        // On again: the «on» sound is heard; the default is not stored.
        await t.tap(find.byKey(tile));
        await settle(t, 3);
        expect(s.uiSounds.enabled.value, isTrue);
        expect(prefs.values[Preferences.uiSounds], isNull);
        expect(fake.sounds, contains(UiSound.toggleOn));

        await s.setUiSoundsEnabled(false);
        final again = await demoServices(preferences: prefs);
        expect(again.uiSounds.enabled.value, isFalse, reason: 'kept');
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
      });
    }

    testWidgets('phone: off by default, can be turned on', (t) async {
      _fakeSounds(enabled: false, onByDefault: false);
      final prefs = MemoryPreferences();
      final s = await demoServices(preferences: prefs);
      expect(s.uiSounds.enabled.value, isFalse);
      await s.setUiSoundsEnabled(true);
      expect(prefs.values[Preferences.uiSounds], 'true');
      final again = await demoServices(preferences: prefs);
      expect(again.uiSounds.enabled.value, isTrue);
    });

    testWidgets('a computer: heard in the TV mode only, and its beginning and '
        'end (DSN-073)', (t) async {
      final fake = _fakeSounds(enabled: false, computer: true);
      final prefs = MemoryPreferences();
      final s = await demoServices(preferences: prefs);
      expect(s.uiSounds.enabled.value, isTrue, reason: 'on by default');
      expect(s.uiSounds.supported, isFalse);
      setSurface(t, const Size(1280, 720));
      await t.pumpWidget(testApp(s, formFactor: FormFactor.desktop));
      await settle(t, 8);
      final AppShellState shell = t.state(find.byType(AppShell));
      shell.select(Section.movies);
      await settle(t, 4);
      expect(fake.sounds, isEmpty);

      s.tvMode.toggle();
      await t.pump();
      expect(fake.sounds, [UiSound.lightsDown]);
      await settle(t, 40);
      expect(s.tvMode.on, isTrue);
      fake.clear();
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      await pressKey(t, LogicalKeyboardKey.arrowRight);
      expect(fake.sounds, contains(UiSound.focus));

      fake.clear();
      s.tvMode.toggle();
      await t.pump();
      expect(fake.sounds, [UiSound.lightsUp]);
      await settle(t, 40);
      expect(s.tvMode.on, isFalse);
      fake.clear();
      shell.select(Section.shows);
      await settle(t, 4);
      expect(fake.sounds, isEmpty);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('a computer: the switch stands with the TV mode', (t) async {
      final fake = _fakeSounds(enabled: false, computer: true);
      final prefs = MemoryPreferences();
      final s = await demoServices(preferences: prefs);
      setSurface(t, const Size(1280, 800));
      await t.pumpWidget(
        testApp(s, section: Section.settings, formFactor: FormFactor.desktop),
      );
      await settle(t, 8);
      await openSettingsGroup(t, 'interface');
      final tile = find.byKey(const ValueKey('settings-tv-sounds'));
      await t.scrollUntilVisible(
        tile,
        200,
        scrollable: _page(),
        maxScrolls: 60,
      );
      await settle(t, 2);
      expect(
        find.byKey(const ValueKey('settings-section-ui-sounds')),
        findsNothing,
      );
      await t.tap(tile);
      await settle(t, 3);
      expect(prefs.values[Preferences.uiSounds], 'false');
      await t.tap(tile);
      await settle(t, 3);
      expect(prefs.values[Preferences.uiSounds], isNull);
      expect(fake.sounds, [UiSound.toggleOn], reason: 'what was turned on');
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('desktop: no setting where nothing plays', (t) async {
      _fakeSounds(supported: false, computer: true);
      final s = await demoServices();
      setSurface(t, const Size(1280, 800));
      await t.pumpWidget(
        testApp(s, section: Section.settings, formFactor: FormFactor.desktop),
      );
      await settle(t, 8);
      expect(
        find.byKey(const ValueKey('settings-section-ui-sounds')),
        findsNothing,
      );
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  });
}

// SPDX-License-Identifier: MPL-2.0
//
// UI-062: which haptic event fires for which action (a fake backend
// records them), the setting «Тактильная отдача» on phones only, and
// silence on desktops and TVs.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/shell/phone_tab_bar.dart';
import 'package:kinolune/errors/error_view.dart';
import 'package:kinolune/errors/friendly_errors.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/library/library_queries.dart' show AlphabetEntry;
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/alphabet_scrubber.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:kinolune/widgets/k_slider.dart';
import 'package:kinolune/widgets/settings_tiles.dart';
import 'package:kinolune/widgets/undo_snack.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_haptics/pa_haptics.dart';

import 'support/test_app.dart';

/// A phone's haptics service recording into a fake backend; restored
/// after the test.
FakeHapticsBackend _fakeHaptics({bool supported = true}) {
  final fake = FakeHapticsBackend();
  var now = DateTime(2026, 12, 1);
  final previous = Haptics.debugReplace(
    Haptics(
      backend: fake,
      reduceMotion: () => false,
      // A second between events: the throttle never drops one here.
      clock: () => now = now.add(const Duration(seconds: 1)),
    )..supported = supported,
  );
  addTearDown(() => Haptics.debugReplace(previous));
  return fake;
}

/// The vibration with the film (PLAY-023) on a fake motor. Call after
/// [_fakeHaptics].
Future<FakeFilmHapticsBackend> _fakeFilm({
  bool supported = true,
  bool onByDefault = false,
}) async {
  final fake = FakeFilmHapticsBackend(isSupported: supported);
  final film = FilmHaptics(backend: fake)..onByDefault = onByDefault;
  await film.detect();
  final previous = FilmHaptics.debugReplace(film);
  addTearDown(() => FilmHaptics.debugReplace(previous));
  return fake;
}

Widget _host(Widget child, {FormFactor formFactor = FormFactor.phone}) =>
    FormFactorScope(
      formFactor: formFactor,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: Center(child: child)),
      ),
    );

Widget _box(String label) =>
    SizedBox(width: 120, height: 60, child: Center(child: Text(label)));

Finder _page() => settingsContent();

void main() {
  group('widgets', () {
    testWidgets('a button tap, a card tap, a long press', (t) async {
      final fake = _fakeHaptics();
      var taps = 0;
      await t.pumpWidget(
        _host(
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              KFocusable(
                key: const ValueKey('button'),
                onActivate: () => taps++,
                builder: (_, _) => _box('button'),
              ),
              KFocusable(
                key: const ValueKey('card'),
                haptic: HapticEvent.cardTap,
                onActivate: () => taps++,
                onContextMenu: (_) {},
                builder: (_, _) => _box('card'),
              ),
            ],
          ),
        ),
      );
      await t.tap(find.byKey(const ValueKey('button')));
      await t.tap(find.byKey(const ValueKey('card')));
      await t.longPress(find.byKey(const ValueKey('card')));
      await t.pump();
      expect(fake.events, [
        HapticEvent.tap,
        HapticEvent.cardTap,
        HapticEvent.longPress,
      ]);
      expect(taps, 2);
    });

    testWidgets('keys and the remote play nothing', (t) async {
      final fake = _fakeHaptics();
      var taps = 0;
      await t.pumpWidget(
        _host(
          KFocusable(
            autofocus: true,
            onActivate: () => taps++,
            builder: (_, _) => _box('button'),
          ),
        ),
      );
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pump();
      expect(taps, 1);
      expect(fake.events, isEmpty);
    });

    testWidgets('posters and cards feel like cards', (t) async {
      final fake = _fakeHaptics();
      final s = await demoServices();
      setSurface(t, const Size(412, 915));
      await t.pumpWidget(testApp(s, formFactor: FormFactor.phone));
      await settle(t, 10);
      final card = find.descendant(
        of: find.byWidgetPredicate(
          (w) => w is PosterCard || w is LandscapeCard,
        ),
        matching: find.byType(KFocusable),
      );
      expect(card, findsWidgets);
      await t.tap(card.first);
      await settle(t, 4);
      expect(fake.events.first, HapticEvent.cardTap);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('a switch: a click on, a tick off', (t) async {
      final fake = _fakeHaptics();
      var value = false;
      await t.pumpWidget(
        _host(
          StatefulBuilder(
            builder: (context, setState) => SettingsSwitchTile(
              key: const ValueKey('switch'),
              icon: Icons.vibration,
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
      expect(fake.events, [HapticEvent.toggleOn, HapticEvent.toggleOff]);
      expect(value, isFalse);
    });

    testWidgets('another option picked is a selection', (t) async {
      final fake = _fakeHaptics();
      var value = 1;
      await t.pumpWidget(
        _host(
          StatefulBuilder(
            builder: (context, setState) => SettingsChoiceTile<int>(
              key: const ValueKey('choice'),
              icon: Icons.tune,
              title: 'Choice',
              value: value,
              options: const [1, 2, 3],
              label: (v) => '$v',
              onChanged: (v) => setState(() => value = v),
            ),
          ),
        ),
      );
      await t.tap(find.byKey(const ValueKey('choice')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('choice-2')));
      await t.pumpAndSettle();
      expect(value, 3);
      expect(fake.events, [HapticEvent.tap, HapticEvent.selection]);
    });

    testWidgets('the A–Z strip ticks once per letter', (t) async {
      final fake = _fakeHaptics();
      final picked = <String>[];
      await t.pumpWidget(
        _host(
          SizedBox(
            height: 300,
            width: 40,
            child: AlphabetScrubber(
              key: const ValueKey('az'),
              entries: [
                for (final (i, l) in ['A', 'B', 'C', 'D'].indexed)
                  AlphabetEntry(letter: l, offset: i * 10, count: 10),
              ],
              onSelected: (e) => picked.add(e.letter),
            ),
          ),
        ),
      );
      final a = t.getCenter(find.byKey(const ValueKey('alpha-A')));
      final g = await t.startGesture(a);
      for (var i = 0; i < 12; i++) {
        await g.moveBy(const Offset(0, 6));
        await t.pump();
      }
      await g.up();
      await t.pump();
      expect(picked, isNotEmpty);
      expect(fake.events, List.filled(picked.length, HapticEvent.pickerTick));
    });

    testWidgets('success, warning and error', (t) async {
      final fake = _fakeHaptics();
      late BuildContext ctx;
      await t.pumpWidget(
        _host(
          Builder(
            builder: (context) {
              ctx = context;
              return const SizedBox();
            },
          ),
        ),
      );
      // The clipboard answers outside the fake clock.
      await t.runAsync(() => copyLink(ctx, 'https://example.org'));
      await t.pump();
      expect(fake.events, [HapticEvent.success]);

      fake.clear();
      final undo = showUndoSnack(
        ScaffoldMessenger.of(ctx),
        message: 'Removed',
        undoLabel: 'Undo',
      );
      await t.pump();
      expect(fake.events, [HapticEvent.warning]);
      ScaffoldMessenger.of(ctx).hideCurrentSnackBar();
      await t.pumpAndSettle();
      var undone = true;
      unawaited(undo.then((v) => undone = v));
      await t.pump();
      expect(undone, isFalse);

      fake.clear();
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
      // Only the full error, once, not the one inside a card.
      expect(fake.events, [HapticEvent.error]);
    });
  });

  group('app', () {
    testWidgets('another tab of the bottom bar is a page change', (t) async {
      final fake = _fakeHaptics();
      final s = await demoServices();
      setSurface(t, const Size(412, 915));
      await t.pumpWidget(testApp(s, formFactor: FormFactor.phone));
      await settle(t, 10);
      fake.clear();
      final bar = find.byType(PhoneTabBar);
      await t.tap(find.descendant(of: bar, matching: find.text('Home')).first);
      await settle(t, 4);
      expect(fake.events, isEmpty, reason: 'the tab that is already open');
      await t.tap(
        find.descendant(of: bar, matching: find.text('Library')).first,
      );
      await settle(t, 6);
      expect(fake.events, [HapticEvent.pageChange]);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    for (final (lang, title, strength, strong) in [
      ('en', 'Haptic feedback', 'Strength', 'Strong'),
      ('ru', 'Тактильная отдача', 'Сила отдачи', 'Сильная'),
      ('uk', 'Тактильний відгук', 'Сила відгуку', 'Сильна'),
    ]) {
      testWidgets('phone ($lang): «Тактильная отдача» and its strength', (
        t,
      ) async {
        final fake = _fakeHaptics();
        final prefs = MemoryPreferences();
        final s = await demoServices(preferences: prefs);
        await s.setLocale(Locale(lang));
        expect(s.haptics.enabled.value, isTrue, reason: 'on by default');
        setSurface(t, const Size(412, 915));
        await t.pumpWidget(
          testApp(s, section: Section.settings, formFactor: FormFactor.phone),
        );
        await settle(t, 8);
        const section = ValueKey('settings-section-haptics');
        // DSN-029: in the «interface» group of Settings.
        await openSettingsGroup(t, 'interface');
        await t.scrollUntilVisible(
          find.byKey(const ValueKey('settings-haptics-intensity')),
          200,
          scrollable: _page(),
          maxScrolls: 40,
        );
        await settle(t, 2);
        expect(find.byKey(section), findsOneWidget);
        expect(
          find.descendant(of: find.byKey(section), matching: find.text(title)),
          findsWidgets,
        );
        expect(find.text(strength), findsOneWidget);

        // Strength: the new one is felt at once and kept.
        fake.clear();
        await t.ensureVisible(
          find.byKey(const ValueKey('settings-haptics-intensity')),
        );
        await settle(t, 3);
        await t.tap(find.byKey(const ValueKey('settings-haptics-intensity')));
        await settle(t, 4);
        expect(find.text(strong), findsOneWidget);
        await t.tap(find.byKey(const ValueKey('settings-haptics-intensity-2')));
        await settle(t, 4);
        expect(s.haptics.intensity.value, HapticIntensity.strong);
        expect(prefs.values[Preferences.hapticsIntensity], 'strong');
        expect(fake.played, [
          (HapticEvent.tap, HapticIntensity.medium),
          (HapticEvent.selection, HapticIntensity.medium),
          (HapticEvent.toggleOn, HapticIntensity.strong),
        ]);

        // Off: the last tick is felt, then nothing; the strength row goes.
        fake.clear();
        await t.ensureVisible(find.byKey(const ValueKey('settings-haptics')));
        await settle(t, 3);
        await t.tap(find.byKey(const ValueKey('settings-haptics')));
        await settle(t, 4);
        expect(s.haptics.enabled.value, isFalse);
        expect(prefs.values[Preferences.hapticsEnabled], 'false');
        expect(fake.events, [HapticEvent.toggleOff]);
        expect(
          find.byKey(const ValueKey('settings-haptics-intensity')),
          findsNothing,
        );
        await t.ensureVisible(find.byKey(const ValueKey('settings-haptics')));
        await settle(t, 3);
        await t.tap(find.byKey(const ValueKey('settings-haptics')));
        await settle(t, 4);
        expect(fake.events, [HapticEvent.toggleOff, HapticEvent.toggleOn]);
        expect(prefs.values[Preferences.hapticsEnabled], isNull);

        // Kept over a restart.
        final again = await demoServices(preferences: prefs);
        expect(again.haptics.intensity.value, HapticIntensity.strong);
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
      });
    }

    testWidgets('phone: «Вибрация в такт звуку» where the motor can', (
      t,
    ) async {
      _fakeHaptics();
      final film = await _fakeFilm(onByDefault: true);
      final prefs = MemoryPreferences();
      final s = await demoServices(preferences: prefs);
      expect(s.filmHaptics.enabled.value, isTrue, reason: 'an iPhone');
      setSurface(t, const Size(412, 915));
      await t.pumpWidget(
        testApp(s, section: Section.settings, formFactor: FormFactor.phone),
      );
      await settle(t, 8);
      await openSettingsGroup(t, 'interface');
      const loud = ValueKey('settings-haptics-film-loud');
      const strength = ValueKey('settings-haptics-film-strength');
      const toggle = ValueKey('settings-haptics-film');
      await t.scrollUntilVisible(
        find.byKey(loud),
        200,
        scrollable: _page(),
        maxScrolls: 40,
      );
      await settle(t, 2);
      expect(find.text('80 %'), findsOneWidget);

      // Letting the slider go plays the new strength and keeps it.
      final slider = t.widget<KSlider>(find.byKey(strength));
      slider.onChanged!(0.5);
      await t.pump();
      expect(find.text('50 %'), findsOneWidget);
      expect(film.batches, isEmpty, reason: 'not while it moves');
      slider.onChangeEnd!(0.5);
      await settle(t, 2);
      expect(film.batches.single.hits.single.intensity, 0.5);
      expect(prefs.values[Preferences.filmHapticsStrength], '50');

      await t.tap(find.byKey(loud));
      await settle(t, 2);
      expect(prefs.values[Preferences.filmHapticsLoudOnly], 'true');

      await t.ensureVisible(find.byKey(toggle));
      await settle(t, 2);
      await t.tap(find.byKey(toggle));
      await settle(t, 2);
      expect(prefs.values[Preferences.filmHaptics], 'false');
      expect(find.byKey(strength), findsNothing);
      expect(find.byKey(loud), findsNothing);

      // Kept over a restart.
      final again = await demoServices(preferences: prefs);
      expect(again.filmHaptics.enabled.value, isFalse);
      expect(again.filmHaptics.strength.value, 0.5);
      expect(again.filmHaptics.loudOnly.value, isTrue);

      // The general switch hides it.
      await s.setHapticsEnabled(false);
      await settle(t, 2);
      expect(find.byKey(toggle), findsNothing);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('a phone whose motor cannot: no such setting', (t) async {
      _fakeHaptics();
      await _fakeFilm(supported: false);
      final s = await demoServices();
      expect(s.filmHaptics.enabled.value, isFalse, reason: 'not an iPhone');
      setSurface(t, const Size(412, 915));
      await t.pumpWidget(
        testApp(s, section: Section.settings, formFactor: FormFactor.phone),
      );
      await settle(t, 8);
      await openSettingsGroup(t, 'interface');
      await t.scrollUntilVisible(
        find.byKey(const ValueKey('settings-haptics-intensity')),
        200,
        scrollable: _page(),
        maxScrolls: 40,
      );
      expect(find.byKey(const ValueKey('settings-haptics-film')), findsNothing);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    for (final ff in [FormFactor.desktop, FormFactor.tv]) {
      testWidgets('${ff.name}: no setting and no haptics', (t) async {
        final fake = _fakeHaptics(supported: false);
        final s = await demoServices();
        setSurface(
          t,
          ff == FormFactor.tv ? const Size(1920, 1080) : const Size(1280, 800),
        );
        await t.pumpWidget(
          testApp(s, section: Section.settings, formFactor: ff),
        );
        await settle(t, 8);
        expect(
          find.byKey(const ValueKey('settings-section-haptics')),
          findsNothing,
        );
        await t.tap(find.byType(KFocusable).first);
        await settle(t, 4);
        expect(fake.played, isEmpty);
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
      });
    }
  });

  test('a stored «off» and strength are restored', () async {
    _fakeHaptics();
    final prefs = MemoryPreferences()
      ..values[Preferences.hapticsEnabled] = 'false'
      ..values[Preferences.hapticsIntensity] = 'light';
    final s = await demoServices(preferences: prefs);
    expect(s.haptics.enabled.value, isFalse);
    expect(s.haptics.intensity.value, HapticIntensity.light);
  });
}

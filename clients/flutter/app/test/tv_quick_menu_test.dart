// SPDX-License-Identifier: MPL-2.0
//
// DSN-064: the quick menu of the TV mode. It opens from the clock, the menu
// button of a gamepad and «Back» on Home of a computer, always on the same
// line; the choice of a tile stays inside the panel; the App Lock closes it;
// every line is on the screen at every size of the interface.

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/features/music/music_queue_store.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/app_menu.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/platform/system_transparency.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/screens/settings_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/theme/kinolune_theme.dart' show KColors;
import 'package:kinolune/tv_mode/quick_menu/quick_menu.dart';
import 'package:kinolune/tv_mode/pad_actions.dart';
import 'package:kinolune/tv_mode/tv_root.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaGlassSettings;
import 'package:pa_player/pa_player.dart' show SleepTimerOption;

import 'support/test_app.dart' hide pressKey;

final _menu = find.byKey(const ValueKey('tv-quick-menu'));
Finder _key(String k) => find.byKey(ValueKey(k));

/// Whether the remote stands on [f].
bool _on(Finder f) {
  final ctx = FocusManager.instance.primaryFocus?.context as Element?;
  return ctx != null &&
      find
          .descendant(
            of: f,
            matching: find.byElementPredicate((e) => identical(e, ctx)),
            matchRoot: true,
          )
          .evaluate()
          .isNotEmpty;
}

TvRootState _root(WidgetTester t) => t.state(find.byType(TvRoot));

Future<void> _press(WidgetTester t, LogicalKeyboardKey key) async {
  await t.sendKeyEvent(key);
  await settle(t, 6);
}

void main() {
  setUpAll(loadAppFonts);

  /// A computer in the TV mode, or a TV box.
  Future<AppServices> open(
    WidgetTester t, {
    bool box = false,
    double size = 1,
    Locale locale = const Locale('ru'),
  }) async {
    setSurface(t, const Size(1920, 1080), dpr: 1);
    final s = await demoServices();
    await s.setLocale(locale);
    await s.tvMode.load();
    await s.tvMode.setInterfaceSize(size);
    await t.pumpWidget(
      testApp(s, formFactor: box ? FormFactor.tv : FormFactor.desktop),
    );
    await settle(t);
    if (!box) {
      s.tvMode.set(true);
      await settle(t);
    }
    return s;
  }

  testWidgets('BUG-669: the panel is of the glass of the app', (t) async {
    final s = await open(t, box: true);
    await t.tap(_key('nav-tv-clock'));
    await settle(t, 8);
    PaGlassSettings glass() => PaGlassSettings.maybeOf(t.element(_menu))!;
    // The spare scheme has a white veil: white words were lost on it.
    expect(glass().scheme, KColors.glass);
    expect(glass().scheme.thick.tint.computeLuminance(), lessThan(.1));
    await s.setReduceTransparencyMode(ReduceTransparencyMode.on);
    await settle(t);
    expect(glass().reduceTransparency, isTrue);
  });

  testWidgets('from the clock, on the way out, and back to the clock', (
    t,
  ) async {
    final s = await open(t);
    expect(_menu, findsNothing);
    await t.tap(_key('nav-tv-clock'));
    await settle(t, 8);
    expect(_menu, findsOneWidget);
    expect(_on(_key('tv-quick-window')), isTrue, reason: 'the first line');

    await _press(t, LogicalKeyboardKey.escape);
    expect(_menu, findsNothing);
    expect(s.tvMode.on, isTrue, reason: 'one step a press');

    await t.tap(_key('nav-tv-clock'));
    await settle(t, 8);
    await _press(t, LogicalKeyboardKey.enter);
    await throughCurtain(t);
    expect(s.tvMode.on, isFalse);
    expect(_menu, findsNothing);
  });

  testWidgets('BUG-814: a screen reader hears every name once', (t) async {
    final semantics = t.ensureSemantics();
    await open(t);

    /// Controls that say their name and then the words of it again.
    List<String> twice() {
      final found = <String>[];
      void walk(SemanticsNode n) {
        final data = n.getSemanticsData();
        final [name, ...words] = [
          for (final w in data.label.split('\n')) w.trim(),
        ];
        if (data.hasAction(SemanticsAction.tap) &&
            words.any((w) => w.isNotEmpty && name.contains(w))) {
          found.add(data.label);
        }
        n.visitChildren((c) {
          walk(c);
          return true;
        });
      }

      walk(t.getSemantics(find.byType(MaterialApp)));
      return found;
    }

    expect(twice(), isEmpty, reason: 'the bar');
    await t.tap(_key('nav-tv-clock'));
    await settle(t, 8);
    expect(twice(), isEmpty, reason: 'the tiles');
    final volume = t.getSemantics(_key('tv-quick-volume')).getSemanticsData();
    expect('${volume.label} ${volume.value}', 'Громкость 100 %');
    await t.tap(_key('tv-quick-size'));
    await settle(t, 8);
    expect(twice(), isEmpty, reason: 'the sizes');
    await _press(t, LogicalKeyboardKey.escape);
    await t.tap(_key('tv-quick-notices'));
    await settle(t, 8);
    expect(twice(), isEmpty, reason: 'the messages');
    semantics.dispose();
  });

  testWidgets('«Back» on Home of a computer asks how to get out', (t) async {
    await open(t);
    final shell = t.state<AppShellState>(find.byType(AppShell));
    shell.select(Section.movies);
    await settle(t);
    for (var i = 0; i < 6 && _menu.evaluate().isEmpty; i++) {
      shell.back();
      await settle(t, 6);
    }
    expect(shell.section, Section.home);
    expect(_menu, findsOneWidget);
  });

  testWidgets('«Back» on Home of a TV box leaves to the system', (t) async {
    await open(t, box: true);
    final shell = t.state<AppShellState>(find.byType(AppShell));
    for (var i = 0; i < 4; i++) {
      shell.back();
      await settle(t, 4);
    }
    expect(_menu, findsNothing);
  });

  testWidgets('a TV box: no window to go back to, the first tile first', (
    t,
  ) async {
    await open(t, box: true);
    await t.tap(_key('nav-tv-clock'));
    await settle(t, 8);
    expect(_key('tv-quick-window'), findsNothing);
    expect(_key('tv-quick-exit'), findsOneWidget);
    expect(_on(_key('tv-quick-sound')) || _on(_key('tv-quick-size')), isTrue);
  });

  testWidgets('the menu button of a gamepad opens and closes it', (t) async {
    final s = await open(t);
    final pad = ShellPadActions(() => s.tvMode, tv: () => _root(t));
    pad.settings();
    await settle(t, 6);
    expect(_menu, findsOneWidget);
    pad.settings();
    await settle(t, 6);
    expect(_menu, findsNothing);
    expect(t.state<AppShellState>(find.byType(AppShell)).section, Section.home);
  });

  testWidgets('the size is chosen inside the panel; back to its tile', (
    t,
  ) async {
    final s = await open(t);
    toggleTvQuickMenu(_root(t));
    await settle(t, 6);
    await t.tap(_key('tv-quick-size'));
    await settle(t, 6);
    expect(_on(_key('tv-quick-option-0')), isTrue, reason: 'the chosen one');

    // «Back» leaves the choice, not the menu.
    await _press(t, LogicalKeyboardKey.escape);
    expect(_menu, findsOneWidget);
    expect(_on(_key('tv-quick-size')), isTrue);

    await _press(t, LogicalKeyboardKey.enter);
    await _press(t, LogicalKeyboardKey.arrowDown);
    await _press(t, LogicalKeyboardKey.enter);
    expect(s.tvMode.interfaceSize, 1.15);
    expect(_menu, findsOneWidget);
    expect(_on(_key('tv-quick-size')), isTrue);
  });

  testWidgets('the timer stops the music and says what is left', (t) async {
    final s = await open(t);
    final tracks = await libraryMusic(s.library).musicTracks().first;
    await s.music.play([musicRequest(tracks.first)]);
    await settle(t);
    await t.tap(_key('nav-tv-clock'));
    await settle(t, 6);
    final value = find.descendant(
      of: _key('tv-quick-timer'),
      matching: find.text('Выключен'),
    );
    expect(value, findsOneWidget);
    await t.tap(_key('tv-quick-timer'));
    await settle(t, 6);
    // The end of an episode is asked for in the player.
    expect(find.text('15 мин'), findsOneWidget);
    expect(find.text('90 мин'), findsOneWidget);
    await t.tap(find.text('15 мин'));
    await settle(t, 6);
    expect(_on(_key('tv-quick-timer')), isTrue);
    expect(s.sleepTimer.option, SleepTimerOption.minutes15);
    expect(
      find.descendant(
        of: _key('tv-quick-timer'),
        matching: find.text('15 мин'),
      ),
      findsOneWidget,
    );
    expect(s.music.playing, isTrue);
    s.sleepTimer.background!.sleepPause();
    await settle(t);
    expect(s.music.playing, isFalse);
    s.sleepTimer.cancel();
    await s.music.stop();
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('Settings open under it', (t) async {
    await open(t);
    toggleTvQuickMenu(_root(t));
    await settle(t, 6);
    await t.tap(_key('tv-quick-settings'));
    await settle(t);
    expect(_menu, findsNothing);
    expect(
      t.state<AppShellState>(find.byType(AppShell)).section,
      Section.settings,
    );
    // BUG-695: it stayed on the clock.
    final focused = FocusManager.instance.primaryFocus!.context!;
    expect(focused.findAncestorWidgetOfExactType<SettingsScreen>(), isNotNull);
  });

  testWidgets('«Exit» asks the app to end', (t) async {
    var asked = 0;
    final before = ShellMenuActions.quitApp;
    ShellMenuActions.quitApp = () async => asked++;
    addTearDown(() => ShellMenuActions.quitApp = before);
    await open(t);
    toggleTvQuickMenu(_root(t));
    await settle(t, 6);
    await t.tap(_key('tv-quick-exit'));
    await settle(t, 6);
    expect(asked, 1);
  });

  testWidgets('a click past the panel closes it', (t) async {
    await open(t);
    toggleTvQuickMenu(_root(t));
    await settle(t, 6);
    await t.tapAt(const Offset(200, 600));
    await settle(t, 6);
    expect(_menu, findsNothing);
  });

  testWidgets('App Lock: it closes and does not open over the PIN', (t) async {
    setSurface(t, const Size(960, 540));
    final root = GlobalKey<TvRootState>();
    var locked = false;
    late StateSetter set;
    await t.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (_, s) {
            set = s;
            return TvRoot(
              key: root,
              enabled: true,
              locked: locked,
              child: const SizedBox(),
            );
          },
        ),
      ),
    );
    const slot = TvSlot.quickMenu;
    expect(root.currentState!.show(slot, (_) => const Text('open')), isTrue);
    await t.pump();
    expect(find.text('open'), findsOneWidget);
    set(() => locked = true);
    await t.pump();
    await t.pump();
    expect(find.text('open'), findsNothing);
    expect(root.currentState!.show(slot, (_) => const Text('open')), isFalse);
    await t.pump();
    expect(find.text('open'), findsNothing);
    set(() => locked = false);
    await t.pump();
    expect(root.currentState!.show(slot, (_) => const Text('open')), isTrue);
    await t.pumpWidget(const SizedBox());
    await t.pump();
  });

  testWidgets('the volume: left and right, «OK» is silence and back', (
    t,
  ) async {
    final s = await open(t);
    s.loudness.value = 50;
    toggleTvQuickMenu(_root(t));
    await settle(t, 6);
    final line = _key('tv-quick-volume');
    for (var i = 0; i < 8 && !_on(line); i++) {
      await _press(t, LogicalKeyboardKey.arrowUp);
    }
    expect(_on(line), isTrue);
    await _press(t, LogicalKeyboardKey.arrowRight);
    await _press(t, LogicalKeyboardKey.arrowRight);
    expect(s.loudness.value, 60);
    await _press(t, LogicalKeyboardKey.arrowLeft);
    expect(s.loudness.value, 55);
    expect(_on(line), isTrue, reason: 'the arrows are its own');
    await capture(t, 'dsn-064-volume');
    await _press(t, LogicalKeyboardKey.enter);
    expect(s.loudness.value, 0);
    await _press(t, LogicalKeyboardKey.enter);
    expect(s.loudness.value, 55);
    // Kept for the next start.
    await t.pump(const Duration(seconds: 1));
    expect(await s.preferences.read(Preferences.loudness), '55');
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  for (final locale in AppLocalizations.supportedLocales.where(
    (l) =>
        const {'ru', 'uk', 'en'}.contains(l.languageCode) &&
        l.countryCode == null,
  )) {
    for (final size in const [1.0, 1.15, 1.3]) {
      testWidgets('${locale.languageCode} at ${(size * 100).round()} %: every '
          'line can be reached and seen', (t) async {
        await open(t, size: size, locale: locale);
        toggleTvQuickMenu(_root(t));
        await settle(t, 6);
        expect(t.takeException(), isNull);
        await capture(
          t,
          'dsn-064-${locale.languageCode}-${(size * 100).round()}',
        );
        final panel = t.getRect(_menu);
        final seen = <String>{};
        void look() {
          for (final k in [
            'tv-quick-volume',
            'tv-quick-sound',
            'tv-quick-timer',
            'tv-quick-size',
            'tv-quick-notices',
            'tv-quick-settings',
            'tv-quick-window',
            'tv-quick-exit',
          ]) {
            if (!_on(_key(k))) continue;
            seen.add(k);
            final r = t.getRect(_key(k));
            expect(
              panel.contains(r.topLeft) && panel.contains(r.bottomRight),
              isTrue,
              reason: '$k at $r is not whole in $panel',
            );
          }
        }

        look();
        for (var i = 0; i < 6; i++) {
          await _press(t, LogicalKeyboardKey.arrowDown);
          look();
        }
        for (var i = 0; i < 8; i++) {
          await _press(t, LogicalKeyboardKey.arrowUp);
          look();
          for (final side in [
            LogicalKeyboardKey.arrowRight,
            LogicalKeyboardKey.arrowLeft,
          ]) {
            await _press(t, side);
            look();
          }
        }
        expect(seen, containsAll(['tv-quick-size', 'tv-quick-window']));
        expect(seen, contains('tv-quick-notices'));
        expect(seen, containsAll(['tv-quick-settings', 'tv-quick-exit']));
        expect(t.takeException(), isNull);
      });
    }
  }
}

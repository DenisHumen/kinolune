// SPDX-License-Identifier: MPL-2.0
//
// DSN-064: the top bar of a TV. A section opens when the focus has stood on
// it, or at once with «OK» or «Down»; the search and the settings only with
// «OK»; down the page the bar leaves and comes back with the focus; no word
// is cut at any size of the interface.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/features/music/music_queue_store.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/platform/key_press.dart' show sendKeyEvent;
import 'package:kinolune/screens/home_screen.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/screens/routes.dart';
import 'package:kinolune/screens/settings_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/tv_mode/parts/tv_parts.dart';
import 'package:kinolune/tv_mode/shell/tv_now_playing.dart';
import 'package:kinolune/tv_mode/shell/tv_top_bar.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' show NowPlayingBar, NowPlayingScreen;

import 'support/test_app.dart' hide pressKey;

AppShellState _shell(WidgetTester t) => t.state(find.byType(AppShell));

/// The simulated keyboard of the tests has no «Back» of a remote.
void _send<T extends KeyEvent>(LogicalKeyboardKey key) {
  const at = Duration.zero;
  final physical = PhysicalKeyboardKey(key.keyId);
  sendKeyEvent(switch (T) {
    const (KeyDownEvent) => KeyDownEvent(
      logicalKey: key,
      physicalKey: physical,
      timeStamp: at,
    ),
    const (KeyRepeatEvent) => KeyRepeatEvent(
      logicalKey: key,
      physicalKey: physical,
      timeStamp: at,
    ),
    _ => KeyUpEvent(logicalKey: key, physicalKey: physical, timeStamp: at),
  });
}

Finder _tab(Section s) => find.byKey(ValueKey('tv-tab-${s.name}'));
FocusNode get _focus => FocusManager.instance.primaryFocus!;

double _shown(WidgetTester t) => t
    .widget<AnimatedOpacity>(
      find
          .descendant(
            of: find.byKey(const ValueKey('tv-top-bar')),
            matching: find.byType(AnimatedOpacity),
          )
          .first,
    )
    .opacity;

void main() {
  setUpAll(loadAppFonts);

  Future<AppServices> open(
    WidgetTester t, {
    double size = 1,
    Locale locale = const Locale('ru'),
  }) async {
    setSurface(t, const Size(1920, 1080), dpr: 1);
    final s = await demoServices();
    await s.setLocale(locale);
    await s.tvMode.setInterfaceSize(size);
    await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
    await settle(t);
    _shell(t).menuFocus[Section.home]!.requestFocus();
    await t.pump();
    return s;
  }

  testWidgets('a section opens where the focus stays, not on the way', (
    t,
  ) async {
    await open(t);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump(const Duration(milliseconds: 200));
    expect(_shell(t).menuFocus[Section.movies]!.hasFocus, isTrue);
    expect(_shell(t).section, Section.home, reason: 'on the way');
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump(const Duration(milliseconds: 300));
    expect(_shell(t).section, Section.home);
    await t.pump(const Duration(milliseconds: 150));
    expect(_shell(t).section, Section.shows);
    await settle(t);
    expect(_shell(t).menuFocus[Section.shows]!.hasFocus, isTrue);
  });

  for (final key in [LogicalKeyboardKey.select, LogicalKeyboardKey.arrowDown]) {
    testWidgets('${key.keyLabel} opens it at once and goes into it', (t) async {
      await open(t);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pump(const Duration(milliseconds: 50));
      await t.sendKeyEvent(key);
      await t.pump();
      expect(_shell(t).section, Section.movies);
      await settle(t);
      expect(_shell(t).menuFocus.values.any((n) => n.hasFocus), isFalse);
      final nav = _shell(t).navigatorOf(Section.movies)!;
      expect(nav.context.findRenderObject(), isNotNull);
      expect(
        _focus.context!.findAncestorStateOfType<NavigatorState>(),
        nav,
        reason: 'the focus is on the page',
      );
    });
  }

  testWidgets('the search is one step left and opens only with «OK»', (
    t,
  ) async {
    await open(t);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.pump(const Duration(seconds: 2));
    expect(_shell(t).menuFocus[Section.search]!.hasFocus, isTrue);
    expect(_shell(t).section, Section.home);
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await settle(t);
    expect(_shell(t).section, Section.search);
  });

  for (final scale in [1.0, 1.3]) {
    testWidgets('from end to end and back with the arrows, x$scale', (t) async {
      t.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(t.platformDispatcher.clearAllTestValues);
      await open(t);
      final menu = _shell(t).menuFocus;
      Future<List<Object>> walk(LogicalKeyboardKey key) async {
        final seen = <Object>[];
        for (var i = 0; i < 12; i++) {
          await t.sendKeyEvent(key);
          await t.pump(const Duration(milliseconds: 50));
          final at = _focus.context!
              .findAncestorWidgetOfExactType<KFocusable>()!
              .key!;
          if (seen.isNotEmpty && seen.last == at) break;
          seen.add(at);
          final screen =
              Offset.zero & t.view.physicalSize / t.view.devicePixelRatio;
          expect(screen.contains(_focus.rect.center), isTrue, reason: '$at');
        }
        return seen;
      }

      menu[Section.search]!.requestFocus();
      await t.pump();
      final right = await walk(LogicalKeyboardKey.arrowRight);
      expect(right.last, const ValueKey('nav-tv-clock'));
      expect(right[right.length - 2], const ValueKey('tv-tab-settings'));
      final left = await walk(LogicalKeyboardKey.arrowLeft);
      expect(left.where((k) => k != const ValueKey('nav-tv-profile')), [
        ...right.reversed.skip(1),
        const ValueKey('tv-tab-search'),
      ]);
    });
  }

  testWidgets('what plays is a cover in the bar and opens the player', (
    t,
  ) async {
    final s = await open(t);
    final cover = find.byKey(const ValueKey('nav-tv-playing'));
    expect(cover, findsNothing);
    final tracks = await libraryMusic(s.library).musicTracks().first;
    await s.music.play([musicRequest(tracks.first)]);
    await settle(t);
    expect(cover, findsOneWidget);
    expect(find.byType(NowPlayingBar), findsNothing, reason: 'over the page');
    // First in the right capsule, inside of the glass.
    final gear = t.getRect(find.byKey(const ValueKey('tv-tab-settings')));
    expect(t.getRect(cover).right, lessThan(gear.left));
    expect(t.getRect(cover).height, closeTo(gear.height, 1));
    await capture(t, 'dsn-064-playing');

    _shell(t).menuFocus[Section.settings]!.requestFocus();
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.pump();
    expect(
      _focus.context!.findAncestorWidgetOfExactType<KFocusable>()!.key,
      const ValueKey('nav-tv-playing'),
    );
    await settle(t, 4);
    await capture(t, 'dsn-064-playing-focus');
    // The rim is outside of the cover: nothing may cut it off.
    for (final rim in find.byType(TvRim).evaluate()) {
      final button = rim.findAncestorWidgetOfExactType<KFocusable>()!;
      expect(button.clip, isFalse, reason: '${button.key}');
    }
    final share = t
        .widgetList<CustomPaint>(
          find.descendant(of: cover, matching: find.byType(CustomPaint)),
        )
        .map((p) => p.painter)
        .whereType<TvThread>();
    expect(share.single.share, inInclusiveRange(0, 1));
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await settle(t);
    expect(find.byType(NowPlayingScreen), findsOneWidget);
    await s.music.stop();
    await settle(t);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  for (final key in [
    LogicalKeyboardKey.escape,
    LogicalKeyboardKey.goBack,
    LogicalKeyboardKey.gameButtonB,
  ]) {
    testWidgets('${key.keyLabel}: held it is the quick menu, a press goes '
        'back', (t) async {
      await open(t);
      final shell = _shell(t)..select(Section.movies);
      shell.menuFocus[Section.movies]!.requestFocus();
      await settle(t);
      final menu = find.byKey(const ValueKey('tv-quick-menu'));

      _send<KeyDownEvent>(key);
      for (var i = 0; i < 5; i++) {
        await t.pump(const Duration(milliseconds: 110));
        _send<KeyRepeatEvent>(key);
      }
      await t.pump();
      expect(menu, findsNothing, reason: 'not yet 0.6 s');
      expect(shell.section, Section.movies, reason: 'a step on the way');
      await t.pump(const Duration(milliseconds: 60));
      await settle(t, 4);
      expect(menu, findsOneWidget);
      // What is left of the hold does not close it.
      _send<KeyRepeatEvent>(key);
      _send<KeyUpEvent>(key);
      await settle(t, 4);
      expect(menu, findsOneWidget);
      expect(shell.section, Section.movies);

      _send<KeyDownEvent>(key);
      _send<KeyUpEvent>(key);
      await settle(t);
      expect(menu, findsNothing);
      expect(shell.menuFocus[Section.movies]!.hasFocus, isTrue);
      _send<KeyDownEvent>(key);
      _send<KeyUpEvent>(key);
      await settle(t);
      expect(shell.section, Section.home);
    });
  }

  testWidgets('«Back» of the system on Home leaves the app of a TV box', (
    t,
  ) async {
    final asked = <String>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        asked.add(call.method);
        return null;
      },
    );
    await open(t);
    asked.clear();
    _send<KeyDownEvent>(LogicalKeyboardKey.goBack);
    _send<KeyUpEvent>(LogicalKeyboardKey.goBack);
    await settle(t);
    expect(asked, contains('SystemNavigator.pop'));
  });

  testWidgets('BUG-668: «Back» leaves the app from the menu, not from a card', (
    t,
  ) async {
    final asked = <String>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        asked.add(call.method);
        return null;
      },
    );
    Future<void> back() async {
      _send<KeyDownEvent>(LogicalKeyboardKey.goBack);
      _send<KeyUpEvent>(LogicalKeyboardKey.goBack);
      await settle(t);
    }

    await open(t);
    final home = _shell(t).menuFocus[Section.home]!;
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(t);
    expect(home.hasFocus, isFalse);
    // A page over Home and back: the card again.
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(t, 8);
    await back();
    expect(asked, isNot(contains('SystemNavigator.pop')));
    expect(home.hasFocus, isFalse);
    await back();
    expect(asked, isNot(contains('SystemNavigator.pop')));
    expect(home.hasFocus, isTrue);
    await back();
    expect(asked, contains('SystemNavigator.pop'));
  });

  testWidgets('leaving the bar before the time opens nothing', (t) async {
    await open(t);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump(const Duration(milliseconds: 100));
    _shell(t).menuFocus[Section.home]!.requestFocus();
    await t.pump(const Duration(seconds: 1));
    expect(_shell(t).section, Section.home);
  });

  testWidgets('down the page it leaves, with the focus it is back', (t) async {
    await open(t);
    expect(_shown(t), 1);
    for (var i = 0; i < 6; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(t, 6);
    }
    expect(_shell(t).barsOver.value, isTrue, reason: 'the page went on');
    expect(_shown(t), 0);
    _shell(t).menuFocus[Section.home]!.requestFocus();
    await settle(t, 6);
    expect(_shown(t), 1);
  });

  testWidgets('BUG-694: at the end of a page opened over Home an arrow stays '
      'in it', (t) async {
    final s = await open(t);
    final movie = (await s.library.movies().first).first;
    final nav = _shell(t).navigatorOf(Section.home)!;
    openItem(nav.context, movie);
    await settle(t, 20);
    final page = ModalRoute.of(t.element(find.byType(MovieDetailScreen)));
    final strayed = <FocusNode>[];
    void look() {
      final ctx = _focus.context;
      if (ctx != null && ModalRoute.of(ctx) != page) {
        strayed.add(_focus);
      }
    }

    FocusManager.instance.addListener(look);
    for (var i = 0; i < 14; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(t, 6);
      if (i > 5) expect(_shown(t), 0, reason: 'step $i');
    }
    for (final key in [
      LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.arrowLeft,
    ]) {
      await t.sendKeyEvent(key);
      await settle(t, 6);
      expect(_shown(t), 0);
    }
    FocusManager.instance.removeListener(look);
    expect(strayed, isEmpty);
  });

  testWidgets('BUG-730: Left and Right do not leave the PIN of the '
      'settings', (t) async {
    setSurface(t, const Size(1920, 1080), dpr: 1);
    final s = await demoServices(
      preferences: MemoryPreferences()
        ..values[Preferences.profilesPickerOnStart] = 'false',
      profiles: FakeProfiles.demo(kidActive: true),
    );
    await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
    await settle(t);
    _shell(t).openSection(Section.settings);
    await settle(t, 20);
    Finder key(String k) => find.byKey(ValueKey('pin-key-$k'));
    for (final (at, arrow) in const [
      ('1', LogicalKeyboardKey.arrowLeft),
      ('3', LogicalKeyboardKey.arrowRight),
    ]) {
      final box = t.getRect(key(at));
      final node =
          _focus.nearestScope!.traversalDescendants
              .followedBy(FocusManager.instance.rootScope.traversalDescendants)
              .firstWhere(
                (n) => n.canRequestFocus && box.contains(n.rect.center),
              )
            ..requestFocus();
      await settle(t, 4);
      expect(_focus, node);
      await t.sendKeyEvent(arrow);
      await settle(t, 6);
      expect(_focus, node, reason: 'on $at');
    }
    final bar = _shell(t).menuFocus[Section.settings]!;
    bar.requestFocus();
    await settle(t, 4);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(t, 6);
    expect(_focus.rect.center.dy, t.getCenter(key('3')).dy);
    for (var i = 0; i < 4; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await settle(t, 2);
    }
    expect(_focus, bar);

    // The right PIN: the remote stands on the first row of what has opened.
    for (final d in const ['1', '2', '3', '4', 'ok']) {
      await t.tap(key(d));
      await settle(t, 2);
    }
    await settle(t, 10);
    expect(key('1'), findsNothing);
    expect(_focus, isNot(isA<FocusScopeNode>()));
    expect(
      ModalRoute.of(_focus.context!),
      ModalRoute.of(t.element(find.byType(SettingsScreen))),
    );
  });

  testWidgets('BUG-696: back from a title a link opened, Home has the '
      'focus', (t) async {
    final s = await open(t);
    final nav = _shell(t).navigatorOf(Section.home)!;
    final home = ModalRoute.of(t.element(find.byType(HomeScreen)));
    openItem(nav.context, (await s.library.movies().first).first);
    await settle(t, 20);
    expect(find.byType(MovieDetailScreen), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 20);
    expect(find.byType(MovieDetailScreen), findsNothing);
    expect(_focus, isNot(isA<FocusScopeNode>()));
    expect(ModalRoute.of(_focus.context!), home);
  });

  for (final locale in const ['ru', 'uk', 'en']) {
    for (final size in const [1.0, 1.15, 1.3]) {
      testWidgets('$locale at ${(size * 100).round()} %: whole words', (
        t,
      ) async {
        await open(t, size: size, locale: Locale(locale));
        await capture(t, 'dsn-064-bar-$locale-${(size * 100).round()}');
        expect(t.takeException(), isNull);
        final glass = t.getRect(find.byKey(const ValueKey('nav-top-glass')));
        final clock = t.getRect(find.byKey(const ValueKey('nav-tv-clock')));
        final gear = t.getRect(_tab(Section.settings));
        expect(glass.right, lessThan(gear.left));
        expect(gear.right, lessThanOrEqualTo(clock.left + 1));
        final screen = Offset.zero & const Size(1920, 1080);
        expect(screen.contains(clock.bottomRight), isTrue);
        for (final s in _shell(t).menuSections) {
          _shell(t).menuFocus[s]!.requestFocus();
          await t.pump();
          await t.pump(const Duration(milliseconds: 300));
          final r = t.getRect(_tab(s));
          if (s == Section.settings) continue;
          expect(
            r.left >= glass.left - .5 && r.right <= glass.right + .5,
            isTrue,
            reason: '${s.name} $r in $glass',
          );
        }
        await t.pump(TvTopBar.dwell);
        await settle(t);
      });
    }
  }
}

// SPDX-License-Identifier: MPL-2.0
//
// DSN-074: the idle screen of the TV mode. It comes after the minutes of the
// setting, never over something that is watched or asked; «OK» opens the film
// of the picture, any other key gives the remote back to where it was; what
// was watched is not on it.

import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/features/music/music_queue_store.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/integration/player.dart';
import 'package:kinolune/library/library_queries.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/screens/playback.dart';
import 'package:kinolune/screens/show_detail_screen.dart';
import 'package:kinolune/platform/screen_held.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/tv_mode/ambient/tv_ambient.dart';
import 'package:kinolune/tv_mode/tv_input_signal.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/tv_mode/tv_mode.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

final _screen = find.byKey(const ValueKey('tv-ambient'));

void main() {
  setUpAll(loadAppFonts);

  Future<AppServices> open(WidgetTester t, {int? minutes}) async {
    setSurface(t, const Size(1920, 1080), dpr: 1);
    final s = await demoServices();
    await s.tvMode.load();
    if (minutes != null) await s.tvMode.setAmbientMinutes(minutes);
    await t.pumpWidget(testApp(s, formFactor: FormFactor.desktop));
    await settle(t);
    s.tvMode.set(true);
    await settle(t);
    return s;
  }

  Future<void> close(WidgetTester t, AppServices s) async {
    expect(t.takeException(), isNull);
    s.tvMode.set(false);
    await settle(t, 3);
    await t.pumpWidget(const SizedBox());
    await settle(t, 3);
  }

  Future<void> wait(WidgetTester t, Duration d) async {
    await t.pump(d);
    await settle(t, 12);
  }

  String title(WidgetTester t) =>
      t.widget<Text>(find.byKey(const ValueKey('tv-ambient-title'))).data!;

  test('a TV box remembers the time too, with no mode to enter', () async {
    final preferences = MemoryPreferences();
    await TvMode(
      preferences: preferences,
      supported: false,
    ).setAmbientMinutes(10);
    final again = TvMode(preferences: preferences, supported: false);
    await again.load();
    expect(again.ambientMinutes, 10);
  });

  testWidgets('it comes after five minutes, a key gives the remote back', (
    t,
  ) async {
    final s = await open(t);
    await pressKey(t, LogicalKeyboardKey.arrowDown);
    await settle(t, 6);
    final before = FocusManager.instance.primaryFocus;
    await wait(t, const Duration(minutes: 4, seconds: 50));
    expect(_screen, findsNothing);
    await wait(t, const Duration(seconds: 12));
    expect(_screen, findsOneWidget);
    expect(find.byKey(const ValueKey('tv-ambient-clock')), findsOneWidget);
    await capture(t, 'dsn-074-ambient');

    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle(t, 6);
    expect(_screen, findsNothing);
    expect(FocusManager.instance.primaryFocus, before, reason: 'not moved');

    // Input of a gamepad puts it off too.
    await wait(t, const Duration(minutes: 4));
    TvInputSignal.instance.report();
    await wait(t, const Duration(minutes: 4));
    expect(_screen, findsNothing);
    await wait(t, const Duration(minutes: 1, seconds: 2));
    expect(_screen, findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 6);
    expect(_screen, findsNothing);
    await close(t, s);
  });

  testWidgets('not while another program keeps the screen on', (t) async {
    var call = true;
    debugScreenHeld = () => call;
    addTearDown(() => debugScreenHeld = null);
    final s = await open(t, minutes: 2);
    await pressKey(t, LogicalKeyboardKey.arrowDown);
    await wait(t, const Duration(minutes: 2, seconds: 2));
    expect(_screen, findsNothing);
    await wait(t, const Duration(minutes: 10));
    expect(_screen, findsNothing);
    // The call is over: within a minute, not after two more.
    call = false;
    await wait(t, const Duration(minutes: 1, seconds: 2));
    expect(_screen, findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 6);
    await close(t, s);
  });

  testWidgets('another picture every two minutes, «OK» opens the film', (
    t,
  ) async {
    final s = await open(t, minutes: 2);
    await pressKey(t, LogicalKeyboardKey.arrowDown);
    await wait(t, const Duration(minutes: 2, seconds: 2));
    expect(_screen, findsOneWidget);
    final first = title(t);
    await wait(t, const Duration(minutes: 2));
    final second = title(t);
    expect(second, isNot(first));
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await settle(t, 20);
    expect(_screen, findsNothing);
    expect(
      find.byType(MovieDetailScreen).evaluate().length +
          find.byType(ShowDetailScreen).evaluate().length,
      1,
    );
    expect(find.text(second), findsWidgets);
    await close(t, s);
  });

  testWidgets(
    'never by the setting; over the music its cover, not over a page',
    (t) async {
      final s = await open(t, minutes: 0);
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      await wait(t, const Duration(minutes: 30));
      expect(_screen, findsNothing);

      await s.tvMode.setAmbientMinutes(2);
      final tracks = await libraryMusic(s.library).musicTracks().first;
      await s.music.play([musicRequest(tracks.first)]);
      openNowPlaying(t.element(find.byType(AppShell)));
      await settle(t, 20);
      expect(find.byType(NowPlayingScreen), findsOneWidget);
      // The last press: the minutes count from it.
      TvInputSignal.instance.report();
      // The music plays on: its cover, not a film (docs/design/tv-mode.md 8).
      await wait(t, const Duration(minutes: 2, seconds: 2));
      expect(_screen, findsOneWidget);
      expect(find.byKey(const ValueKey('tv-ambient-cover')), findsOneWidget);
      expect(title(t), startsWith(tracks.first.title));
      await capture(t, 'dsn-074-ambient-music');
      await t.sendKeyEvent(LogicalKeyboardKey.select);
      await settle(t, 8);
      expect(_screen, findsNothing);
      expect(find.byType(NowPlayingScreen), findsOneWidget);
      // Paused, it is a page somebody left open.
      s.music.pause();
      await settle(t, 2);
      await wait(t, const Duration(minutes: 5));
      expect(_screen, findsNothing);
      await close(t, s);
    },
  );

  test('only titles that wait to be watched, or favourites', () async {
    final s = await demoServices();
    final queries = LibraryQueries.forLibrary(s.library);
    final titles = await tvAmbientTitles(queries, math.Random(1));
    expect(titles, isNotEmpty);
    expect(titles.map((i) => i.id).toSet(), hasLength(titles.length));
    final watched = await queries.query(
      const LibraryQuery(
        ItemKind.movie,
        filter: LibraryFilter(watched: {WatchState.watched}),
      ),
    );
    final favourites = await queries.query(
      const LibraryQuery(
        ItemKind.movie,
        filter: LibraryFilter(favorites: true),
      ),
    );
    final loved = {for (final i in favourites.items) i.id};
    for (final w in watched.items) {
      if (loved.contains(w.id)) continue;
      expect(titles.map((i) => i.id), isNot(contains(w.id)), reason: w.title);
    }
    for (final i in titles) {
      expect(i.backdropUrl, isNotEmpty);
    }
  });
}

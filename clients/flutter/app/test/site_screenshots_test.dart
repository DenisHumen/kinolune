// SPDX-License-Identifier: MPL-2.0
//
// Marketing screenshots of the redesign v2 app for the site (SITE-008):
// Home (the hero and the rows), the Movies grid, a movie and a show with its
// seasons, the player controls, Music with Now Playing, Streams, Search
// results, the grouped Settings and the "who is watching" picker on a phone
// (390×844 @3x), a tablet (1024×1366 @2x, the phone layout), a desktop
// (1440×900 @2x) and a TV (960×540 @2x, 1920×1080 pixels). The library is
// the showcase one (open movies of Blender Studio and public-domain
// classics with their real artwork, test/support/showcase.dart) when
// $KINOLUNE_SHOWCASE_DIR holds what tool/showcase/fetch_showcase.py fetched,
// otherwise the generated demo library. The images go to
// $KINOLUNE_SCREENSHOTS_DIR when it is set (they are not kept in the
// repository); without it the test is skipped (the other screenshot tests
// and the goldens cover the same screens):
//   python3 tool/showcase/fetch_showcase.py /tmp/showcase
//   KINOLUNE_SHOWCASE_DIR=/tmp/showcase KINOLUNE_SCREENSHOTS_DIR=/tmp/site \
//     flutter test test/site_screenshots_test.dart

import 'dart:io';

import 'package:flutter/rendering.dart' show RenderImage;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/features/music/music_queue_store.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/screens/playback.dart';
import 'package:kinolune/screens/show_detail_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaAmbientLight, PaAmbientMode;
import 'package:pa_player/pa_player.dart'
    show MediaTrack, NowPlayingScreen, PlaybackChapter, PlayerScreen;
import 'package:pa_player/testing.dart';

import 'support/showcase.dart';
import 'support/test_app.dart';

/// Only when the frames are written somewhere.
final _skip = (Platform.environment['KINOLUNE_SCREENSHOTS_DIR'] ?? '').isEmpty;

void main() {
  setUpAll(loadAppFonts);
  // The ambient light is part of the look (off in the other tests).
  setUp(() {
    PaAmbientLight.forceMode = PaAmbientMode.still;
    resetImageCache();
  });
  tearDown(() => PaAmbientLight.forceMode = PaAmbientMode.off);

  final targets = <(String, FormFactor, Size, double)>[
    ('phone', FormFactor.phone, const Size(390, 844), 3),
    ('tablet', FormFactor.phone, const Size(1024, 1366), 2),
    ('desktop', FormFactor.desktop, const Size(1440, 900), 2),
    ('tv', FormFactor.tv, const Size(960, 540), 2),
  ];

  Future<void> done(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  for (final (name, ff, size, dpr) in targets) {
    testWidgets('home, $name', skip: _skip, (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(testApp(await _services(), formFactor: ff));
      await settle(t, 20);
      expect(find.byKey(const ValueKey('home-hero')), findsOneWidget);
      // TV: Down from the menu lands on the main action.
      if (ff == FormFactor.tv) await pressKey(t, LogicalKeyboardKey.arrowDown);
      await settle(t, 10);
      await _shot(t, 'home-$name');
      await scrollHomeTo(t, find.byKey(const ValueKey('home-row-movies')));
      await settle(t, 10);
      await _shot(t, 'home-rows-$name');
      await done(t);
    });

    testWidgets('movies, $name', skip: _skip, (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(await _services(), formFactor: ff, section: Section.movies),
      );
      await settle(t, 20);
      expect(find.byType(PosterCard), findsWidgets);
      if (ff == FormFactor.tv) {
        // Down past the filters into the grid: the plaque of the poster.
        await pressKey(t, LogicalKeyboardKey.arrowDown, times: 2);
        await settle(t, 6);
      }
      await _shot(t, 'movies-$name');
      await done(t);
    });

    testWidgets('movie and player, $name', skip: _skip, (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(
          await _services(player: true),
          formFactor: ff,
          section: Section.movies,
        ),
      );
      await settle(t, 20);
      await t.tap(find.byType(PosterCard).first);
      await settle(t, 20);
      expect(find.byType(MovieDetailScreen), findsOneWidget);
      await _shot(t, 'movie-$name');
      await t.tap(find.byKey(detailPlayKey));
      // The controls show at the start and hide after 4 s.
      await settle(t, 10);
      expect(find.byType(PlayerScreen), findsOneWidget);
      await _shot(t, 'player-$name');
      await done(t);
    });

    testWidgets('show, $name', skip: _skip, (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(await _services(), formFactor: ff, section: Section.shows),
      );
      await settle(t, 20);
      await t.tap(find.byType(PosterCard).first);
      await settle(t, 20);
      expect(find.byType(ShowDetailScreen), findsOneWidget);
      await _shot(t, 'show-$name');
      // The seasons and episodes below the hero.
      await t.drag(
        find.byType(CustomScrollView).last,
        Offset(0, -size.height * .55),
      );
      await settle(t, 10);
      await _shot(t, 'show-episodes-$name');
      await done(t);
    });

    testWidgets('music, $name', skip: _skip, (t) async {
      setSurface(t, size, dpr: dpr);
      final s = await _services();
      final tracks = await libraryMusic(s.library).musicTracks().first;
      final album = tracks.where((x) => x.item.album == 'Nocturne Avenue');
      await s.music.play([for (final x in album.take(3)) musicRequest(x)]);
      await t.pumpWidget(testApp(s, formFactor: ff, section: Section.music));
      await settle(t, 20);
      await _shot(t, 'music-$name');
      openNowPlaying(t.element(find.byType(AppShell)));
      await settle(t, 20);
      expect(find.byType(NowPlayingScreen), findsOneWidget);
      await _shot(t, 'now-playing-$name');
      s.music.pause();
      await done(t);
    });

    testWidgets('streams, $name', skip: _skip, (t) async {
      setSurface(t, size, dpr: dpr);
      final AppServices s = await twitchServices();
      await t.pumpWidget(testApp(s, formFactor: ff, section: Section.twitch));
      await settle(t, 20);
      await _shot(t, 'streams-$name');
      await done(t);
    });

    testWidgets('search, $name', skip: _skip, (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(await _services(), formFactor: ff, section: Section.search),
      );
      await settle(t, 20);
      await t.enterText(find.byType(TextField), 'the');
      await t.testTextInput.receiveAction(TextInputAction.search);
      await settle(t, 20);
      await _shot(t, 'search-$name');
      await done(t);
    });

    testWidgets('settings, $name', skip: _skip, (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(
          await _services(advancedSettings: true),
          formFactor: ff,
          section: Section.settings,
        ),
      );
      await settle(t, 20);
      await _shot(t, 'settings-$name');
      await done(t);
    });

    testWidgets('profiles, $name', skip: _skip, (t) async {
      setSurface(t, size, dpr: dpr);
      final s = await _services(
        preferences: MemoryPreferences(),
        profiles: FakeProfiles.demo(),
      );
      await t.pumpWidget(testApp(s, formFactor: ff));
      await settle(t, 20);
      expect(
        find.byKey(const ValueKey('profile-picker-start')),
        findsOneWidget,
      );
      await _shot(t, 'profiles-$name');
      await done(t);
    });
  }
}

/// The services of a screenshot: the showcase library when
/// $KINOLUNE_SHOWCASE_DIR is set, otherwise the demo one.
Future<AppServices> _services({
  bool player = false,
  bool advancedSettings = false,
  Preferences? preferences,
  LibraryProfiles? profiles,
}) => demoServices(
  library: showcaseLibrary(),
  engineFactory: player ? _engine : null,
  advancedSettings: advancedSettings,
  preferences: preferences,
  profiles: profiles,
);

/// Waits for the artwork (real files of the showcase), then writes the
/// frame. A picture that does not load in time stays a placeholder.
Future<void> _shot(WidgetTester t, String name) async {
  // [loadImages] of the goldens, by the RawImage under each picture (an
  // Image with a semantics label has another render object on top).
  bool pending() => find
      .byType(RawImage)
      .evaluate()
      .any((e) => (e.findRenderObject() as RenderImage?)?.image == null);
  final clock = Stopwatch()..start();
  while (pending() && clock.elapsed < const Duration(seconds: 15)) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await t.pump();
  }
  await settle(t, 4);
  await capture(t, name);
}

/// The first poster of the grid (Big Buck Bunny, 10 min) with chapters and
/// a few tracks.
FakePlayerEngine _engine({bool video = true}) =>
    FakePlayerEngine(loadedDuration: const Duration(minutes: 10))
      ..openChapters = const [
        PlaybackChapter(start: Duration.zero, title: 'Opening'),
        PlaybackChapter(start: Duration(minutes: 2), title: 'The meadow'),
        PlaybackChapter(start: Duration(minutes: 5), title: 'The bullies'),
        PlaybackChapter(start: Duration(minutes: 8), title: 'Payback'),
      ]
      ..openAudioTracks = const [
        MediaTrack(id: '1', language: 'eng', channels: 6, isDefault: true),
        MediaTrack(id: '2', language: 'rus', title: 'Dub', channels: 2),
      ]
      ..embeddedSubtitles = const [
        MediaTrack(id: '3', language: 'eng'),
        MediaTrack(id: '4', language: 'rus'),
        MediaTrack(id: '5', language: 'ukr', title: 'Full'),
      ];

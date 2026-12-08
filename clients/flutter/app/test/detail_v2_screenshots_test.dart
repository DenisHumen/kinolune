// SPDX-License-Identifier: MPL-2.0
//
// Before/after screenshots of the detail pages and the player OSD in the
// redesign v2 (DSN-030): a movie, a show with its seasons and episodes, the
// player controls and the subtitle picker on a phone (390×844), a desktop
// (1440×900) and a TV (960×540 logical, 1920×1080 pixels). Only the demo
// library. The images go to $KINOLUNE_SCREENSHOTS_DIR when it is set
// (docs/qa/redesign-2026-12-09/detail/), otherwise the test only renders
// them:
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots flutter test test/detail_v2_screenshots_test.dart

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/screens/show_detail_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaAmbientLight, PaAmbientMode;
import 'package:pa_player/pa_player.dart'
    show MediaTrack, PlaybackChapter, PlayerScreen;
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);
  // The ambient light is part of the look (off in the other tests).
  setUp(() => PaAmbientLight.forceMode = PaAmbientMode.still);
  tearDown(() => PaAmbientLight.forceMode = PaAmbientMode.off);

  final targets = <(String, FormFactor, Size, double)>[
    ('phone', FormFactor.phone, const Size(390, 844), 1),
    ('desktop', FormFactor.desktop, const Size(1440, 900), 1),
    ('tv', FormFactor.tv, const Size(960, 540), 2),
  ];

  for (final (name, ff, size, dpr) in targets) {
    testWidgets('movie detail and player, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      final services = await demoServices(engineFactory: _engine);
      await t.pumpWidget(
        testApp(services, formFactor: ff, section: Section.movies),
      );
      await settle(t, 20);
      await t.tap(find.byType(PosterCard).first);
      await settle(t, 20);
      expect(find.byType(MovieDetailScreen), findsOneWidget);
      await capture(t, 'movie-$name');

      await t.tap(find.byKey(detailPlayKey));
      // The controls show at the start and hide after 4 s.
      await settle(t, 10);
      expect(find.byType(PlayerScreen), findsOneWidget);
      await capture(t, 'player-$name');
      await t.tap(find.byKey(const ValueKey('osd-subtitles')));
      await settle(t, 10);
      await capture(t, 'player-subtitles-$name');
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('show detail, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(await demoServices(), formFactor: ff, section: Section.shows),
      );
      await settle(t, 20);
      await t.tap(find.byType(PosterCard).first);
      await settle(t, 20);
      expect(find.byType(ShowDetailScreen), findsOneWidget);
      await capture(t, 'show-$name');
      // The seasons and episodes below the hero.
      await t.drag(
        find.byType(CustomScrollView).last,
        Offset(0, -size.height * .55),
      );
      await settle(t, 10);
      await capture(t, 'show-episodes-$name');
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }
}

/// A film of 1 h 58 min with chapters and a few tracks.
FakePlayerEngine _engine({bool video = true}) =>
    FakePlayerEngine(loadedDuration: const Duration(minutes: 118))
      ..openChapters = const [
        PlaybackChapter(start: Duration.zero, title: 'Opening'),
        PlaybackChapter(start: Duration(minutes: 31), title: 'The signal'),
        PlaybackChapter(start: Duration(minutes: 64), title: 'Relay'),
        PlaybackChapter(start: Duration(minutes: 97), title: 'Home'),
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

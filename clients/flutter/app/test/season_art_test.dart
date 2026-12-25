// SPDX-License-Identifier: MPL-2.0
//
// UI-066: the show card's hero shows the selected season's poster and
// backdrop. Switching season tabs cross-fades them (the old picture stays
// fully visible under the new one, never a blank frame; at once with
// «Reduce motion»); a season without its own art takes a still of one of
// its episodes (never a not yet seen one with Hide Spoilers), then the
// show's backdrop; moving the TV focus across the tabs does not touch the
// banner; the UI-036 trailer plays over the show's backdrop. Pictures are
// demo art (`demo:` URLs): nothing is fetched.
//
//     flutter test test/season_art_test.dart

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/integration/player.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/season_art.dart';
import 'package:kinolune/screens/show_detail_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/trailers/trailer_platform.dart';
import 'package:kinolune/widgets/artwork.dart';
import 'package:kinolune/widgets/hero_art.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

final _now = DateTime(2026, 12, 10, 20);

const _showId = 's-harbor';
const _showBackdrop = 'demo:show-backdrop';
const _showPoster = 'demo:show-poster';

final _show = LibraryItem(
  id: _showId,
  kind: ItemKind.show,
  title: 'Harbor Lights',
  year: 2023,
  overview: 'Keepers of a lighthouse town, one season at a time.',
  filePath: '/media/Shows/Harbor Lights',
  posterUrl: _showPoster,
  backdropUrl: _showBackdrop,
  addedAt: _now,
  matchConfidence: .97,
);

LibraryItem _ep(int s, int e, {String? still}) => LibraryItem(
  id: 'e-$s-$e',
  kind: ItemKind.episode,
  title: 'Episode $s.$e',
  showId: _showId,
  season: s,
  episode: e,
  filePath: '/media/Shows/Harbor Lights/Season $s/Harbor.Lights.S0${s}E0$e.mkv',
  durationMs: 40 * 60000,
  backdropUrl: still,
  posterUrl: _showPoster,
  addedAt: _now,
);

/// Season 1 has its own poster and backdrop; season 2 none (its second
/// episode has a still); season 3 nothing at all.
final _episodes = [
  _ep(1, 1, still: 'demo:still-1-1'),
  _ep(1, 2),
  _ep(2, 1),
  _ep(2, 2, still: 'demo:still-2-2'),
  _ep(3, 1, still: _showBackdrop),
];

const _details = ItemDetails(
  genres: ['Drama'],
  seasonArt: [
    SeasonArt(
      season: 1,
      posterUrl: 'demo:s1-poster',
      backdropUrl: 'demo:s1-backdrop',
    ),
  ],
);

class _Surface implements TrailerSurface {
  @override
  bool refused = false;

  @override
  final ValueNotifier<bool> showing = ValueNotifier(false);
  @override
  final ValueNotifier<bool> failed = ValueNotifier(false);
  @override
  final ValueNotifier<bool> ended = ValueNotifier(false);

  @override
  Future<void> setMuted(bool muted) async {}

  @override
  Widget build(BuildContext context) =>
      const ColoredBox(color: Color(0xFF2A4A6A));

  @override
  Future<void> play() async => showing.value = true;

  @override
  Future<void> pause() async {}

  @override
  Future<void> dispose() async {}
}

class _Platform extends TrailerPlatform {
  @override
  bool get webEmbed => true;

  @override
  Future<bool> powerSaving() async => false;

  @override
  Future<bool> metered() async => false;

  @override
  TrailerSurface? surface(
    Trailer trailer, {
    required bool muted,
    required bool loop,
    required PlayerEngineFactory engines,
    String language = 'en',
  }) => _Surface();

  @override
  Future<bool> openExternal(Uri url) async => true;
}

Future<AppServices> _services({
  bool hideSpoilers = false,
  bool trailer = false,
}) async {
  final lib = FakeLibrary.items(
    [_show, ..._episodes],
    details: {_showId: _details},
  );
  if (trailer) {
    lib.onlineTrailers[_showId] = const Trailer(
      source: TrailerSource.youtube,
      url: 'https://www.youtube.com/watch?v=abcdefghijk',
      videoKey: 'abcdefghijk',
      name: 'Official Trailer',
      language: 'en',
    );
  }
  final s = AppServices(
    library: lib,
    secureStore: MemorySecureStore(),
    playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    clock: () => _now,
  );
  await s.init();
  if (hideSpoilers) await s.setHideSpoilers(true);
  return s;
}

Future<void> _open(
  WidgetTester t,
  AppServices s, {
  FormFactor ff = FormFactor.desktop,
  Size size = const Size(1280, 800),
}) async {
  setSurface(t, size);
  await t.pumpWidget(testApp(s, formFactor: ff, section: Section.shows));
  await settle(t, 10);
  await tapPoster(t, 'Harbor Lights');
  await settle(t, 10);
  expect(find.byType(ShowDetailScreen), findsOneWidget);
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

/// The opacity [w] is drawn with by its cross-fade.
double _opacity(WidgetTester t, Finder w) => t
    .widget<Opacity>(find.ancestor(of: w, matching: find.byType(Opacity)).first)
    .opacity;

/// Backdrop URL → opacity of every hero picture on screen (the shell's
/// copy under its panel included: it fades the same way).
Map<String?, double> _backdrops(WidgetTester t) => {
  for (final e
      in find
          .descendant(
            of: find.byType(ShowDetailScreen),
            matching: find.byType(HeroArt),
          )
          .evaluate())
    (e.widget as HeroArt).backdropUrl: _opacity(t, find.byWidget(e.widget)),
};

/// Poster URL → opacity of the poster beside the title.
Map<String?, double> _posters(WidgetTester t) => {
  for (final e
      in find
          .descendant(
            of: find.byKey(const ValueKey('detail-poster')),
            matching: find.byType(Artwork),
          )
          .evaluate())
    (e.widget as Artwork).url: _opacity(t, find.byWidget(e.widget)),
};

Future<void> _tapSeason(WidgetTester t, int s) async {
  await t.ensureVisible(find.byKey(ValueKey('show-season-$s')));
  await t.pump();
  await t.tap(find.byKey(ValueKey('show-season-$s')));
  // The tab's frame, then the frame after the images are ready.
  await t.pump();
  await t.pump();
}

Future<void> _scrollTop(WidgetTester t) async {
  t
      .state<ScrollableState>(
        find
            .descendant(
              of: find.byType(ShowDetailScreen),
              matching: find.byType(Scrollable),
            )
            .first,
      )
      .position
      .jumpTo(0);
  await t.pump();
}

void main() {
  test('a season takes its own art, then an episode still, then the show', () {
    final eps = ShowEpisodes(
      order: EpisodeOrder.tmdb,
      available: const [EpisodeOrder.tmdb],
      episodes: [
        ShowEpisode(item: _ep(2, 1)),
        ShowEpisode(item: _ep(2, 2, still: 'demo:still-2-2')),
      ],
    );
    DetailArt art(int season, {bool hide = false, ShowEpisodes? e}) =>
        seasonArt(
          show: _show,
          showPoster: _showPoster,
          details: _details,
          episodes: e ?? eps,
          season: season,
          hideSpoilers: hide,
        );
    expect(
      art(1),
      const DetailArt(
        posterUrl: 'demo:s1-poster',
        backdropUrl: 'demo:s1-backdrop',
      ),
    );
    expect(
      art(2),
      const DetailArt(posterUrl: _showPoster, backdropUrl: 'demo:still-2-2'),
    );
    // Hide Spoilers: a still of an episode not seen yet is not shown.
    expect(
      art(2, hide: true),
      const DetailArt(posterUrl: _showPoster, backdropUrl: _showBackdrop),
    );
    expect(
      art(3),
      const DetailArt(posterUrl: _showPoster, backdropUrl: _showBackdrop),
    );
    // Other orders number seasons their own way: no TMDB season art.
    final absolute = ShowEpisodes(
      order: EpisodeOrder.absolute,
      available: const [EpisodeOrder.tmdb, EpisodeOrder.absolute],
      episodes: [ShowEpisode(item: _ep(1, 1))],
    );
    expect(art(1, e: absolute).posterUrl, _showPoster);
    // The hero needs the big TMDB still, not the card's.
    expect(
      heroStillUrl('https://image.tmdb.org/t/p/w300/abc.jpg'),
      'https://image.tmdb.org/t/p/original/abc.jpg',
    );
    expect(heroStillUrl('demo:still'), 'demo:still');
  });

  testWidgets('switching seasons cross-fades backdrop and poster', (t) async {
    final s = await _services();
    await _open(t, s);
    // Season 1 (where watching starts): its own art.
    expect(_backdrops(t).keys, ['demo:s1-backdrop']);
    expect(_posters(t), {'demo:s1-poster': 1.0});

    await _tapSeason(t, 2);
    // Frame by frame through the fade: the old picture stays whole under
    // the new one, so no frame is ever empty.
    var sawBoth = false;
    for (var i = 0; i < 30; i++) {
      final b = _backdrops(t);
      expect(b.values.any((o) => o == 1.0), isTrue, reason: '$b');
      if (b.length == 2) {
        expect(b['demo:s1-backdrop'], 1.0);
        final incoming = b['demo:still-2-2']!;
        if (incoming > 0 && incoming < 1) {
          sawBoth = true;
          final p = _posters(t);
          expect(p['demo:s1-poster'], 1.0);
          expect(p[_showPoster], inExclusiveRange(0, 1));
        }
      }
      await t.pump(const Duration(milliseconds: 16));
    }
    expect(sawBoth, isTrue);
    await settle(t, 6);
    // Season 2 has no art of its own: its episode's still, the show poster.
    expect(_backdrops(t), {'demo:still-2-2': 1.0});
    expect(_posters(t), {_showPoster: 1.0});

    // Season 3: no still either — the show's backdrop.
    await _tapSeason(t, 3);
    await settle(t, 6);
    expect(_backdrops(t), {_showBackdrop: 1.0});
    await _close(t);
  });

  testWidgets('with Hide Spoilers a season shows no unseen still', (t) async {
    final s = await _services(hideSpoilers: true);
    await _open(t, s);
    await _tapSeason(t, 2);
    await settle(t, 6);
    expect(_backdrops(t), {_showBackdrop: 1.0});
    await _close(t);
  });

  testWidgets('Reduce motion swaps the season art at once', (t) async {
    t.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final s = await _services();
    await _open(t, s);
    await _tapSeason(t, 2);
    await t.pump();
    expect(_backdrops(t), {'demo:still-2-2': 1.0});
    await _close(t);
  });

  testWidgets('TV: moving the focus across the tabs leaves the banner', (
    t,
  ) async {
    final s = await _services();
    await _open(t, s, ff: FormFactor.tv, size: const Size(960, 540));
    final tab1 = find.byKey(const ValueKey('show-season-1'));
    await t.ensureVisible(tab1);
    await t.pump();
    Focus.of(
      t.element(find.descendant(of: tab1, matching: find.byType(Text)).first),
    ).requestFocus();
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle(t, 6);
    // Look at the banner (the focus scrolled the page to the tabs).
    await _scrollTop(t);
    expect(_backdrops(t), {'demo:s1-backdrop': 1.0});
    // OK on the focused tab picks it.
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await settle(t, 6);
    await _scrollTop(t);
    expect(_backdrops(t), {_showBackdrop: 1.0});
    await _close(t);
  });

  testWidgets('the trailer plays over the show backdrop, not the season', (
    t,
  ) async {
    TrailerPlatform.instance = _Platform();
    addTearDown(() => TrailerPlatform.instance = TrailerPlatform());
    final s = await _services(trailer: true);
    await _open(t, s);
    // Autoplay starts after its delay: the banner goes to the show's art.
    await settle(t, 30);
    expect(_backdrops(t), {_showBackdrop: 1.0});
    await _tapSeason(t, 2);
    await settle(t, 6);
    await _scrollTop(t);
    expect(_backdrops(t), {_showBackdrop: 1.0});
    // The poster still follows the season.
    expect(_posters(t), {_showPoster: 1.0});
    await _close(t);
  });
}

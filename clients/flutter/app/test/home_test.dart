// SPDX-License-Identifier: MPL-2.0
//
// Home (UI-007): the shared Continue row follows library events without
// reloading the screen, Up Next, genre rows, pinned smart shelves, the
// sources row, the Twitch hook of the Continue row and the v0 fallback.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_home_catalog.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/screens/file_browser_screen.dart';
import 'package:kinolune/screens/home_feed.dart';
import 'package:kinolune/screens/home_screen.dart';
import 'package:kinolune/screens/sources_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';
import 'support/v0_library.dart';

Finder _continue(String id) => find.byKey(ValueKey('continue-$id'));
Finder _upNext(String id) => find.byKey(ValueKey('up-next-$id'));
final _homeScroll = find
    .descendant(of: find.byType(HomeScreen), matching: find.byType(Scrollable))
    .first;

Progress _progress(String id, double f, {bool watched = false}) => Progress(
  itemId: id,
  positionMs: (f * 6000000).round(),
  durationMs: 6000000,
  updatedAt: DateTime(2030),
  watched: watched,
);

/// The core puts the next episode of a finished one into «Continue» too, at
/// its beginning.
class _CoreRows extends V0Library {
  _CoreRows(this._fake, this._next) : super(_fake);
  final FakeLibrary _fake;
  final String _next;

  @override
  Stream<List<(LibraryItem, Progress)>> continueWatching() =>
      _fake.continueWatching().asyncMap(
        (rows) async =>
            [(await _fake.item(_next))!]
                .map((e) => (e, _progress(e.id, 0)))
                .followedBy(rows)
                .toList(),
      );
}

/// The lists of films and shows are not read while it [fails]; [broken] ends
/// the next refresh of them with an error. With [music] the library has
/// nothing else, and it is the music that is not read.
class _Unread extends FakeLibrary {
  _Unread({this.music = false}) : super.demo(scanStepDelay: Duration.zero);

  final bool music;
  bool fails = false;
  final broken = StreamController<void>.broadcast();

  Stream<List<LibraryItem>> _read(Stream<List<LibraryItem>> of) =>
      Stream.multi((c) {
        if (fails) return c.addError(StateError('locked'));
        final items = of.listen(c.add);
        final errors = broken.stream.listen(null, onError: c.addError);
        c.onCancel = () async {
          await items.cancel();
          await errors.cancel();
        };
      });

  @override
  Stream<List<LibraryItem>> movies() =>
      music ? Stream.value(const []) : _read(super.movies());

  @override
  Stream<List<LibraryItem>> shows() =>
      music ? Stream.value(const []) : _read(super.shows());

  // Music alone would fill Home.
  @override
  Stream<List<LibraryItem>> tracks() =>
      music ? _read(super.tracks()) : Stream.value(const []);
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('BUG-731: a library that was not read is not an empty one', (
    t,
  ) async {
    setSurface(t, const Size(1280, 800));
    final library = _Unread()..fails = true;
    await t.pumpWidget(testApp(await demoServices(library: library)));
    await settle(t);
    expect(find.byKey(const ValueKey('home-error')), findsOneWidget);
    expect(find.byKey(const ValueKey('home-empty')), findsNothing);
    library.fails = false;
    await t.tap(find.byKey(const ValueKey('home-retry')));
    await settle(t);
    expect(find.byKey(const ValueKey('home-error')), findsNothing);
    expect(find.byKey(const ValueKey('home-list')), findsOneWidget);
  });

  testWidgets('BUG-731: a refresh that failed keeps what Home shows', (
    t,
  ) async {
    setSurface(t, const Size(1280, 800));
    final library = _Unread();
    await t.pumpWidget(testApp(await demoServices(library: library)));
    await settle(t);
    expect(find.byKey(const ValueKey('home-list')), findsOneWidget);
    library.broken.addError(StateError('locked'));
    await settle(t, 4);
    expect(find.byKey(const ValueKey('home-list')), findsOneWidget);
    expect(find.byKey(const ValueKey('home-error')), findsNothing);
  });

  testWidgets('BUG-731: music alone is kept after a failed refresh too', (
    t,
  ) async {
    setSurface(t, const Size(1280, 800));
    final library = _Unread(music: true)..fails = true;
    await t.pumpWidget(testApp(await demoServices(library: library)));
    await settle(t);
    expect(find.byKey(const ValueKey('home-error')), findsOneWidget);
    library.fails = false;
    await t.tap(find.byKey(const ValueKey('home-retry')));
    await settle(t);
    expect(find.byKey(const ValueKey('home-list')), findsOneWidget);
    library.broken.addError(StateError('locked'));
    await settle(t, 4);
    expect(find.byKey(const ValueKey('home-list')), findsOneWidget);
    expect(find.byKey(const ValueKey('home-empty')), findsNothing);
  });

  testWidgets('BUG-731: a source card holds its text at x3', (t) async {
    setSurface(t, const Size(1280, 800));
    t.platformDispatcher.textScaleFactorTestValue = 3;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    // Only the card is looked at: other parts of the page at this size are
    // not what the test is about.
    final before = FlutterError.onError;
    FlutterError.onError = (d) {
      if (!d.exceptionAsString().contains('overflowed')) before?.call(d);
    };
    try {
      await t.pumpWidget(testApp(await demoServices()));
      await settle(t);
      final card = find.byKey(const ValueKey('home-source-src-demo'));
      await t.scrollUntilVisible(card, 300, scrollable: _homeScroll);
      await settle(t, 4);
      final texts = find.descendant(of: card, matching: find.byType(Text));
      final box = t.getRect(card);
      expect(t.getRect(texts.first).top, greaterThanOrEqualTo(box.top));
      expect(t.getRect(texts.last).bottom, lessThanOrEqualTo(box.bottom));
    } finally {
      FlutterError.onError = before;
    }
  });

  testWidgets('the Continue row updates on a library event in place', (
    t,
  ) async {
    setSurface(t, const Size(1280, 800));
    final services = await demoServices();
    final library = services.library as FakeLibrary;
    await t.pumpWidget(testApp(services));
    await settle(t);

    final state = t.state(find.byType(HomeScreen));
    expect(find.text('Continue Watching'), findsOneWidget);
    expect(_continue('movie-the-quiet-orbit'), findsOneWidget);
    expect(_continue('movie-harbor-lights'), findsNothing);
    // DSN-053: no badges on the pictures, the caption says what it is.
    expect(find.text('Episode'), findsNothing);
    expect(find.textContaining(RegExp(r'S\d+ · E\d+')), findsWidgets);

    // Progress saved elsewhere (the player, the watcher, a sync): the card
    // appears first in the row.
    await library.saveProgress(_progress('movie-harbor-lights', .3));
    await settle(t, 4);
    expect(_continue('movie-harbor-lights'), findsOneWidget);
    expect(
      t.getTopLeft(_continue('movie-harbor-lights')).dx,
      lessThan(t.getTopLeft(_continue('movie-the-quiet-orbit')).dx),
    );

    // Finished: the card leaves the row.
    await library.saveProgress(
      _progress('movie-the-quiet-orbit', 1, watched: true),
    );
    await settle(t, 4);
    expect(_continue('movie-the-quiet-orbit'), findsNothing);

    // Same screen, not rebuilt from scratch.
    expect(identical(t.state(find.byType(HomeScreen)), state), isTrue);
  });

  testWidgets('a source card names the folder, not the app container', (
    t,
  ) async {
    setSurface(t, const Size(1280, 800));
    final services = await demoServices();
    const box =
        '/private/var/mobile/Containers/Data/Application/'
        '01234567-89AB-CDEF-0123-456789ABCDEF';
    await services.library.addSource(
      const MediaSource(
        id: 'phone',
        kind: SourceKind.localFolder,
        name: 'Phone',
        path: '$box/Documents/Films',
      ),
    );
    await services.refreshSources();
    await t.pumpWidget(testApp(services));
    await settle(t);
    final card = find.byKey(const ValueKey('home-source-phone'));
    await t.scrollUntilVisible(card, 300, scrollable: _homeScroll);
    await settle(t, 4);
    expect(
      find.descendant(of: card, matching: find.text('This device / Films')),
      findsOneWidget,
    );
    expect(find.textContaining('Containers'), findsNothing);
  });

  // QA-006, DSN-030: Home keeps ONE Continue subscription (per library)
  // for the hero and the row. The row leaves and re-enters the list while
  // scrolling and must not subscribe again: the Twitch source is a
  // single-subscription stream per Home ("Stream has already been listened
  // to" and an error box instead of the row). Scrolled away and back, the
  // row and the hero still follow that one stream.
  testWidgets('one Continue stream feeds the row and the hero', (t) async {
    final s = await twitchServices();
    final library = s.library as FakeLibrary;
    // Tall enough for the Continue row under the hero and «Сейчас в
    // эфире» (TWI-046).
    setSurface(t, const Size(1280, 1500));
    await t.pumpWidget(testApp(s));
    await settle(t);
    final pos = t.state<ScrollableState>(_homeScroll).position;
    pos.jumpTo(pos.maxScrollExtent);
    await settle(t, 4);
    pos.jumpTo(0);
    await settle(t, 4);
    expect(t.takeException(), isNull);
    expect(find.byKey(const ValueKey('home-continue')), findsOneWidget);
    final hero = find.byKey(const ValueKey('home-hero'));
    expect(
      find.descendant(of: hero, matching: find.text('Harbor Lights')),
      findsNothing,
    );

    // A newer position: the row and the hero both move to it.
    await library.saveProgress(_progress('movie-harbor-lights', .3));
    await settle(t, 4);
    expect(t.takeException(), isNull);
    expect(_continue('movie-harbor-lights'), findsOneWidget);
    expect(
      find.descendant(of: hero, matching: find.text('Harbor Lights')),
      findsOneWidget,
    );
  });

  testWidgets('Up Next offers the episode after a finished one', (t) async {
    // Wide enough for every card of both rows to be built.
    setSurface(t, const Size(2600, 1400));
    final services = await demoServices();
    final library = services.library as FakeLibrary;
    await t.pumpWidget(testApp(services));
    await settle(t);

    expect(find.text('Up Next'), findsOneWidget);
    expect(_upNext('show-signal-fires-s1e4'), findsOneWidget);
    // Across seasons: S2E6 was the last of season 2.
    expect(_upNext('show-orchard-street-s3e1'), findsOneWidget);
    // Coastline S1E2 is in progress: Continue, not Up Next.
    expect(_continue('show-coastline-s1e2'), findsOneWidget);
    expect(_upNext('show-coastline-s1e3'), findsNothing);

    await library.saveProgress(
      _progress('show-coastline-s1e2', 1, watched: true),
    );
    await settle(t, 6);
    expect(_continue('show-coastline-s1e2'), findsNothing);
    expect(_upNext('show-coastline-s1e3'), findsOneWidget);
  });

  testWidgets('BUG-318: the hero offers the episode after the one just '
      'finished, then resumes it', (t) async {
    setSurface(t, const Size(1280, 1100));
    final services = await demoServices();
    final library = services.library as FakeLibrary;
    await t.pumpWidget(testApp(services));
    await settle(t);
    final hero = find.byKey(const ValueKey('home-hero'));
    Finder inHero(String text) =>
        find.descendant(of: hero, matching: find.textContaining(text));

    await library.saveProgress(
      _progress('show-coastline-s1e2', 1, watched: true),
    );
    await settle(t, 6);
    expect(inHero('Coastline'), findsOneWidget);
    expect(inHero('E3'), findsOneWidget);
    expect(inHero('Play'), findsOneWidget);
    expect(inHero('Resume'), findsNothing);

    await library.saveProgress(_progress('show-coastline-s1e3', .3));
    await settle(t, 6);
    expect(inHero('E3'), findsOneWidget);
    expect(inHero('Resume'), findsOneWidget);
  });

  testWidgets('Up Next offers the next title of the franchise (META-044)', (
    t,
  ) async {
    setSurface(t, const Size(2600, 1400));
    final services = await demoServices();
    final library = services.library as FakeLibrary;
    final shows = await library.shows().first;
    final over = shows.firstWhere((s) => s.id == 'show-coastline');
    final last = (await library.episodes(over.id).first).last;
    final movie = (await library.movies().first).firstWhere(
      (m) => m.id == 'movie-harbor-lights',
    );
    library.franchises[last.id] = FranchiseNext(title: movie, play: movie);
    await library.saveProgress(_progress(last.id, 1, watched: true));
    await t.pumpWidget(testApp(services));
    await settle(t);

    final card = _upNext(movie.id);
    expect(card, findsOneWidget);
    expect(
      find.descendant(of: card, matching: find.text('Next in the franchise')),
      findsOneWidget,
    );
    await capture(t, 'meta-044-home');

    // Started: it has a card in the Continue row.
    await library.saveProgress(_progress(movie.id, .3));
    await settle(t, 6);
    expect(_upNext(movie.id), findsNothing);
    expect(_continue(movie.id), findsOneWidget);

    // A show of the franchise that is being watched has its own card.
    final watched = shows.firstWhere((s) => s.id == 'show-signal-fires');
    library.franchises[last.id] = FranchiseNext(
      title: watched,
      play: (await library.episodes(watched.id).first).first,
    );
    await library.saveProgress(_progress(movie.id, 1, watched: true));
    await settle(t, 6);
    expect(_upNext('show-signal-fires-s1e4'), findsOneWidget);
    expect(find.text('Next in the franchise'), findsNothing);
  });

  testWidgets('favorites pinned to Home form a row (LIB-010)', (t) async {
    setSurface(t, const Size(1280, 800));
    final services = await demoServices();
    final library = services.library as FakeLibrary;
    await t.pumpWidget(testApp(services));
    await settle(t);
    expect(find.text('Favorites'), findsNothing);

    await library.setFavorite('movie-harbor-lights', true);
    await settle(t, 4);
    final row = find.byKey(const ValueKey('home-shelf-favorites'));
    await t.scrollUntilVisible(row, 300, scrollable: _homeScroll);
    expect(find.text('Favorites'), findsOneWidget);
    final title = (await library.item('movie-harbor-lights'))!.title;
    expect(find.descendant(of: row, matching: find.text(title)), findsWidgets);

    // Unpinned from Home: still a favorite, the row goes.
    await library.setFavoritePinned('movie-harbor-lights', false);
    await settle(t, 4);
    expect(find.text('Favorites'), findsNothing);
    expect(await library.isFavorite('movie-harbor-lights'), isTrue);
  });

  testWidgets('genre rows, pinned smart shelves and sources', (t) async {
    setSurface(t, const Size(1280, 800));
    final services = await demoServices();
    await t.pumpWidget(testApp(services));
    await settle(t);

    // DSN-030: one «Recently Added» row, then the sections as rows.
    for (final key in [
      'home-shelf-recent',
      'home-row-movies',
      'home-row-shows',
    ]) {
      final row = find.byKey(ValueKey(key));
      await t.scrollUntilVisible(row, 300, scrollable: _homeScroll);
      expect(row, findsOneWidget);
    }
    for (final row in [demoShelfName, 'Science Fiction', 'Comedy', 'Drama']) {
      await t.scrollUntilVisible(find.text(row), 300, scrollable: _homeScroll);
      expect(find.text(row), findsOneWidget);
    }
    await t.scrollUntilVisible(
      find.byKey(const ValueKey('home-source-src-demo')),
      300,
      scrollable: _homeScroll,
    );
    await settle(t, 4);
    expect(find.text('Sources'), findsWidgets);
    expect(find.text('Demo library'), findsOneWidget);
    // UI-006: a source card opens its file browser, Back returns Home and
    // the row's "see all" opens the Sources screen.
    await t.tap(find.text('Demo library'));
    await settle(t);
    expect(find.byType(FileBrowserScreen), findsOneWidget);
    expect(find.byType(SourcesScreen), findsNothing);
    await t.tap(find.byKey(const ValueKey('browser-back')));
    await settle(t);
    expect(find.byType(FileBrowserScreen), findsNothing);
    expect(find.text('Demo library'), findsOneWidget);
  });

  group('HomeFeed', () {
    test('Continue merges extra sources (Twitch hook) by recency', () async {
      final library = FakeLibrary.demo();
      final vods = StreamController<List<ContinueEntry>>();
      final feed = HomeFeed(library, continueSources: [vods.stream]);
      final rows = <List<ContinueEntry>>[];
      final sub = feed.continueRow().listen(rows.add);
      await pumpEventQueue();
      expect(rows.last.first.id, 'movie-the-quiet-orbit');

      vods.add([
        ContinueEntry(
          kind: ContinueKind.twitchVod,
          id: 'twitch:v1',
          title: 'Speedrun night',
          progress: Progress(
            itemId: 'twitch:v1',
            positionMs: 600000,
            durationMs: 7200000,
            updatedAt: DateTime(2030),
          ),
        ),
      ]);
      await pumpEventQueue();
      expect(rows.last.first.kind, ContinueKind.twitchVod);
      expect(rows.last.length, rows.first.length + 1);
      await sub.cancel();
      await vods.close();
    });

    test('BUG-318: the next episode is in one row, as the next one', () async {
      final fake = FakeLibrary.demo();
      await fake.saveProgress(
        _progress('show-coastline-s1e2', 1, watched: true),
      );
      final feed = HomeFeed(
        _CoreRows(fake, 'show-coastline-s1e3'),
        catalog: homeCatalogFor(fake),
      );
      bool third(ContinueEntry e) => e.id == 'show-coastline-s1e3';
      expect((await feed.continueRow().first).where(third), isEmpty);
      expect(
        (await feed.continueRow(withNext: true).first).where(third),
        hasLength(1),
      );
      Future<Iterable<String>> next() async => [
        for (final e in await feed.upNext().first) e.episode.id,
      ];
      expect(await next(), contains('show-coastline-s1e3'));

      // Opened for a second: still the next one, still in one row.
      await fake.saveProgress(_progress('show-coastline-s1e3', .005));
      expect((await feed.continueRow().first).where(third), isEmpty);
      expect(await next(), contains('show-coastline-s1e3'));
    });

    test('v0 fallback: no LIB-009 rows, recently added still works', () async {
      final library = FakeLibrary.demo();
      final feed = HomeFeed(library, catalog: BasicHomeCatalog(library));
      final shelves = await feed.shelves().first;
      expect(shelves.map((s) => s.kind), [
        HomeShelfKind.recentMovies,
        HomeShelfKind.recentShows,
      ]);
      expect(await feed.upNext().first, isEmpty);
      expect(await feed.continueRow().first, isNotEmpty);
    });

    test('newest first by date added, unknown last', () {
      LibraryItem item(String id, int? day) => LibraryItem(
        id: id,
        kind: ItemKind.movie,
        title: id,
        filePath: '/$id',
        addedAt: day == null ? null : DateTime(2026, 1, day),
      );
      expect(
        newestFirst([item('a', 1), item('b', null), item('c', 3), item('d', 2)])
            .map((i) => i.id),
        ['c', 'd', 'a', 'b'],
      );
    });
  });

  test('Home reads a page of titles, all of them only for servers', () async {
    // UI-076: the whole list of a large library held up the first frame.
    final family = ValueNotifier(false);
    final page = StreamController<String>.broadcast();
    final all = StreamController<String>.broadcast();
    final seen = <String>[];
    final sub = homePageOrAll(
      page: () => page.stream,
      all: () => all.stream,
      needsAll: () => family.value,
      changes: family,
    ).listen(seen.add);
    await Future<void>.delayed(Duration.zero);
    expect((page.hasListener, all.hasListener), (true, false));
    page.add('page');
    await Future<void>.delayed(Duration.zero);
    family.value = true;
    expect((page.hasListener, all.hasListener), (false, true));
    all.add('all');
    await Future<void>.delayed(Duration.zero);
    expect(seen, ['page', 'all']);
    await sub.cancel();
    expect(all.hasListener, isFalse);
  });
}

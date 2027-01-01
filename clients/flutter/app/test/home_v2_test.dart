// SPDX-License-Identifier: MPL-2.0
//
// One smart Home of redesign v2 (DSN-030, docs/design/vision-v2.md): the
// hero starts on what the user was watching with «Resume» (from the saved
// position) and «Details», the sections are rows whose «See all» opens the
// section, recently added movies and shows share one row, and an empty
// Home leads to adding a source. TV: the remote starts in the menu and Down
// lands on the main action (also test/a11y_focus_test.dart).

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/screens/home_feed.dart';
import 'package:kinolune/screens/home_screen.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:material_ui/material_ui.dart';
import 'package:kinolune/integration/player.dart';
import 'package:kinolune/platform/form_factor.dart';

import 'package:pa_design/pa_design.dart' show PaMoonRing;

import 'support/test_app.dart';

const _desktop = Size(1280, 800);

Finder _key(String k) => find.byKey(ValueKey(k));

Finder _inHero(Finder f) => find.descendant(of: _key('home-hero'), matching: f);

/// Focuses a card (the remote, or Tab): the hero features its title.
Future<void> _focus(WidgetTester t, Finder card) async {
  final box = t.element(card);
  // The card's own node: its caption stands outside of it.
  FocusManager.instance.rootScope.descendants.firstWhere((n) {
    if (n is FocusScopeNode || !n.canRequestFocus || n.skipTraversal) {
      return false;
    }
    var inside = false;
    n.context?.visitAncestorElements((e) => !(inside = e == box));
    return inside;
  }).requestFocus();
  await settle(t, 4);
}

Future<void> _end(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

/// The share on the ring of the hero's main button; null: only light.
double? _heroRing(WidgetTester t) =>
    t.widget<PaMoonRing>(_inHero(find.byType(PaMoonRing)).first).progress;

void main() {
  setUpAll(loadAppFonts);

  testWidgets('the hero resumes the latest Continue entry', (t) async {
    setSurface(t, _desktop);
    final s = await demoServices();
    await t.pumpWidget(testApp(s));
    await settle(t, 6);
    final library = s.library as FakeLibrary;
    final progress = (await library.progress('movie-the-quiet-orbit'))!;
    expect(_inHero(find.text('The Quiet Orbit')), findsOneWidget);
    expect(_inHero(find.text('Resume')), findsOneWidget);
    expect(_inHero(find.text('Details')), findsOneWidget);
    // DSN-053: the ring of the button is the watched share.
    expect(_heroRing(t), greaterThan(0));

    await t.tap(_key('home-hero-play'));
    await settle(t, 6);
    final player = t.widget<PlayerScreen>(find.byType(PlayerScreen));
    expect(player.request.startPositionMs, progress.positionMs);
    expect(player.request.artist, isNull);
    await _end(t);
  });

  testWidgets('BUG-442: a film watched again plays from its place', (t) async {
    setSurface(t, _desktop);
    final s = await demoServices();
    await t.pumpWidget(testApp(s));
    await settle(t, 6);
    final library = s.library as FakeLibrary;
    final place = (await library.progress('movie-the-quiet-orbit'))!;
    await _focus(t, _key('continue-movie-the-quiet-orbit'));
    await library.saveProgress(
      Progress(
        itemId: place.itemId,
        positionMs: place.positionMs,
        durationMs: place.durationMs,
        updatedAt: place.updatedAt,
        watched: true,
      ),
    );
    await settle(t, 6);
    // Out of «Continue watching», as every watched film.
    expect(_inHero(find.text('Resume')), findsNothing);
    expect(_inHero(find.text('The Quiet Orbit')), findsOneWidget);
    await t.tap(_key('home-hero-play'));
    await settle(t, 6);
    final player = t.widget<PlayerScreen>(find.byType(PlayerScreen));
    expect(player.request.startPositionMs, place.positionMs);
    await _end(t);
  });

  // Review of #748: a title the user pointed at keeps no stale position —
  // the hero always resumes from the Continue row as it is now.
  testWidgets('the hero follows the saved position of a pointed title', (
    t,
  ) async {
    setSurface(t, _desktop);
    final s = await demoServices();
    final library = s.library as FakeLibrary;
    await t.pumpWidget(testApp(s));
    await settle(t, 6);
    final card = _key('continue-movie-the-quiet-orbit');
    await scrollHomeTo(t, card);
    await _focus(t, card);

    // Watched further (on another device, or in the player and back).
    final old = (await library.progress('movie-the-quiet-orbit'))!;
    final newer = Progress(
      itemId: old.itemId,
      positionMs: old.positionMs + 1800000,
      durationMs: old.durationMs,
      updatedAt: DateTime(2031),
    );
    await library.saveProgress(newer);
    await settle(t, 4);
    final list = t.state<ScrollableState>(
      find
          .descendant(
            of: find.byType(HomeScreen),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    list.position.jumpTo(0);
    await settle(t, 4);
    expect(_inHero(find.text('Resume')), findsOneWidget);
    await t.tap(_key('home-hero-play'));
    await settle(t, 6);
    final player = t.widget<PlayerScreen>(find.byType(PlayerScreen));
    expect(player.request.startPositionMs, newer.positionMs);
    Navigator.of(t.element(find.byType(PlayerScreen))).pop();
    await settle(t, 6);

    // Finished: the hero plays it from the start, not from the middle.
    await library.saveProgress(
      Progress(
        itemId: old.itemId,
        positionMs: old.durationMs,
        durationMs: old.durationMs,
        updatedAt: DateTime(2032),
        watched: true,
      ),
    );
    await settle(t, 6);
    expect(_inHero(find.text('The Quiet Orbit')), findsOneWidget);
    expect(_inHero(find.text('Resume')), findsNothing);
    expect(_inHero(find.text('Play')), findsOneWidget);
    expect(_heroRing(t), isNull);
    await _end(t);
  });

  testWidgets('a title with a saved position resumes from any row', (t) async {
    setSurface(t, _desktop);
    final s = await demoServices();
    final library = s.library as FakeLibrary;
    await t.pumpWidget(testApp(s));
    await settle(t, 6);
    const id = 'movie-harbor-lights';
    await library.saveProgress(
      Progress(
        itemId: id,
        positionMs: 1200000,
        durationMs: 6000000,
        // The oldest entry: not what the hero starts on.
        updatedAt: DateTime(2000),
      ),
    );
    await settle(t, 4);
    final movies = _key('home-row-movies');
    await scrollHomeTo(t, movies);
    expect(_inHero(find.text('Harbor Lights')), findsNothing);
    final card = find
        .descendant(
          of: movies,
          matching: find.widgetWithText(PosterCard, 'Harbor Lights'),
        )
        .first;
    await t.scrollUntilVisible(
      card,
      200,
      scrollable: find
          .descendant(of: movies, matching: find.byType(Scrollable))
          .first,
    );
    await _focus(t, card);
    t
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(HomeScreen),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position
        .jumpTo(0);
    await settle(t, 4);
    expect(_inHero(find.text('Harbor Lights')), findsOneWidget);
    expect(_inHero(find.text('Resume')), findsOneWidget);
    await t.tap(_key('home-hero-play'));
    await settle(t, 6);
    final player = t.widget<PlayerScreen>(find.byType(PlayerScreen));
    expect(player.request.startPositionMs, 1200000);
    await _end(t);
  });

  testWidgets('«Details» opens the title page', (t) async {
    setSurface(t, _desktop);
    await t.pumpWidget(testApp(await demoServices()));
    await settle(t, 6);
    await t.tap(_key('home-hero-details'));
    await settle(t, 6);
    expect(find.byType(MovieDetailScreen), findsOneWidget);
    await _end(t);
  });

  testWidgets('sections are rows; «See all» opens the section', (t) async {
    setSurface(t, _desktop);
    await t.pumpWidget(testApp(await demoServices()));
    await settle(t, 6);
    final recent = _key('home-shelf-recent');
    await scrollHomeTo(t, recent);
    expect(
      find.descendant(of: recent, matching: find.text('Recently Added')),
      findsOneWidget,
    );
    final movies = _key('home-row-movies');
    await scrollHomeTo(t, movies);
    // Clear of the bar that floats over the top of the page.
    await t.drag(_key('home-list'), const Offset(0, 160));
    await settle(t, 6);
    await t.tap(
      find.descendant(of: movies, matching: find.byType(TextButton)).first,
    );
    await settle(t, 6);
    expect(
      t.state<AppShellState>(find.byType(AppShell)).section,
      Section.movies,
    );
    expect(find.text('14 titles'), findsOneWidget);
    await _end(t);
  });

  testWidgets('a long press on an album opens its menu and does not play it', (
    t,
  ) async {
    setSurface(t, _desktop);
    final services = await demoServices();
    await t.pumpWidget(testApp(services));
    await settle(t, 6);
    final music = _key('home-row-music');
    await scrollHomeTo(t, music);
    final album = find.descendant(of: music, matching: find.byType(AlbumCard));
    // Clear of the bar that floats over the top of the page.
    await Scrollable.ensureVisible(t.element(album.first), alignment: .4);
    await settle(t, 6);
    await t.longPress(album.first);
    await settle(t, 8);
    expect(_key('album-menu-play'), findsOneWidget);
    expect(services.music.current, isNull);
    await _end(t);
  });

  testWidgets('BUG-747: the menu of a poster on Home knows it is watched', (
    t,
  ) async {
    setSurface(t, _desktop);
    final services = await demoServices();
    await t.pumpWidget(testApp(services));
    await settle(t, 6);
    final row = _key('home-row-movies');
    await scrollHomeTo(t, row);
    final card = find.descendant(of: row, matching: find.byType(PosterCard));
    Future<void> menu() async {
      await Scrollable.ensureVisible(t.element(card.first), alignment: .4);
      await settle(t, 6);
      await t.longPress(card.first);
      await settle(t, 8);
    }

    await menu();
    await t.tap(_key('item-menu-markWatched'));
    await settle(t, 8);
    await menu();
    expect(_key('item-menu-markUnwatched'), findsOneWidget);
    expect(_key('item-menu-markWatched'), findsNothing);
    await _end(t);
  });

  test('recently added movies and shows share one row, newest first', () {
    LibraryItem item(String id, ItemKind kind, int day) => LibraryItem(
      id: id,
      kind: kind,
      title: id,
      filePath: '/m/$id',
      addedAt: DateTime(2030, 1, day),
    );
    final rows = homeRecentlyAdded([
      HomeShelf(
        kind: HomeShelfKind.recentMovies,
        items: [item('m2', ItemKind.movie, 2), item('m1', ItemKind.movie, 1)],
      ),
      HomeShelf(
        kind: HomeShelfKind.recentShows,
        items: [item('s3', ItemKind.show, 3)],
      ),
      HomeShelf(
        kind: HomeShelfKind.genre,
        name: 'Drama',
        items: [item('g9', ItemKind.movie, 9)],
      ),
    ]);
    expect([for (final i in rows) i.id], ['s3', 'm2', 'm1']);
  });

  testWidgets('an empty Home leads to adding a source', (t) async {
    setSurface(t, const Size(390, 844));
    final s = await demoServices(empty: true);
    // A user who skipped the first-run setup.
    await s.completeOnboarding();
    await t.pumpWidget(testApp(s));
    await settle(t, 6);
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(_key('home-find-sources'), findsOneWidget);
    await t.tap(_key('home-add-source'));
    await settle(t, 6);
    expect(find.text('Add source'), findsWidgets);
    await _end(t);
  });

  testWidgets('TV: Down from the menu lands on «Add a source»', (t) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    final s = await demoServices(empty: true);
    await s.completeOnboarding();
    await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
    await settle(t, 6);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'menu-home');
    await pressKey(t, LogicalKeyboardKey.arrowDown);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'home-main-action');
    await _end(t);
  });
}

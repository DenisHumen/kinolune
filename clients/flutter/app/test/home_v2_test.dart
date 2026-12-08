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

import 'support/test_app.dart';

const _desktop = Size(1280, 800);

Finder _key(String k) => find.byKey(ValueKey(k));

Finder _inHero(Finder f) => find.descendant(of: _key('home-hero'), matching: f);

Future<void> _end(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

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
    expect(_inHero(find.byType(KProgressBar)), findsOneWidget);

    await t.tap(_key('home-hero-play'));
    await settle(t, 6);
    final player = t.widget<PlayerScreen>(find.byType(PlayerScreen));
    expect(player.request.startPositionMs, progress.positionMs);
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

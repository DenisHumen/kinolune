// SPDX-License-Identifier: MPL-2.0
//
// DSN-054, the library group: what the new pages do. Search begins with the
// library, shows its best answer large and never ends in an empty page; a
// show stands like a film, with its episodes on the first screen; the menu of
// a card has a second level; the facts of the file are folded.

import 'dart:async';

import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/detail_sections.dart' show GlassBackButton;
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/screens/search_model.dart';
import 'package:kinolune/screens/search_screen.dart';
import 'package:kinolune/screens/search_start.dart';
import 'package:kinolune/screens/show_detail_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:kinolune/widgets/genre_names.dart';
import 'package:kinolune/widgets/long_press_menu.dart';
import 'package:kinolune/widgets/waiting.dart';
import 'package:material_ui/material_ui.dart';

import 'package:pa_design/pa_design.dart' show PaCrescent;

import 'support/test_app.dart';

/// The demo library that answers when it is told to, or fails.
class _Slow extends FakeLibrary {
  _Slow() : super.demo(scanStepDelay: Duration.zero, openFilms: true);

  Completer<void>? hold;
  bool broken = false;

  Future<void> _gate() async {
    await hold?.future;
    if (broken) throw StateError('no library');
  }

  @override
  Stream<List<LibraryItem>> movies() async* {
    await _gate();
    yield* super.movies();
  }

  @override
  Future<List<SearchGroup>> searchGrouped(
    String query, {
    int perGroup = searchPerGroupDefault,
  }) async {
    await _gate();
    return super.searchGrouped(query, perGroup: perGroup);
  }
}

Finder _key(String k) => find.byKey(ValueKey(k));

Finder _card(String title) =>
    find.byWidgetPredicate((w) => w is PosterCard && w.item.title == title);

LibraryItem _title(String title, {ItemKind kind = ItemKind.movie}) =>
    LibraryItem(
      id: title,
      kind: kind,
      title: title,
      filePath: '/media/$title.mkv',
      addedAt: demoNow,
    );

Future<void> _start(
  WidgetTester t,
  Section section, {
  FormFactor ff = FormFactor.desktop,
  Size size = const Size(1440, 900),
}) async {
  setSurface(t, size);
  await t.pumpWidget(
    testApp(
      await demoServices(
        library: FakeLibrary.demo(
          scanStepDelay: Duration.zero,
          openFilms: true,
        ),
      ),
      formFactor: ff,
      section: section,
    ),
  );
  await settle(t);
}

Future<void> _done(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

Future<void> _revealCard(WidgetTester t, String title) async {
  if (_card(title).evaluate().isEmpty) {
    await t.scrollUntilVisible(
      _card(title),
      200,
      scrollable: pageScrollables().first,
    );
  }
  await showClearOfBar(t, _card(title).first);
}

Future<void> _openCard(WidgetTester t, String title) async {
  await _revealCard(t, title);
  await t.tap(_card(title).hitTestable().first);
  await settle(t);
}

void main() {
  setUpAll(loadAppFonts);

  group('the best match', () {
    test('the same words before a beginning before a word inside', () {
      expect(matchRank('The Archive', 'the archive'), 3);
      expect(matchRank('The Archive', 'the ar'), 2);
      expect(matchRank('The Archive', 'archive'), 1);
      expect(matchRank('The Archive', 'fires'), 0);
      expect(matchRank('The Archive', ''), 0);
    });

    test('over films and shows; none when only the story matched several', () {
      final films = SearchHits(SearchSection.movies, [
        _title('Night of the Archive'),
        _title('Archivists'),
      ]);
      final shows = SearchHits(SearchSection.shows, [
        _title('Archive', kind: ItemKind.show),
      ]);
      expect(bestMatch([films, shows], 'archive')?.title, 'Archive');
      expect(bestMatch([films], '2024'), isNull);
      expect(
        bestMatch([
          SearchHits(SearchSection.movies, [_title('Solaris')]),
        ], 'солярис')?.title,
        'Solaris',
      );
      expect(bestMatch(const [], 'archive'), isNull);
    });
  });

  test('closest titles: a slip of the finger finds the film', () async {
    final library = FakeLibrary.demo(scanStepDelay: Duration.zero);
    final close = await closestTitles(library, 'coper skii');
    expect(close.first.title, 'Copper Sky');
    expect(await closestTitles(library, 'zzzzqqq'), isEmpty);
    expect(await closestTitles(library, 'co'), isEmpty);
  });

  for (final (ff, size) in const [
    (FormFactor.desktop, Size(1440, 900)),
    (FormFactor.phone, Size(390, 844)),
    (FormFactor.tv, Size(960, 540)),
  ]) {
    testWidgets('Search begins with the genres of the library (${ff.name})', (
      t,
    ) async {
      await _start(t, Section.search, ff: ff, size: size);
      final tile = _key('search-genre-Comedy');
      expect(tile, findsOneWidget);
      await showClearOfBar(t, tile);
      await t.tap(tile);
      await settle(t);
      expect(_key('search-genre'), findsOneWidget);
      expect(find.text('Comedy'), findsWidgets);
      expect(find.byType(PosterCard).hitTestable(), findsWidgets);
      expect(t.takeException(), isNull);
      await _done(t);
    });
  }

  testWidgets('an empty library: the crescent waits for the first word', (
    t,
  ) async {
    setSurface(t, const Size(1440, 900));
    await t.pumpWidget(
      testApp(
        await demoServices(library: FakeLibrary.items(const [])),
        section: Section.search,
      ),
    );
    await settle(t);
    expect(find.byType(PaCrescent), findsOneWidget);
    expect(find.text('Search your library'), findsOneWidget);
    // In the middle of the page, not of the field.
    expect(t.getCenter(find.byType(PaCrescent)).dx, closeTo(720, 1));
    await _done(t);
  });

  testWidgets('one answer is the banner alone; nothing found shows the '
      'nearest titles, then the genres', (t) async {
    await _start(t, Section.search);
    await t.enterText(find.byType(TextField), 'copper sky');
    await settle(t);
    expect(_key('search-best'), findsOneWidget);
    expect(_key('search-movies'), findsNothing);
    // The field keeps its place and its focus over the picture.
    final field = t.getRect(find.byType(TextField));
    expect(find.byType(TextField).hitTestable(), findsOneWidget);
    await t.enterText(find.byType(TextField), 'coper skii');
    await settle(t);
    expect(t.getRect(find.byType(TextField)), field);
    expect(_key('search-best'), findsNothing);
    expect(
      find.descendant(of: _key('search-close'), matching: _card('Copper Sky')),
      findsOneWidget,
    );
    await t.enterText(find.byType(TextField), 'zzzzqqq');
    await settle(t);
    expect(_key('search-close'), findsNothing);
    expect(_key('search-genre-Comedy'), findsOneWidget);
    await _done(t);
  });

  testWidgets('the best match opens its page and is remembered', (t) async {
    await _start(t, Section.search);
    await t.enterText(find.byType(TextField), 'copper');
    await settle(t);
    await t.tap(_key('search-best-open'));
    await settle(t);
    expect(find.byType(MovieDetailScreen), findsOneWidget);
    await _done(t);
  });

  for (final (ff, size) in const [
    (FormFactor.desktop, Size(1440, 900)),
    (FormFactor.tv, Size(960, 540)),
  ]) {
    testWidgets('a show has no small poster, its episodes are on the first '
        'screen (${ff.name})', (t) async {
      await _start(t, Section.shows, ff: ff, size: size);
      await _openCard(t, 'Orchard Street');
      expect(find.byType(ShowDetailScreen), findsOneWidget);
      expect(_key('detail-poster'), findsNothing);
      final still = find
          .descendant(
            of: _key('show-episode-row'),
            matching: find.byType(AspectRatio),
          )
          .first;
      if (ff == FormFactor.tv) {
        // DSN-067: their tops are in sight, one «Down» brings them whole.
        expect(t.getRect(still).top, lessThan(size.height - 30));
        await pressKey(t, LogicalKeyboardKey.arrowDown);
        await settle(t, 8);
        expect(t.getRect(still).bottom, lessThanOrEqualTo(size.height));
        expect(_key('show-all-episodes'), findsNothing);
        await _done(t);
        return;
      }
      expect(t.getRect(still).bottom, lessThanOrEqualTo(size.height));
      // The seasons and «All episodes» share a line.
      expect(
        t.getRect(_key('show-all-episodes')).center.dy,
        closeTo(t.getRect(_key('season-tabs')).center.dy, 6),
      );
      await _done(t);
    });
  }

  testWidgets('a started title goes on from Search, with its ring', (t) async {
    await _start(t, Section.search);
    final library = Services.read(t.element(find.byType(TextField))).library;
    final film = (await library.movies().first).firstWhere(
      (i) => i.title == 'Copper Sky',
    );
    await library.saveProgress(
      Progress(
        itemId: film.id,
        positionMs: 30 * 60000,
        durationMs: 100 * 60000,
        updatedAt: demoNow,
      ),
    );
    await t.enterText(find.byType(TextField), 'copper sky');
    await settle(t);
    KButton play() => t.widget<KButton>(_key('search-best-play'));
    expect(play().label, 'Resume');
    expect(play().progress, closeTo(.3, .001));
    expect(play().detail, '1 h 10 min left');
    // Watched meanwhile: the button follows.
    await library.saveProgress(
      Progress(
        itemId: film.id,
        positionMs: 0,
        durationMs: 100 * 60000,
        updatedAt: demoNow,
      ),
    );
    await settle(t);
    expect(play().label, 'Play');
    expect(play().progress, isNull);
    await _done(t);
  });

  testWidgets('a genre waits, tells of a failure and of an empty shelf', (
    t,
  ) async {
    setSurface(t, const Size(1440, 900));
    final library = _Slow();
    await t.pumpWidget(
      testApp(await demoServices(library: library), section: Section.search),
    );
    await settle(t);
    final page = Navigator.of(t.element(find.byType(SearchScreen)));
    void open(String genre) => page
        .push(
          MaterialPageRoute<void>(
            builder: (_) => SearchGenreScreen(genre: genre),
          ),
        )
        .ignore();

    library.hold = Completer();
    open('Drama');
    await settle(t, 40);
    expect(find.byType(WaitingShape), findsWidgets);
    expect(find.bySemanticsLabel('Reading the library…'), findsOneWidget);
    library.broken = true;
    library.hold!.complete();
    await settle(t);
    expect(_key('search-page-error'), findsOneWidget);
    library
      ..hold = null
      ..broken = false;
    await t.tap(_key('search-page-retry'));
    await settle(t);
    expect(find.byType(PosterCard).hitTestable(), findsWidgets);

    page.pop();
    await settle(t);
    open('Western');
    await settle(t);
    expect(_key('search-page-empty'), findsOneWidget);
    // «Back» is the round glass of the bar, as on the pages of titles.
    await t.tap(find.byType(GlassBackButton).hitTestable());
    await settle(t);
    expect(_key('search-genre'), findsNothing);
    await _done(t);
  });

  testWidgets('a search that takes long shows shapes; a failure can be tried '
      'again', (t) async {
    setSurface(t, const Size(1440, 900));
    final library = _Slow();
    await t.pumpWidget(
      testApp(await demoServices(library: library), section: Section.search),
    );
    await settle(t);
    library.hold = Completer();
    await t.enterText(find.byType(TextField), 'copper');
    await settle(t, 40);
    expect(_key('search-waiting'), findsOneWidget);
    library.broken = true;
    library.hold!.complete();
    await settle(t);
    expect(_key('search-error'), findsOneWidget);
    library.broken = false;
    await t.tap(_key('search-retry'));
    await settle(t);
    expect(_key('search-best'), findsOneWidget);
    await _done(t);
  });

  test('a common genre is said in the language of the app', () {
    final ru = lookupAppLocalizations(const Locale('ru'));
    final uk = lookupAppLocalizations(const Locale('uk'));
    final en = lookupAppLocalizations(const Locale('en'));
    expect(genreName(ru, 'Comedy'), 'Комедия');
    expect(genreName(uk, 'фантастика'), 'Фантастика');
    expect(genreName(en, 'ужасы'), 'Horror');
    // Unknown ones stay as the library has them.
    expect(genreName(ru, 'Giallo'), 'Giallo');
  });

  testWidgets('no name of a person hangs over the margin of the page', (
    t,
  ) async {
    for (final (ff, size) in const [
      (FormFactor.phone, Size(390, 844)),
      (FormFactor.desktop, Size(1440, 900)),
    ]) {
      await _start(t, Section.movies, ff: ff, size: size);
      await _openCard(t, 'Big Buck Bunny');
      final name = find.text('Sacha Goedegebure');
      await t.scrollUntilVisible(
        name,
        200,
        scrollable: find
            .descendant(
              of: find.byType(MovieDetailScreen),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await settle(t, 4);
      final heading = t.getRect(find.text('Cast & Crew'));
      expect(t.getRect(name).left, closeTo(heading.left, 1));
      final words = t.renderObject<RenderParagraph>(name);
      expect(words.didExceedMaxLines, isFalse);
      await _done(t);
    }
  });

  testWidgets('the facts of the file are one line until asked for', (t) async {
    await _start(t, Section.movies);
    await _openCard(t, 'Copper Sky');
    final fold = _key('detail-tech-fold');
    await t.scrollUntilVisible(
      fold,
      300,
      scrollable: find
          .descendant(
            of: find.byType(MovieDetailScreen),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await settle(t, 4);
    final path = find.textContaining('Copper Sky (2025)');
    expect(path, findsNothing);
    await showClearOfBar(t, fold);
    await t.tap(fold);
    await settle(t);
    expect(path, findsOneWidget);
    await t.tap(fold);
    await settle(t);
    expect(path, findsNothing);
    await _done(t);
  });

  testWidgets('another season comes in from its side', (t) async {
    await _start(t, Section.shows);
    await _openCard(t, 'Orchard Street');
    double left() => t
        .getTopLeft(
          find
              .descendant(
                of: _key('show-episode-row'),
                matching: find.byType(AspectRatio),
              )
              .first,
        )
        .dx;
    final rest = left();
    // Season 3 is chosen: 4 stands to its right, 1 to its left.
    for (final (tab, right) in const [
      ('Season 4', true),
      ('Season 1', false),
    ]) {
      await t.tap(find.text(tab).hitTestable().first);
      await t.pump();
      await t.pump(const Duration(milliseconds: 40));
      expect(left(), right ? greaterThan(rest) : lessThan(rest), reason: tab);
      await settle(t);
      expect(left(), closeTo(rest, .5));
    }
    await _done(t);
  });

  testWidgets('a phone: the page darkens under «Back» as it scrolls', (
    t,
  ) async {
    await _start(
      t,
      Section.movies,
      ff: FormFactor.phone,
      size: const Size(390, 844),
    );
    await _openCard(t, 'Copper Sky');
    double shade() => t
        .widget<Opacity>(
          find
              .ancestor(
                of: _key('detail-top-shade'),
                matching: find.byType(Opacity),
              )
              .first,
        )
        .opacity;
    expect(shade(), 0);
    await t.drag(
      find
          .descendant(
            of: find.byType(MovieDetailScreen),
            matching: find.byType(CustomScrollView),
          )
          .first,
      const Offset(0, -300),
    );
    await settle(t);
    expect(shade(), 1);
    await _done(t);
  });

  testWidgets('one entry is not a group: marks and lists stand together', (
    t,
  ) async {
    await _start(t, Section.movies);
    await _revealCard(t, 'Copper Sky');
    await t.tap(
      _card('Copper Sky').hitTestable().first,
      buttons: kSecondaryButton,
    );
    await settle(t);
    double y(String k) => t.getCenter(_key('item-menu-$k')).dy;
    final step = y('more') - y('details');
    expect(y('playlist') - y('markWatched'), closeTo(step, 1));
    expect(y('details') - y('playlist'), greaterThan(step + 4));
    await _done(t);
  });

  group('the menu of a card', () {
    Future<String?> open(WidgetTester t, FormFactor ff) async {
      String? picked;
      setSurface(
        t,
        ff == FormFactor.tv ? const Size(960, 540) : const Size(390, 844),
      );
      await t.pumpWidget(
        testApp(await demoServices(), formFactor: ff, section: Section.home),
      );
      await settle(t);
      final context = t.element(find.byType(Scaffold).first);
      showLongPressMenu<String>(
        context,
        label: 'Menu',
        sections: const [
          [
            LongPressMenuAction(
              value: 'one',
              key: ValueKey('m-one'),
              icon: Icons.abc,
              label: 'One',
            ),
            LongPressMenuAction(
              value: 'more',
              key: ValueKey('m-more'),
              icon: Icons.more_horiz,
              label: 'More',
              more: [
                LongPressMenuAction(
                  value: 'rare',
                  key: ValueKey('m-rare'),
                  icon: Icons.abc,
                  label: 'Rare',
                ),
              ],
            ),
          ],
        ],
      ).then((v) => picked = v);
      await settle(t, 6);
      return picked;
    }

    testWidgets('the second level by touch', (t) async {
      await open(t, FormFactor.phone);
      expect(_key('m-rare'), findsNothing);
      await t.tap(_key('m-more'));
      await settle(t, 6);
      expect(_key('m-one'), findsNothing);
      await t.tap(_key('long-press-menu-back').first);
      await settle(t, 6);
      expect(_key('m-one'), findsOneWidget);
      await t.tap(_key('m-more'));
      await settle(t, 6);
      await t.tap(_key('m-rare'));
      await settle(t, 6);
      expect(_key('m-rare'), findsNothing);
      await _done(t);
    });

    testWidgets('the remote: Back goes a level up, then closes', (t) async {
      await open(t, FormFactor.tv);
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      await pressKey(t, LogicalKeyboardKey.select);
      expect(_key('m-rare'), findsOneWidget);
      // The focus is inside the level that opened.
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      final focus = FocusManager.instance.primaryFocus!.context!;
      expect(
        focus.findAncestorWidgetOfExactType<LongPressMenuEntry>()?.key,
        const ValueKey('m-rare'),
      );
      await pressKey(t, LogicalKeyboardKey.escape);
      expect(_key('m-one'), findsOneWidget);
      await pressKey(t, LogicalKeyboardKey.escape);
      expect(_key('m-one'), findsNothing);
      await _done(t);
    });
  });
}

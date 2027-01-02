// SPDX-License-Identifier: MPL-2.0
//
// DSN-065: the first screen of Home on a TV. The picture of the film in
// focus, one low row under it, its name and one line of facts; the capsule
// «Details» one «Up» away. With KINOLUNE_SCREENSHOTS_DIR set the frames go
// there.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/app_menu.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/detail_sections.dart' show DetailHero;
import 'package:kinolune/screens/home_feed.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/tv_mode/home/tv_dense.dart';
import 'package:kinolune/tv_mode/home/tv_first_cards.dart';
import 'package:kinolune/tv_mode/home/tv_first_row.dart';
import 'package:kinolune/tv_mode/parts/tv_light.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart' hide pressKey;

FocusNode get _focus => FocusManager.instance.primaryFocus!;
Finder _key(String k) => find.byKey(ValueKey(k));
String _text(WidgetTester t, String k) => t.widget<Text>(_key(k)).data!;

/// The card of the row that has the focus; null: none.
String? _card() {
  String? id;
  _focus.context?.visitAncestorElements((e) {
    final k = e.widget.key;
    if (k is ValueKey<String> && k.value.startsWith('tv-first-')) {
      id = k.value;
      return false;
    }
    return true;
  });
  return id;
}

Future<void> _press(WidgetTester t, LogicalKeyboardKey key) async {
  await t.sendKeyEvent(key);
  await settle(t, 6);
}

void main() {
  setUpAll(loadAppFonts);

  Future<AppServices> open(WidgetTester t, {double size = 1}) async {
    setSurface(t, const Size(1920, 1080), dpr: 1);
    final s = await demoServices();
    await s.setLocale(const Locale('ru'));
    await s.tvMode.load();
    await s.tvMode.setInterfaceSize(size);
    await t.pumpWidget(testApp(s, formFactor: FormFactor.desktop));
    await settle(t);
    s.tvMode.set(true);
    await settle(t, 20);
    // BUG-816: whoever clicked «TV mode» finds the first card lit.
    final first = t.widgetList<TvFirstRow>(_key('tv-home-first')).firstOrNull;
    if (first != null) expect(_card(), 'tv-first-${first.cards.first.id}');
    // The walks below begin in the menu.
    final shell = t.state<AppShellState>(find.byType(AppShell));
    shell.menuFocus[Section.home]!.requestFocus();
    await settle(t, 2);
    return s;
  }

  testWidgets('BUG-736: the app is not built anew for the TV mode', (t) async {
    final s = await demoServices();
    await s.tvMode.load();
    await t.pumpWidget(testApp(s, formFactor: FormFactor.desktop));
    await settle(t);
    final before = t.element(find.byType(AppMenuBar));
    s.tvMode.set(true);
    await settle(t, 20);
    expect(t.takeException(), isNull);
    expect(t.element(find.byType(AppMenuBar)), same(before));
    s.tvMode.set(false);
    await settle(t, 20);
    expect(t.element(find.byType(AppMenuBar)), same(before));
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  for (final size in [1.0, 1.15, 1.3]) {
    final percent = (size * 100).round();
    testWidgets('the first screen at $percent %', (t) async {
      await open(t, size: size);
      expect(_key('tv-home-first'), findsOneWidget);
      expect(_key('home-hero'), findsNothing);
      await _press(t, LogicalKeyboardKey.arrowDown);
      // The first card, though it is not under the word of the menu.
      final cards = t.widget<TvFirstRow>(_key('tv-home-first')).cards;
      expect(_card(), 'tv-first-${cards.first.id}');
      await settle(t, 6);
      await capture(t, 'dsn-065-home-$percent');
      expect(t.takeException(), isNull);
      final screen = Offset.zero & const Size(1920, 1080);
      for (final k in ['tv-first-name', 'tv-first-facts', 'tv-first-more']) {
        final r = t.getRect(_key(k));
        expect(screen.contains(r.topLeft), isTrue, reason: '$k $r');
        expect(screen.contains(r.bottomRight), isTrue, reason: '$k $r');
      }
      expect(_text(t, 'tv-first-name'), cards.first.title);

      // Along the row and back: the words follow, the card is whole.
      for (var i = 1; i < cards.length; i++) {
        await _press(t, LogicalKeyboardKey.arrowRight);
        expect(_card(), 'tv-first-${cards[i].id}');
        expect(_text(t, 'tv-first-name'), cards[i].title);
        final r = t.getRect(_key('tv-first-${cards[i].id}'));
        expect(r.left, greaterThanOrEqualTo(0));
        expect(r.right, lessThanOrEqualTo(1920));
      }
      await capture(t, 'dsn-065-home-$percent-end');
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }

  for (final size in [1.0, 1.15, 1.3]) {
    final percent = (size * 100).round();
    testWidgets('more shelves: two are whole at $percent %', (t) async {
      final s = await open(t, size: size);
      // Changed in the settings, Home is there already.
      await s.tvMode.setDenseHome(true);
      await settle(t, 10);
      await _press(t, LogicalKeyboardKey.arrowDown);
      await settle(t, 6);
      expect(t.takeException(), isNull);
      await capture(t, 'dsn-073-dense-$percent');
      final cards = t.widget<TvFirstRow>(_key('tv-home-first')).cards;
      Rect card(int i) => t.getRect(_key('tv-first-${cards[i].id}'));
      // Posters, all as large, seven beside each other.
      expect(card(0).width, closeTo(card(1).width, .5));
      expect(card(0).height / card(0).width, closeTo(1.5, .01));
      expect(card(0).width * 7 + 6 * 40 * size, lessThan(1920 - 120 * size));
      expect(card(0).top, closeTo(172 * size, 2));

      // One «Down»: that shelf and the next one, whole.
      await _press(t, LogicalKeyboardKey.arrowDown);
      await settle(t, 10);
      await capture(t, 'dsn-073-dense-$percent-shelves');
      final whole = {
        for (final e in find.byType(PosterCard).evaluate())
          if (t.getRect(find.byWidget(e.widget)) case final r
              when r.top >= 0 &&
                  r.top + (r.width * 1.5) <= 1080 &&
                  r.left >= 0 &&
                  r.left < 1920)
            r.top.round(),
      };
      expect(whole.length, greaterThanOrEqualTo(2), reason: '$whole');

      // The words stand under the card in the focus only, and are whole up
      // to the end of the shelf.
      final name = find.byKey(const ValueKey('tv-dense-name'));
      expect(name, findsOneWidget);
      final names = <String>{};
      for (var i = 0; i < 9; i++) {
        names.add(t.widget<Text>(name).data!);
        final r = t.getRect(name);
        expect(r.left, greaterThanOrEqualTo(0));
        expect(r.right, lessThanOrEqualTo(1920));
        // The card and its ring are inside the margins of the page.
        final card = t.getRect(
          find.ancestor(of: name, matching: find.byType(PosterCard)).first,
        );
        expect(card.left, greaterThanOrEqualTo(70));
        expect(card.right, lessThanOrEqualTo(1920 - 70));
        await _press(t, LogicalKeyboardKey.arrowRight);
        await settle(t, 6);
        if (name.evaluate().isEmpty) break;
      }
      expect(names.length, greaterThan(5));
      await capture(t, 'dsn-073-dense-$percent-end');
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }

  testWidgets('more shelves: «Up» lights «Details» in the line of facts', (
    t,
  ) async {
    final s = await open(t);
    await s.tvMode.setDenseHome(true);
    await settle(t, 10);
    bool onWord() =>
        _focus.context!.findAncestorWidgetOfExactType<KFocusable>()?.key ==
        const ValueKey('tv-first-details');
    await _press(t, LogicalKeyboardKey.arrowDown);
    await _press(t, LogicalKeyboardKey.arrowRight);
    final card = _card();
    final facts = t.getRect(_key('tv-first-facts'));
    await _press(t, LogicalKeyboardKey.arrowUp);
    expect(onWord(), isTrue);
    await capture(t, 'dsn-065-dense-details');
    // Beside the facts, and they stand where they were.
    expect(t.getRect(_key('tv-first-facts')), facts);
    final word = t.getRect(_key('tv-first-details'));
    expect(word.left, greaterThan(facts.right));
    expect(word.center.dy, closeTo(facts.center.dy, 3));
    // Down is the card, to the side its neighbour.
    await _press(t, LogicalKeyboardKey.arrowDown);
    expect(_card(), card);
    await _press(t, LogicalKeyboardKey.arrowUp);
    await _press(t, LogicalKeyboardKey.arrowRight);
    expect(_card(), isNot(card));
    await _press(t, LogicalKeyboardKey.arrowLeft);
    expect(_card(), card);
    // Up twice is the menu, from there the card, past the word.
    await _press(t, LogicalKeyboardKey.arrowUp);
    await _press(t, LogicalKeyboardKey.arrowUp);
    final AppShellState shell = t.state(find.byType(AppShell));
    expect(shell.menuFocus[Section.home]!.hasFocus, isTrue);
    await _press(t, LogicalKeyboardKey.arrowDown);
    expect(_card(), card);
    // The next shelf is one «Down» away, and one «Up» back.
    await _press(t, LogicalKeyboardKey.arrowDown);
    expect(_card(), isNull);
    expect(onWord(), isFalse);
    await _press(t, LogicalKeyboardKey.arrowUp);
    expect(_card(), isNotNull);
    // «OK» on the word opens the page.
    await _press(t, LogicalKeyboardKey.arrowUp);
    expect(onWord(), isTrue);
    await _press(t, LogicalKeyboardKey.select);
    await settle(t, 10);
    expect(find.byType(DetailHero), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('more shelves: every kind of card has the one large name', (
    t,
  ) async {
    setSurface(t, const Size(960, 540));
    final s = await demoServices();
    Widget row(List<Widget> cards) => SizedBox(
      height: 200,
      child: ListView(scrollDirection: Axis.horizontal, children: cards),
    );
    await t.pumpWidget(
      Services(
        services: s,
        child: FormFactorScope(
          formFactor: FormFactor.tv,
          child: MaterialApp(
            localizationsDelegates: kLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: TvDense(
                child: Column(
                  children: [
                    row([
                      for (final n in ['A summer by the sea', 'Snow'])
                        LandscapeCard(
                          seed: n,
                          title: n,
                          subtitle: '12 min',
                          width: 205,
                          autofocus: n == 'Snow',
                          onTap: () {},
                        ),
                    ]),
                    row([
                      for (final n in ['Night songs', 'Rain'])
                        AlbumCard(
                          seed: n,
                          title: n,
                          subtitle: 'Somebody',
                          width: 130,
                          onTap: () {},
                        ),
                    ]),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await settle(t, 6);
    final name = find.byKey(const ValueKey('tv-dense-name'));
    expect(t.widget<Text>(name).data, 'Snow');
    await _press(t, LogicalKeyboardKey.arrowLeft);
    await settle(t, 6);
    expect(t.widget<Text>(name).data, 'A summer by the sea');
    await _press(t, LogicalKeyboardKey.arrowDown);
    await settle(t, 6);
    // One name on the page, of the album now.
    expect(t.widget<Text>(name).data, anyOf('Night songs', 'Rain'));
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('«Up» is the capsule, then the menu; «Down» is the same card', (
    t,
  ) async {
    await open(t);
    await _press(t, LogicalKeyboardKey.arrowDown);
    await _press(t, LogicalKeyboardKey.arrowRight);
    final card = _card();
    await _press(t, LogicalKeyboardKey.arrowUp);
    expect(
      _focus.context!.findAncestorWidgetOfExactType<KFocusable>()!.key,
      const ValueKey('tv-first-details'),
    );
    await capture(t, 'dsn-065-home-details');
    final capsule = t.getRect(_key('tv-first-details'));
    expect(capsule.left, closeTo(t.getRect(_key(card!)).left, 12));
    await _press(t, LogicalKeyboardKey.arrowDown);
    expect(_card(), card);
    await _press(t, LogicalKeyboardKey.arrowUp);
    await _press(t, LogicalKeyboardKey.arrowUp);
    final AppShellState shell = t.state(find.byType(AppShell));
    expect(shell.menuFocus[Section.home]!.hasFocus, isTrue);
    // From the menu past the capsule.
    await _press(t, LogicalKeyboardKey.arrowDown);
    expect(_card(), card);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  for (final hide in [false, true]) {
    testWidgets('a show without a picture: the still of the next episode'
        '${hide ? ' is not shown to who asked not to be told' : ''}', (
      t,
    ) async {
      setSurface(t, const Size(1920, 1080), dpr: 1);
      final now = DateTime(2026, 11, 20, 12);
      LibraryItem item(ItemKind kind, String id, [int? episode]) => LibraryItem(
        id: id,
        kind: kind,
        title: 'Long Voyage $id',
        showId: episode == null ? null : 'show',
        season: episode == null ? null : 1,
        episode: episode,
        filePath: '/media/$id',
        backdropUrl: episode == null ? null : 'demo:backdrop/$id',
        durationMs: 44 * 60000,
        addedAt: now,
        matchConfidence: .97,
      );
      final s = await demoServices(
        library: FakeLibrary.items(
          [
            item(ItemKind.show, 'show'),
            item(ItemKind.episode, 'e1', 1),
            item(ItemKind.episode, 'e2', 2),
          ],
          progress: [
            Progress(
              itemId: 'e1',
              positionMs: 44 * 60000,
              durationMs: 44 * 60000,
              updatedAt: now,
              watched: true,
            ),
          ],
        ),
      );
      await s.setHideSpoilers(hide);
      await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
      await settle(t, 20);
      final card = t.widget<TvFirstRow>(_key('tv-home-first')).cards.first;
      expect(card.id, 'next-e2');
      expect(card.wideUrl, hide ? isNull : 'demo:backdrop/e2');
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }

  testWidgets('along the row there is one name in every frame', (t) async {
    await open(t);
    await _press(t, LogicalKeyboardKey.arrowDown);
    final cards = t.widget<TvFirstRow>(_key('tv-home-first')).cards;
    for (var i = 1; i < 4; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pump();
      for (var f = 0; f < 12; f++) {
        await t.pump(const Duration(milliseconds: 16));
        expect(_text(t, 'tv-first-name'), cards[i].title);
      }
    }
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('far down the page and back: the same card', (t) async {
    await open(t);
    await _press(t, LogicalKeyboardKey.arrowDown);
    await _press(t, LogicalKeyboardKey.arrowRight);
    await _press(t, LogicalKeyboardKey.arrowRight);
    final card = _card();
    for (var i = 0; i < 4; i++) {
      await _press(t, LogicalKeyboardKey.arrowDown);
    }
    for (var i = 0; i < 4; i++) {
      await _press(t, LogicalKeyboardKey.arrowUp);
    }
    expect(_card(), card);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('the story comes up on the wide card when the focus stays', (
    t,
  ) async {
    await open(t);
    double seen() => t.widget<AnimatedOpacity>(_key('tv-first-about')).opacity;
    await settle(t, 20);
    expect(seen(), 0, reason: 'nothing was pressed yet');
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pump();
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(seen(), 0);
    await t.pump(const Duration(milliseconds: 300));
    await settle(t, 4);
    expect(seen(), 1);
    final first = t.widget<TvFirstRow>(_key('tv-home-first')).cards.first;
    expect(find.text(first.about!), findsOneWidget);
    await capture(t, 'dsn-065-home-about');
    await _press(t, LogicalKeyboardKey.arrowRight);
    expect(seen(), 0);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('the shelf under it is one «Down» away', (t) async {
    await open(t);
    await _press(t, LogicalKeyboardKey.arrowDown);
    await _press(t, LogicalKeyboardKey.arrowDown);
    await settle(t, 6);
    expect(_card(), isNull);
    await capture(t, 'dsn-065-home-next-shelf');
    // The page has turned: the name of the shelf is at the top.
    expect(
      t.getRect(find.text('Недавно добавленные')).top,
      inInclusiveRange(56, 80),
    );
    await _press(t, LogicalKeyboardKey.arrowUp);
    await settle(t, 6);
    expect(_card(), isNotNull);
    expect(t.getRect(_key('tv-home-first')).top, closeTo(0, 1));
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('a watched film moves to the front with the focus, a finished '
      'one leaves it to its neighbour', (t) async {
    final s = await open(t);
    await _press(t, LogicalKeyboardKey.arrowDown);
    List<TvFirstCard> cards() =>
        t.widget<TvFirstRow>(_key('tv-home-first')).cards;
    final started = [
      for (final c in cards())
        if (c.progress != null) c,
    ];
    final film = started[2], at = cards().indexOf(film);
    for (var i = 0; i < at; i++) {
      await _press(t, LogicalKeyboardKey.arrowRight);
    }
    expect(_card(), 'tv-first-${film.id}');
    final p = film.progress!;
    Future<void> watched(int position) async {
      await s.library.saveProgress(
        Progress(
          itemId: p.itemId,
          positionMs: position,
          durationMs: p.durationMs,
          updatedAt: DateTime(2031),
        ),
      );
      await settle(t, 10);
    }

    await watched(p.positionMs + 1000);
    expect(cards().first.id, film.id);
    expect(_card(), 'tv-first-${film.id}');
    expect(_text(t, 'tv-first-name'), film.title);
    expect(t.getRect(_key('tv-first-${film.id}')).left, closeTo(80, 1));

    await watched(p.durationMs);
    expect(cards().any((c) => c.id == film.id), isFalse);
    expect(_card(), 'tv-first-${cards().first.id}');
    expect(_text(t, 'tv-first-name'), cards().first.title);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  for (final when in ['before', 'with', 'after']) {
    testWidgets('BUG-685: the only episode is finished $when the way back: the '
        'focus is on what comes next', (t) async {
      final s = await open(t);
      await _press(t, LogicalKeyboardKey.arrowDown);
      List<TvFirstCard> cards() =>
          t.widget<TvFirstRow>(_key('tv-home-first')).cards;
      Future<void> finish(TvFirstCard c) => s.library.saveProgress(
        Progress(
          itemId: c.progress?.itemId ?? c.id.replaceFirst('next-', ''),
          positionMs: c.progress?.durationMs ?? 60000,
          durationMs: c.progress?.durationMs ?? 60000,
          updatedAt: DateTime(2031),
        ),
      );
      // One show is left, with an episode to come.
      final only = cards().firstWhere(
        (c) => c.progress?.itemId.startsWith('show-') ?? false,
      );
      for (var i = 0; i < 80; i++) {
        final other = cards()
            .where(
              (c) =>
                  c.id != only.id &&
                  (c.progress != null || c.id.startsWith('next-')),
            )
            .firstOrNull;
        if (other == null) break;
        await finish(other);
        await settle(t, 4);
      }
      while (_card() != 'tv-first-${only.id}') {
        await _press(t, LogicalKeyboardKey.arrowLeft);
      }
      // As the player is.
      final nav = Navigator.of(
        t.element(_key('tv-home-first')),
        rootNavigator: true,
      );
      unawaited(
        nav.push(
          MaterialPageRoute<void>(
            builder: (_) => const Focus(
              autofocus: true,
              debugLabel: 'the player',
              child: SizedBox(),
            ),
          ),
        ),
      );
      await settle(t, 20);
      if (when == 'before') {
        await finish(only);
        await settle(t, 10);
        expect(_focus.debugLabel, 'the player');
      }
      nav.pop();
      if (when == 'with') unawaited(finish(only));
      await settle(t, 2);
      if (when == 'after') await finish(only);
      await settle(t, 20);
      expect(cards().any((c) => c.id == only.id), isFalse);
      expect(_card(), 'tv-first-${cards().first.id}');
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }

  testWidgets('more was started than the row takes: the last card opens a wall '
      'with everything', (t) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    final films = [
      for (var i = 0; i < 34; i++)
        LibraryItem(
          id: 'm$i',
          kind: ItemKind.movie,
          title: 'Film $i',
          filePath: '/m$i.mkv',
          durationMs: 6000000,
        ),
    ];
    Progress at(int i, int ms) => Progress(
      itemId: 'm$i',
      positionMs: ms,
      durationMs: 6000000,
      updatedAt: demoNow.subtract(Duration(hours: i)),
    );
    final s = await demoServices(
      library: FakeLibrary.items(
        films,
        progress: [for (var i = 0; i < 34; i++) at(i, 1500000)],
      ),
    );
    await s.setLocale(const Locale('ru'));
    await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
    await settle(t, 20);
    await _press(t, LogicalKeyboardKey.arrowDown);
    final cards = t.widget<TvFirstRow>(_key('tv-home-first')).cards;
    final films12 = cards.where((c) => c.words == null).toList();
    final started = films12.where((c) => c.progress != null);
    expect(started, hasLength(tvFirstStarted));
    expect(cards.last.words, 'Все начатые · 34');
    for (var i = 1; i < cards.length; i++) {
      await _press(t, LogicalKeyboardKey.arrowRight);
    }
    expect(_card(), 'tv-first-all-started');
    await settle(t, 10);
    await capture(t, 'dsn-065-all-card');
    // The picture of a film stays behind it.
    expect(
      t.widget<TvLargePicture>(find.byType(TvLargePicture)).seed,
      cards[cards.length - 2].seed,
    );

    await _press(t, LogicalKeyboardKey.select);
    await settle(t, 20);
    expect(_text(t, 'tv-wall-title'), 'Все начатые · 34');
    expect(_text(t, 'tv-wall-name'), 'Film 0');
    expect(_focus.debugLabel, 'tv-wall-m0');
    await capture(t, 'dsn-065-all-started');
    // Down the wall and to the next column: always whole, with its words.
    for (final key in [
      LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.arrowDown,
    ]) {
      await _press(t, key);
      await settle(t, 12);
      final screen = Offset.zero & const Size(960, 540);
      final words = t.getRect(_key('tv-wall-name'));
      expect(screen.contains(words.bottomLeft), isTrue, reason: '$words');
      final card = _focus.rect;
      expect(card.top, greaterThanOrEqualTo(0));
    }
    final id = _focus.debugLabel!.replaceFirst('tv-wall-m', '');
    final film = int.parse(id);
    expect(film, greaterThan(12));
    expect(_text(t, 'tv-wall-name'), 'Film $film');

    // Watched to the end elsewhere: its neighbour has the focus.
    await s.library.saveProgress(at(film, 6000000));
    await settle(t, 12);
    expect(_focus.debugLabel, 'tv-wall-m${film + 1}');
    // BUG-685: in the player, which keeps the focus until it is left.
    final player = Navigator.of(_focus.context!, rootNavigator: true);
    unawaited(
      player.push(
        MaterialPageRoute<void>(
          builder: (_) => const Focus(
            autofocus: true,
            debugLabel: 'the player',
            child: SizedBox(),
          ),
        ),
      ),
    );
    await settle(t, 20);
    await s.library.saveProgress(at(film + 1, 6000000));
    await settle(t, 12);
    expect(_focus.debugLabel, 'the player');
    player.pop();
    await settle(t, 20);
    expect(_focus.debugLabel, 'tv-wall-m${film + 2}');
    for (var i = 0; i < 5; i++) {
      await _press(t, LogicalKeyboardKey.arrowUp);
      await settle(t, 12);
    }
    expect(_text(t, 'tv-wall-title'), 'Все начатые · 32');

    // «Back» is the same card of Home.
    await _press(t, LogicalKeyboardKey.escape);
    await settle(t, 12);
    expect(_card(), 'tv-first-all-started');
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('the shelf of films ends with «All» of the same shape', (
    t,
  ) async {
    final s = await open(t);
    final films = (await s.library.movies().first).length;
    final row = _key('home-row-movies');
    await t.scrollUntilVisible(
      row,
      400,
      scrollable: find
          .byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          )
          .first,
    );
    await settle(t, 6);
    final tile = find.descendant(of: row, matching: _key('row-see-all-tile'));
    await t.scrollUntilVisible(
      tile,
      400,
      scrollable: find
          .descendant(of: row, matching: find.byType(Scrollable))
          .first,
    );
    await settle(t, 6);
    expect(
      find.descendant(of: tile, matching: find.text('Все · $films')),
      findsOneWidget,
    );
    final size = t.getSize(tile);
    expect(size.width / size.height, closeTo(2 / 3, .01));
    await capture(t, 'dsn-065-all-of-shelf');

    // BUG-672: the section opens and stays, with the focus on its page.
    Focus.of(t.element(find.text('Все · $films'))).requestFocus();
    await settle(t, 4);
    await _press(t, LogicalKeyboardKey.enter);
    await settle(t, 40);
    final shell = t.state<AppShellState>(find.byType(AppShell));
    expect(shell.section, Section.movies);
    expect(shell.menuFocus.values.any((n) => n.hasFocus), isFalse);
    expect(_focus, isNot(isA<FocusScopeNode>()));
    await _press(t, LogicalKeyboardKey.escape);
    expect(shell.menuFocus[Section.movies]!.hasFocus, isTrue);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('the favourites: «All» opens a wall of films and shows; one '
      'that is no longer a favourite leaves it', (t) async {
    final s = await open(t);
    final lists = s.library as FakeLibrary;
    final films = await s.library.movies().first;
    final shows = await s.library.shows().first;
    for (final i in (await lists.favorites().first)) {
      await lists.setFavorite(i.id, false);
    }
    for (final i in [...films.take(8), shows.first]) {
      await lists.setFavorite(i.id, true);
    }
    // Not all of them are on Home.
    await lists.setFavoritePinned(films.first.id, false);
    await settle(t, 6);
    final row = _key('home-shelf-favorites');
    await t.scrollUntilVisible(
      row,
      400,
      scrollable: find
          .byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          )
          .first,
    );
    await t.ensureVisible(row);
    await settle(t, 6);
    final tile = find.descendant(of: row, matching: _key('row-see-all-tile'));
    await t.scrollUntilVisible(
      tile,
      400,
      scrollable: find
          .descendant(of: row, matching: find.byType(Scrollable))
          .first,
    );
    await settle(t, 6);
    expect(
      find.descendant(of: tile, matching: find.text('Все · 9')),
      findsOneWidget,
    );
    await t.tap(tile);
    await settle(t, 20);
    expect(_text(t, 'tv-wall-title'), 'Избранное · 9');
    await capture(t, 'dsn-065-favourites');
    final first = _focus.debugLabel!;
    await _press(t, LogicalKeyboardKey.arrowRight);
    final second = _focus.debugLabel!;
    expect(second, isNot(first));

    // Its page is open: the wall behind it does not take the focus.
    await _press(t, LogicalKeyboardKey.select);
    await settle(t, 20);
    final page = _focus;
    await lists.setFavorite(second.replaceFirst('tv-wall-', ''), false);
    await settle(t, 10);
    expect(_focus, same(page));
    await _press(t, LogicalKeyboardKey.escape);
    await settle(t, 20);
    expect(_text(t, 'tv-wall-title'), 'Избранное · 8');
    expect(_focus.debugLabel, startsWith('tv-wall-'));
    expect(_focus.debugLabel, isNot(second));
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('nothing started: who is live, each with a name', (t) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    final twitch = FakeTwitchBackend.demo(now: demoNow)..progress.clear();
    final s = await demoServices(
      twitch: twitch,
      library: FakeLibrary.items([
        const LibraryItem(
          id: 'm',
          kind: ItemKind.movie,
          title: 'Dune',
          filePath: '/m.mkv',
        ),
      ]),
    );
    await s.setShowTwitch(true);
    await seedDemoTwitchFavorites(s.twitch);
    await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
    await settle(t, 20);
    await _press(t, LogicalKeyboardKey.arrowDown);
    await settle(t, 6);
    await capture(t, 'dsn-065-home-live');
    final row = t.widget<TvFirstRow>(_key('tv-home-first'));
    expect(row.allWide, isTrue);
    expect(_card(), 'tv-first-live-pixelheron');
    expect(find.text(row.cards[1].title), findsOneWidget);
    expect(_text(t, 'tv-first-facts'), contains(' · '));
    // Not twice.
    expect(_key('home-live-shelf'), findsNothing);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  test('next episodes stand among what was started, by time', () {
    DateTime at(int h) => DateTime(2026, 12, 29, h);
    LibraryItem item(String id, ItemKind kind) =>
        LibraryItem(id: id, kind: kind, title: id, filePath: '/$id');
    ContinueEntry started(String id, int h, {String? show}) => ContinueEntry(
      kind: show == null ? ContinueKind.movie : ContinueKind.episode,
      id: id,
      title: id,
      item: item(id, show == null ? ItemKind.movie : ItemKind.episode),
      show: show == null ? null : item(show, ItemKind.show),
      progress: Progress(
        itemId: id,
        positionMs: 1,
        durationMs: 2,
        updatedAt: at(h),
      ),
    );
    UpNextEntry next(String show, int h) => UpNextEntry(
      episode: item('$show-e', ItemKind.episode),
      show: item(show, ItemKind.show),
      after: at(h),
    );
    List<String> ids(List<Object> all) => [
      for (final e in all)
        e is ContinueEntry ? e.id : 'next ${(e as UpNextEntry).show.id}',
    ];
    expect(
      ids(
        tvFirstEntries(
          [started('a', 9), started('b', 5, show: 'S')],
          [next('T', 7), next('S', 8)],
        ),
      ),
      ['a', 'next T', 'b'],
      reason: 'one card a show',
    );
    final many = tvFirstEntries(
      [for (var i = 0; i < 14; i++) started('m$i', 1)],
      [for (var i = 0; i < 9; i++) next('n$i', 10 + i)],
    );
    expect(ids(many).take(6), [
      for (var i = 8; i > 2; i--) 'next n$i',
    ], reason: 'the freshest six');
    expect(ids(many).skip(6), [
      for (var i = 0; i < tvFirstStarted; i++) 'm$i',
    ], reason: 'places of their own');
  });

  test('the row stands while a neighbour is whole, then goes', () {
    const plan = TvFirstPlan(Size(960, 540));
    expect(plan.rowHeight, 153);
    expect(plan.rowTop, 256);
    expect(plan.left(1), 290);
    var at = 0.0;
    final places = <double>[];
    for (var i = 0; i < 9; i++) {
      at = plan.scroll(i, 9, at, 40);
      places.add(plan.left(i) - at + 40);
    }
    expect(places.take(5), [40, 330, 452, 574, 696]);
    expect(places.skip(5).take(3).toSet(), {696});
    expect(places.last, 818);
  });
}

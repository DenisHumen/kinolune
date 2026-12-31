// SPDX-License-Identifier: MPL-2.0
//
// DSN-038 (the owner's note 8 of 2026-12-09): the buttons of a movie and a
// show page are one row — «Смотреть» / «Продолжить», round «В избранное»,
// «Просмотрено» and «•••» — and «•••» is the UI-063 glass menu with
// «Просмотр», «Серии», «Медиатека» and the red delete entries last. On a
// phone, a computer and a TV: every action the old two rows had is still
// there (a button of the row or an entry of the menu, with its old key),
// the round buttons toggle, the menu opens under its button (a glass sheet
// in the middle on a TV), the remote moves through it and focus comes back
// to «•••» when it closes. Goldens of the row and the open menu.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/flavor.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/detail_actions.dart';
import 'package:kinolune/screens/library_item_menu.dart' show playLibraryItem;
import 'package:kinolune/screens/media_delete_ui.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/screens/show_detail_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/theme/kinolune_theme.dart' show KColors;
import 'package:kinolune/trailers/trailer_controller.dart';
import 'package:kinolune/trailers/trailer_platform.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart'
    show PlayerEngineFactory, PlayerScreen, PlayerScreenState;
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';
import 'support/v0_library.dart';

final _now = DateTime(2026, 12, 9, 12);

final _movie = LibraryItem(
  id: 'm-alpha',
  kind: ItemKind.movie,
  title: 'Alpha Station',
  year: 1995,
  filePath: '/media/Movies/Alpha Station/Alpha Station.mkv',
  durationMs: 100 * 60000,
  addedAt: _now.subtract(const Duration(days: 9)),
);

final _show = LibraryItem(
  id: 's-cosmos',
  kind: ItemKind.show,
  title: 'Cosmos Bay',
  year: 2019,
  filePath: '/media/Shows/Cosmos Bay',
  addedAt: _now.subtract(const Duration(days: 30)),
);

LibraryItem _episode(int season, int n) => LibraryItem(
  id: 'e-cosmos-$season-$n',
  kind: ItemKind.episode,
  title: 'Episode $n',
  showId: _show.id,
  season: season,
  episode: n,
  filePath: '/media/Shows/Cosmos Bay/Season $season/S0${season}E0$n.mkv',
  durationMs: 40 * 60000,
  addedAt: _now.subtract(const Duration(days: 30)),
);

enum _Device {
  phone(FormFactor.phone, Size(390, 844), 2),
  desktop(FormFactor.desktop, Size(1280, 800), 1),
  tv(FormFactor.tv, Size(960, 540), 2);

  const _Device(this.ff, this.size, this.dpr);
  final FormFactor ff;
  final Size size;
  final double dpr;
}

/// A started movie and a started show of two seasons.
Future<(AppServices, FakeLibrary)> _services({bool kid = false}) async {
  final lib = FakeLibrary.items(
    [_movie, _show, _episode(1, 1), _episode(1, 2), _episode(2, 1)],
    progress: [
      Progress(
        itemId: _movie.id,
        positionMs: 20 * 60000,
        durationMs: 100 * 60000,
        updatedAt: _now.subtract(const Duration(hours: 3)),
      ),
      Progress(
        itemId: 'e-cosmos-1-2',
        positionMs: 10 * 60000,
        durationMs: 40 * 60000,
        updatedAt: _now.subtract(const Duration(hours: 2)),
      ),
    ],
  );
  final s = AppServices(
    library: lib,
    secureStore: MemorySecureStore(),
    playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    clock: () => _now,
    profileStore: kid
        ? FakeProfiles(
            profiles: const [
              LibraryProfile(id: 1, syncId: 'p-mia', name: 'Mia', isKid: true),
            ],
          )
        : null,
  );
  await s.init();
  s.locale.value = const Locale('en');
  return (s, lib);
}

Future<void> _open(
  WidgetTester t,
  AppServices s,
  _Device d,
  Widget page,
) async {
  setSurface(t, d.size, dpr: d.dpr);
  await t.pumpWidget(testApp(s, formFactor: d.ff, section: Section.movies));
  await settle(t, 8);
  final context = t.element(find.byType(AppShell));
  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
  await settle(t, 12);
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

Future<void> _openMore(WidgetTester t) async {
  final more = find.byKey(detailMoreKey);
  await showClear(t, more);
  await settle(t, 2);
  await t.tap(more);
  await settle(t, 8);
}

Finder _key(String k) => find.byKey(ValueKey(k));

/// The keys of the menu's entries, top to bottom.
List<String> _entries(WidgetTester t, List<String> keys) {
  final shown = [
    for (final k in keys)
      if (_key(k).evaluate().isNotEmpty) (k, t.getRect(_key(k)).top),
  ]..sort((a, b) => a.$2.compareTo(b.$2));
  return [for (final (k, _) in shown) k];
}

const _movieEntries = [
  'detail-start-over',
  'detail-fix-match',
  'detail-menu-watched',
  'detail-delete',
];

const _showEntries = [
  'show-start-over',
  'show-order',
  'detail-fix-match',
  'mark-menu-seasonWatched',
  'mark-menu-seasonUnwatched',
  'mark-menu-showWatched',
  'mark-menu-showUnwatched',
  'show-delete-season',
  'detail-delete',
];

void main() {
  setUpAll(loadAppFonts);
  final l = lookupAppLocalizations(const Locale('en'));

  for (final d in _Device.values) {
    testWidgets('${d.name}: the movie row and every action of «•••»', (
      t,
    ) async {
      final (s, _) = await _services();
      await _open(t, s, d, MovieDetailScreen(item: _movie));
      final row = find.byKey(const ValueKey('detail-actions'));
      for (final k in [detailPlayKey, detailFavoriteKey, detailWatchedKey]) {
        expect(
          find.descendant(of: row, matching: find.byKey(k)),
          findsOneWidget,
          reason: '$k',
        );
      }
      // «•••» is the last button of the row; nothing of the old second row.
      final more = t.getRect(find.byKey(detailMoreKey));
      final play = t.getRect(find.byKey(detailPlayKey));
      expect(
        more.top > play.bottom || more.left > play.left,
        isTrue,
        reason: 'play $play, more $more',
      );
      expect(find.text(l.commonFixMatch), findsNothing);
      expect(find.byKey(detailDeleteKey), findsNothing);

      await _openMore(t);
      expect(_entries(t, _movieEntries), _movieEntries);
      expect(find.text(l.detailMenuSectionWatch), findsOneWidget);
      expect(find.text(l.detailMenuSectionLibrary), findsOneWidget);
      // Delete is red and last.
      final delete = t.widget<Text>(
        find.descendant(
          of: find.byKey(detailDeleteKey),
          matching: find.text(l.libraryDeleteAction),
        ),
      );
      expect(delete.style?.color, KColors.statusProblem);
      if (d == _Device.tv) {
        // A glass sheet in the middle of the screen.
        final panel = t.getRect(find.byKey(detailFixMatchKey));
        expect(panel.center.dx, closeTo(d.size.width / 2, 40));
      } else {
        // A popover by its button: under it, or above it without room.
        final first = t.getRect(find.byKey(detailStartOverKey));
        final last = t.getRect(find.byKey(detailDeleteKey));
        expect(
          first.top > more.bottom || last.bottom < more.top,
          isTrue,
          reason: 'more $more, menu ${first.top}..${last.bottom}',
        );
      }
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(t, 8);
      expect(find.byKey(detailFixMatchKey), findsNothing);
      await _close(t);
    });

    testWidgets('${d.name}: the show row and every action of «•••»', (t) async {
      final (s, _) = await _services();
      await _open(t, s, d, ShowDetailScreen(show: _show, initialSeason: 1));
      expect(find.byKey(showPlayKey), findsOneWidget);
      expect(find.byKey(detailFavoriteKey), findsOneWidget);
      expect(find.byKey(detailWatchedKey), findsOneWidget);
      // The old «Ещё», order and delete buttons are gone from the row.
      expect(find.byKey(showOrderKey), findsNothing);
      expect(find.byKey(showSeasonDeleteKey), findsNothing);

      await _openMore(t);
      // Season 1 is started: it can be marked both ways; the show too.
      expect(_entries(t, _showEntries), _showEntries);
      expect(find.text(l.detailMenuSectionEpisodes), findsOneWidget);
      // The order entry says which order is on.
      expect(
        find.descendant(
          of: find.byKey(showOrderKey),
          matching: find.text(l.showOrderTmdb),
        ),
        findsOneWidget,
      );
      await t.tap(find.byKey(showOrderKey));
      await settle(t, 8);
      expect(find.byKey(const ValueKey('show-order-absolute')), findsOne);
      await t.tap(find.byKey(const ValueKey('show-order-absolute')));
      await settle(t, 8);
      // UI-072, DSN-053: one tab («Все серии») is no choice, it is left out.
      expect(find.text(l.showAllEpisodes), findsNothing);
      await _close(t);
    });
  }

  testWidgets('the round «Просмотрено» and «В избранное» of a movie', (
    t,
  ) async {
    final (s, lib) = await _services();
    await _open(t, s, _Device.desktop, MovieDetailScreen(item: _movie));
    bool selected(Key k) =>
        t.widget<DetailRoundButton>(find.byKey(k)).selected ?? false;
    expect(selected(detailWatchedKey), isFalse);
    await t.tap(find.byKey(detailWatchedKey));
    await settle(t, 6);
    expect((await lib.progress(_movie.id))?.watched, isTrue);
    expect(selected(detailWatchedKey), isTrue);
    await t.tap(find.byKey(detailWatchedKey));
    await settle(t, 6);
    expect((await lib.progress(_movie.id))?.watched ?? false, isFalse);
    expect(selected(detailWatchedKey), isFalse);

    expect(selected(detailFavoriteKey), isFalse);
    await t.tap(find.byKey(detailFavoriteKey));
    await settle(t, 6);
    expect(await lib.isFavorite(_movie.id), isTrue);
    expect(selected(detailFavoriteKey), isTrue);
    await _close(t);
  });

  testWidgets('phone: the main button takes the width, the rest is one '
      'row under it', (t) async {
    final (s, _) = await _services();
    for (final page in [
      MovieDetailScreen(item: _movie),
      ShowDetailScreen(show: _show, initialSeason: 1),
    ]) {
      await _open(t, s, _Device.phone, page);
      final row = t.getRect(find.byKey(const ValueKey('detail-actions')));
      final play = t.getRect(
        find.byKey(page is MovieDetailScreen ? detailPlayKey : showPlayKey),
      );
      expect(play.width, closeTo(row.width, 1), reason: 'play $play');
      final round = [
        for (final k in [detailFavoriteKey, detailWatchedKey, detailMoreKey])
          t.getRect(find.byKey(k)),
      ];
      for (final r in round) {
        expect(r.top, greaterThan(play.bottom), reason: '$r');
        expect(r.center.dy, closeTo(round.first.center.dy, 1), reason: '$r');
      }
      expect(round.last.right, lessThanOrEqualTo(row.right + .5));
      await _close(t);
    }
  });

  testWidgets('the movie\'s «Просмотрено» follows the library', (t) async {
    final (s, lib) = await _services();
    await _open(t, s, _Device.desktop, MovieDetailScreen(item: _movie));
    bool selected() =>
        t.widget<DetailRoundButton>(find.byKey(detailWatchedKey)).selected ??
        false;
    expect(selected(), isFalse);
    // Marked elsewhere (a card menu, the player's end, Trakt, sync).
    await lib.saveProgress(
      Progress(
        itemId: _movie.id,
        positionMs: 100 * 60000,
        durationMs: 100 * 60000,
        updatedAt: _now,
        watched: true,
      ),
    );
    await settle(t, 6);
    expect(selected(), isTrue);
    await _openMore(t);
    expect(
      find.descendant(
        of: find.byKey(detailMenuWatchedKey),
        matching: find.text(l.libraryMenuMarkUnwatched),
      ),
      findsOneWidget,
    );
    await _close(t);
  });

  testWidgets('TV, a library without watch marks: «Просмотрено» keeps the '
      'focus once the film is watched', (t) async {
    final (_, fake) = await _services();
    final s = AppServices(
      library: V0Library(fake),
      secureStore: MemorySecureStore(),
      playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
      clock: () => _now,
    );
    await s.init();
    s.locale.value = const Locale('en');
    await _open(t, s, _Device.tv, MovieDetailScreen(item: _movie));
    final watched = find.byKey(detailWatchedKey);
    bool focused() {
      final ctx = FocusManager.instance.primaryFocus?.context;
      if (ctx == null) return false;
      final target = watched.evaluate().single;
      if (ctx == target) return true;
      var found = false;
      ctx.visitAncestorElements((e) {
        found = e == target;
        return !found;
      });
      return found;
    }

    for (var i = 0; i < 8 && !focused(); i++) {
      await pressKey(t, LogicalKeyboardKey.arrowRight);
      await settle(t, 3);
    }
    expect(focused(), isTrue);
    await pressKey(t, LogicalKeyboardKey.select);
    await settle(t, 8);
    expect((await fake.progress(_movie.id))?.watched, isTrue);
    expect(watched, findsOneWidget);
    expect(t.widget<DetailRoundButton>(watched).selected, isTrue);
    expect(t.widget<DetailRoundButton>(watched).label, l.detailWatched);
    expect(focused(), isTrue);
    await _close(t);
  });

  testWidgets('the round «Просмотрено» of a show marks every episode', (
    t,
  ) async {
    final (s, lib) = await _services();
    await _open(t, s, _Device.desktop, ShowDetailScreen(show: _show));
    await t.tap(find.byKey(detailWatchedKey));
    await settle(t, 8);
    for (final id in ['e-cosmos-1-1', 'e-cosmos-1-2', 'e-cosmos-2-1']) {
      expect((await lib.progress(id))?.watched, isTrue, reason: id);
    }
    expect(
      t.widget<DetailRoundButton>(find.byKey(detailWatchedKey)).selected,
      isTrue,
    );
    await t.tap(find.byKey(detailFavoriteKey));
    await settle(t, 6);
    expect(await lib.isFavorite(_show.id), isTrue);
    await _close(t);
  });

  testWidgets('BUG-629: a show starts with an episode, not a special', (
    t,
  ) async {
    for (final (started, uri) in [(null, 'S01E01'), (2, 'S01E02')]) {
      final s = AppServices(
        library: FakeLibrary.items(
          [_show, _episode(0, 1), _episode(1, 1), _episode(1, 2)],
          progress: [
            if (started != null)
              Progress(
                itemId: 'e-cosmos-1-$started',
                positionMs: 10 * 60000,
                durationMs: 40 * 60000,
                updatedAt: _now,
              ),
          ],
        ),
        secureStore: MemorySecureStore(),
        playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
        clock: () => _now,
      );
      await s.init();
      await _open(t, s, _Device.phone, const SizedBox());
      final shell = find.byType(AppShell, skipOffstage: false);
      unawaited(playLibraryItem(t.element(shell), _show));
      await settle(t, 30);
      final player = t.state<PlayerScreenState>(find.byType(PlayerScreen));
      expect(player.request.uri, contains(uri));
      Navigator.of(t.element(find.byType(PlayerScreen))).pop();
      await settle(t);
      await _close(t);
    }
  });

  testWidgets('BUG-624: a kid cannot fix a match from «•••»', (t) async {
    final (s, _) = await _services(kid: true);
    expect(s.profileControl.restricted, isTrue);
    for (final page in [
      MovieDetailScreen(item: _movie),
      ShowDetailScreen(show: _show, initialSeason: 1),
    ]) {
      await _open(t, s, _Device.phone, page);
      await _openMore(t);
      expect(find.byKey(detailFixMatchKey), findsNothing);
      expect(find.byKey(detailDeleteKey), findsNothing);
      await _close(t);
    }
  });

  testWidgets('«Исправить распознавание» from «•••» opens its page', (t) async {
    final (s, _) = await _services();
    await _open(t, s, _Device.desktop, MovieDetailScreen(item: _movie));
    await _openMore(t);
    await t.tap(find.byKey(detailFixMatchKey));
    await settle(t, 10);
    expect(find.byKey(detailFixMatchKey), findsNothing);
    expect(find.text(l.commonFixMatch), findsWidgets);
    await _close(t);
  });

  testWidgets('a trailer player that cannot start: a message, «Back» works', (
    t,
  ) async {
    final (s, _) = await _services();
    const trailer = Trailer(
      source: TrailerSource.youtube,
      url: 'https://www.youtube.com/watch?v=abcdefghijk',
      videoKey: 'abcdefghijk',
      name: 'Trailer',
      language: 'en',
    );
    await _open(
      t,
      s,
      _Device.desktop,
      TrailerFullScreen(item: _movie, trailer: trailer, platform: _NoPlayer()),
    );
    expect(t.takeException(), isNull);
    expect(find.text(l.detailTrailerUnavailable), findsOneWidget);
    expect(find.byKey(const ValueKey('trailer-full-screen')), findsOneWidget);
  });

  testWidgets('a slow write probe: «Delete» is there from the start', (
    t,
  ) async {
    final (s, lib) = await _services();
    lib.deleteProbe = Completer<void>().future;
    await _open(t, s, _Device.desktop, MovieDetailScreen(item: _movie));
    await _openMore(t);
    expect(find.byKey(detailDeleteKey), findsOneWidget);
    await _close(t);
  });

  testWidgets('a read-only source: delete greyed out with the reason', (
    t,
  ) async {
    final (s, lib) = await _services();
    lib.readOnlyItems.addAll([_show.id, 'e-cosmos-1-1', 'e-cosmos-1-2']);
    await _open(t, s, _Device.desktop, ShowDetailScreen(show: _show));
    await _openMore(t);
    expect(find.byKey(detailDeleteKey), findsOneWidget);
    expect(find.byKey(showSeasonDeleteKey), findsOneWidget);
    expect(find.text(l.libraryDeleteReadOnlyNote), findsNWidgets(2));
    await t.tap(find.byKey(detailDeleteKey), warnIfMissed: false);
    await settle(t);
    expect(find.byKey(mediaDeletePermanentKey), findsNothing);
    expect(find.byKey(detailFixMatchKey), findsOneWidget);
    expect(find.byKey(showOrderKey), findsOneWidget);
    await _close(t);
  });

  testWidgets('TV: the remote reaches «•••», walks the menu, focus comes '
      'back', (t) async {
    final (s, _) = await _services();
    await _open(t, s, _Device.tv, MovieDetailScreen(item: _movie));
    bool on(Finder f) {
      final ctx = FocusManager.instance.primaryFocus?.context;
      if (ctx == null) return false;
      final targets = f.evaluate().toSet();
      if (targets.contains(ctx)) return true;
      var found = false;
      ctx.visitAncestorElements((e) {
        found = targets.contains(e);
        return !found;
      });
      return found;
    }

    expect(on(find.byKey(detailPlayKey)), isTrue);
    for (var i = 0; i < 8 && !on(find.byKey(detailMoreKey)); i++) {
      await pressKey(t, LogicalKeyboardKey.arrowRight);
      await settle(t, 3);
    }
    expect(on(find.byKey(detailMoreKey)), isTrue);
    await pressKey(t, LogicalKeyboardKey.select);
    await settle(t, 8);
    // The first entry has focus; Down walks to the red one.
    expect(on(find.byKey(detailStartOverKey)), isTrue);
    for (var i = 0; i < 6 && !on(find.byKey(detailDeleteKey)); i++) {
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      await settle(t, 3);
    }
    expect(on(find.byKey(detailDeleteKey)), isTrue);
    // «Назад» closes the sheet; focus is on «•••» again.
    await pressKey(t, LogicalKeyboardKey.escape);
    await settle(t, 8);
    expect(find.byKey(detailDeleteKey), findsNothing);
    expect(on(find.byKey(detailMoreKey)), isTrue);
    await _close(t);
  });

  // The full build has more actions (download, …): its own goldens.
  final flavorSuffix = AppFlavor.isFull ? '_full' : '';
  for (final d in _Device.values) {
    testWidgets('golden: the row and the open menu, ${d.name}', (t) async {
      resetImageCache();
      final (s, _) = await _services();
      await _open(t, s, d, ShowDetailScreen(show: _show, initialSeason: 1));
      // The art is decoded for real: loaded from scratch and on screen
      // before the shot, whatever ran before this test in the file.
      await loadImages(t);
      await expectLater(
        // The whole page: the row alone is a layer of its own, and the frame
        // of the focus would be cut at its edge.
        find.byKey(screenshotKey),
        matchesGoldenFile(
          'goldens/detail_actions_row_${d.name}$flavorSuffix.png',
        ),
      );
      await _openMore(t);
      await loadImages(t);
      await expectLater(
        find.byKey(screenshotKey),
        matchesGoldenFile(
          'goldens/detail_actions_menu_${d.name}$flavorSuffix.png',
        ),
      );
      await _close(t);
    });
  }
}

/// WKWebView on macOS before BUG-129: the call throws at once.
class _NoPlayer extends TrailerPlatform {
  @override
  TrailerSurface? surface(
    Trailer trailer, {
    required bool muted,
    required bool loop,
    required PlayerEngineFactory engines,
    String language = 'en',
  }) => throw UnimplementedError('opaque is not implemented on macOS');
}

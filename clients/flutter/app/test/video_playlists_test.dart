// SPDX-License-Identifier: MPL-2.0
//
// UI-083: video playlists have a row on Home and a page; the user's own one
// is renamed, deleted and ordered there, a server's one is only played; a
// playlist plays in its own order.

import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart' show AppShell;
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

final ru = lookupAppLocalizations(const Locale('ru'));

Finder _key(String k) => find.byKey(ValueKey(k));

void main() {
  setUpAll(loadAppFonts);

  late FakeLibrary lib;
  late VideoPlaylist list;
  late List<LibraryItem> videos;

  /// Home with a playlist of a movie, an episode and another movie.
  Future<void> openHome(WidgetTester t, FormFactor ff, Size size) async {
    setSurface(t, size);
    lib = FakeLibrary.demo();
    final movies = await lib.movies().first;
    final show = (await lib.shows().first).first;
    final episodes = await lib.episodes(show.id).first;
    videos = [movies[0], episodes[1], movies[1]];
    list = await lib.createPlaylist('Вечер');
    for (final v in videos) {
      await lib.addToPlaylist(list.id, v.id);
    }
    final s = AppServices(
      library: lib,
      secureStore: MemorySecureStore(),
      playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    );
    await s.init();
    s.locale.value = const Locale('ru');
    await t.pumpWidget(testApp(s, formFactor: ff));
    await settle(t, 8);
  }

  Future<void> openPage(WidgetTester t, FormFactor ff, Size size) async {
    await openHome(t, ff, size);
    final card = _key('video-playlist-${list.id}');
    await scrollHomeTo(t, card);
    await t.tap(card);
    await settle(t, 8);
    expect(_key('video-playlist-page'), findsOneWidget);
  }

  Future<List<String>> ids() async => [
    for (final i in await lib.playlistItems(list.id)) i.id,
  ];

  Future<void> menu(WidgetTester t, LibraryItem item) async {
    final row = _key('video-playlist-item-${item.id}');
    await t.ensureVisible(row);
    await settle(t, 2);
    await t.tap(row, buttons: kSecondaryButton);
    await settle(t, 6);
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  for (final (name, ff, size) in const [
    ('desktop', FormFactor.desktop, Size(1280, 800)),
    ('phone', FormFactor.phone, Size(390, 844)),
    ('tv', FormFactor.tv, Size(1920, 1080)),
  ]) {
    testWidgets('$name: the row on Home, the page, rename and delete', (
      t,
    ) async {
      await openPage(t, ff, size);
      for (final v in videos) {
        expect(_key('video-playlist-item-${v.id}'), findsOneWidget);
      }
      // A remote cannot drag.
      expect(
        _key('video-playlist-drag-${videos[0].id}'),
        ff == FormFactor.tv ? findsNothing : findsOneWidget,
      );

      await t.tap(_key('detail-more'));
      await settle(t, 8);
      await t.tap(_key('video-playlist-rename'));
      await settle(t, 6);
      await t.enterText(_key('playlist-name'), 'Выходные');
      await t.tap(_key('playlist-name-ok'));
      await settle(t, 8);
      expect(find.text('Выходные'), findsWidgets);

      await t.tap(_key('detail-more'));
      await settle(t, 8);
      await t.tap(_key('video-playlist-delete'));
      await settle(t, 8);
      expect(await lib.playlists(), isEmpty);
      expect(_key('video-playlist-page'), findsNothing);
      expect(_key('home-row-playlists'), findsNothing);

      if (ff == FormFactor.tv) {
        // BUG-687: a remote finds it in the quick menu.
        final page = t.element(find.byType(AppShell));
        final notices = Services.read(page).notices;
        await notices.open(notices.kept.single, page);
      } else {
        await t.tap(_key('snack-undo'));
      }
      await settle(t, 8);
      final back = (await lib.playlists()).single;
      expect(back.name, 'Выходные');
      expect(
        [for (final i in await lib.playlistItems(back.id)) i.id],
        [for (final v in videos) v.id],
      );
      await close(t);
    });
  }

  testWidgets('the menu knows that a video is watched (BUG-809)', (t) async {
    await openPage(t, FormFactor.desktop, const Size(1280, 1000));
    await lib.saveProgress(
      Progress(
        itemId: videos[0].id,
        positionMs: 1000,
        durationMs: 1000,
        updatedAt: DateTime(2027),
        watched: true,
      ),
    );
    await menu(t, videos[0]);
    expect(_key('item-menu-markUnwatched'), findsOneWidget);
    expect(_key('item-menu-markWatched'), findsNothing);
    await t.tapAt(const Offset(4, 4));
    await settle(t, 8);
    await close(t);
  });

  testWidgets('a video is moved and taken out from its menu', (t) async {
    await openPage(t, FormFactor.desktop, const Size(1280, 1000));
    final [a, b, c] = [for (final v in videos) v.id];

    await menu(t, videos[0]);
    expect(_key('item-menu-playlistUp'), findsNothing);
    await t.tap(_key('item-menu-playlistDown'));
    await settle(t, 8);
    expect(await ids(), [b, a, c]);

    await menu(t, videos[0]);
    await t.tap(_key('item-menu-playlistRemove'));
    await settle(t, 8);
    expect(await ids(), [b, c]);
    expect(_key('video-playlist-item-$a'), findsNothing);
    await t.tap(_key('snack-undo'));
    await settle(t, 8);
    expect(await ids(), [b, a, c]);
    await close(t);
  });

  testWidgets('the focus stays with the row that moves (BUG-688)', (t) async {
    await openPage(t, FormFactor.desktop, const Size(1280, 1000));
    final [a, b, c] = [for (final v in videos) v.id];
    bool on(String id) {
      final row = t.element(_key('video-playlist-item-$id'));
      var inside = false;
      FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
        inside = e == row;
        return !inside;
      });
      return inside;
    }

    Future<void> pick(String entry) async {
      await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
      await settle(t, 6);
      await t.tap(_key('item-menu-$entry'));
      await settle(t, 8);
    }

    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(t, 2);
    expect(on(a), isTrue);

    await pick('playlistDown');
    expect(await ids(), [b, a, c]);
    expect(on(a), isTrue);
    await pick('playlistDown');
    expect(await ids(), [b, c, a]);
    expect(on(a), isTrue);

    // Taken out at the end: the row before it.
    await pick('playlistRemove');
    expect(await ids(), [b, c]);
    expect(on(c), isTrue);
    await t.tap(_key('snack-undo'));
    await settle(t, 8);
    await close(t);
  });

  testWidgets('a row moved past the edge of a TV is in view (BUG-688)', (
    t,
  ) async {
    await openPage(t, FormFactor.tv, const Size(960, 540));
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(t, 20);
    for (var i = 0; i < 2; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
      await settle(t, 6);
      await t.tap(_key('item-menu-playlistDown'));
      await settle(t, 20);
    }
    expect((await ids()).last, videos.first.id);
    final row = t.getRect(_key('video-playlist-item-${videos.first.id}'));
    expect(row.bottom, lessThanOrEqualTo(540));
    expect(row.top, greaterThanOrEqualTo(0));
    await close(t);
  });

  testWidgets('dragged by the handle', (t) async {
    await openPage(t, FormFactor.desktop, const Size(1280, 1000));
    final [a, b, c] = [for (final v in videos) v.id];
    final from = t.getCenter(_key('video-playlist-drag-$a'));
    final to = t.getCenter(_key('video-playlist-drag-$c'));
    final g = await t.startGesture(from);
    await t.pump(const Duration(milliseconds: 100));
    for (var i = 1; i <= 10; i++) {
      await g.moveTo(Offset.lerp(from, to + const Offset(0, 20), i / 10)!);
      await t.pump(const Duration(milliseconds: 30));
    }
    await g.up();
    await settle(t, 8);
    expect(await ids(), [b, c, a]);
    await close(t);
  });

  testWidgets('plays in its own order, on from what is not watched', (t) async {
    await openPage(t, FormFactor.desktop, const Size(1280, 1000));
    // The first one is watched: the button goes on with the episode.
    await lib.saveProgress(
      Progress(
        itemId: videos[0].id,
        positionMs: 1000,
        durationMs: 1000,
        watched: true,
        updatedAt: DateTime(2026, 12, 24),
      ),
    );
    await lib.renamePlaylist(list.id, 'Вечер 2');
    await settle(t, 8);
    await t.tap(_key('video-playlist-play'));
    await settle(t, 10);
    final player = t.widget<PlayerScreen>(find.byType(PlayerScreen));
    expect(player.request.uri, videos[1].playbackUri);
    // Not the next episode of the show, and nothing after the last one.
    final next = await player.loadNext!();
    expect(next!.request.uri, videos[2].playbackUri);
    expect(next.loadNext, isNull);
    await close(t);
  });

  testWidgets('a playlist of a server is played, not edited', (t) async {
    await openHome(t, FormFactor.desktop, const Size(1280, 1000));
    lib.setPlaylistServer(list.id, 'Plex');
    await lib.renamePlaylist(list.id, 'Семейное');
    await settle(t, 8);
    final card = _key('video-playlist-${list.id}');
    await scrollHomeTo(t, card);
    await t.tap(card);
    await settle(t, 8);
    expect(_key('video-playlist-play'), findsOneWidget);
    expect(_key('video-playlist-rename'), findsNothing);
    expect(_key('detail-more'), findsNothing);
    expect(_key('video-playlist-delete'), findsNothing);
    expect(_key('video-playlist-drag-${videos[0].id}'), findsNothing);
    await menu(t, videos[0]);
    expect(_key('item-menu-details'), findsOneWidget);
    expect(_key('item-menu-playlistRemove'), findsNothing);
    await close(t);
  });

  testWidgets('an empty one says how to fill it', (t) async {
    await openPage(t, FormFactor.phone, const Size(390, 844));
    for (final v in videos) {
      await lib.removeFromPlaylist(list.id, v.id);
    }
    await settle(t, 8);
    expect(find.text(ru.libraryPlaylistNoVideosHint), findsOneWidget);
    expect(t.widget<KButton>(_key('video-playlist-play')).onPressed, isNull);
    await close(t);
  });
}

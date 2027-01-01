// SPDX-License-Identifier: MPL-2.0
//
// BUG-295: the user's own music playlist is renamed, deleted and loses a
// track on its page, the last two with «Отменить»; a server's playlist is
// not edited. Empty «Жанры» and «Композиторы» say why, and «Папки» leave
// out the path all of them share.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/detail_actions.dart';
import 'package:kinolune/screens/music/music_pages.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:kinolune/widgets/long_press_menu.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

final ru = lookupAppLocalizations(const Locale('ru'));

LibraryItem _track(int n, String title) => LibraryItem(
  id: 't$n',
  kind: ItemKind.track,
  title: title,
  artist: 'Neon Rivers',
  album: 'Album $n',
  durationMs: 200000,
  filePath: '/srv/media/Music/Disc $n/$title.flac',
  addedAt: DateTime(2026, 12, 24),
);

final _tracks = [
  _track(1, 'Coastline'),
  _track(2, 'Lights'),
  _track(3, 'Exit'),
];

Finder _key(String k) => find.byKey(ValueKey(k));

void main() {
  setUpAll(loadAppFonts);

  Future<void> section(WidgetTester t, String name) async {
    await t.ensureVisible(_key('music-section-$name'));
    await settle(t, 4);
    await t.tap(_key('music-section-$name'));
    await settle(t, 8);
  }

  Future<FakeLibrary> open(WidgetTester t, FormFactor ff, Size size) async {
    setSurface(t, size);
    final lib = FakeLibrary.items(_tracks);
    final own = await lib.createMusicPlaylist('Вечер');
    for (final i in _tracks) {
      await lib.addToMusicPlaylist(own.id, i.id);
    }
    lib.addServerMusicPlaylist('В дорогу', 'Navidrome', ['t1']);
    final s = AppServices(
      library: lib,
      secureStore: MemorySecureStore(),
      playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    );
    await s.init();
    s.locale.value = const Locale('ru');
    await t.pumpWidget(testApp(s, formFactor: ff, section: Section.music));
    await settle(t);
    await section(t, 'playlists');
    return lib;
  }

  Future<MusicPlaylist> own(FakeLibrary lib) async =>
      (await lib.musicPlaylists().first).firstWhere((p) => !p.fromServer);
  Future<List<String>> ids(FakeLibrary lib) async => [
    for (final i in await lib.musicPlaylistItems((await own(lib)).id)) i.id,
  ];

  for (final (name, ff, size) in const [
    ('desktop', FormFactor.desktop, Size(1280, 800)),
    ('phone', FormFactor.phone, Size(390, 844)),
    ('tv', FormFactor.tv, Size(1920, 1080)),
  ]) {
    testWidgets('rename and delete on $name', (t) async {
      final lib = await open(t, ff, size);
      await t.tap(_key('music-playlist-${(await own(lib)).id}'));
      await settle(t, 8);

      await t.tap(_key('detail-more'));
      await settle(t, 8);
      await t.tap(_key('music-playlist-rename'));
      await settle(t, 6);
      expect(find.text('Вечер'), findsWidgets);
      expect(find.text(ru.commonSave), findsOneWidget);
      await t.enterText(_key('playlist-name'), 'Ночь');
      await t.tap(_key('playlist-name-ok'));
      await settle(t, 8);
      expect((await own(lib)).name, 'Ночь');
      expect(
        find.descendant(
          of: find.byType(MusicPlaylistScreen),
          matching: find.text('Ночь'),
        ),
        findsOneWidget,
      );

      await t.tap(_key('detail-more'));
      await settle(t, 8);
      await t.tap(_key('music-playlist-delete'));
      await settle(t, 10);
      expect(find.byType(MusicPlaylistScreen), findsNothing);
      expect((await lib.musicPlaylists().first).single.fromServer, isTrue);
      expect(find.text(ru.musicPlaylistDeleted('Ночь')), findsOneWidget);
      if (ff == FormFactor.tv) {
        // BUG-687: a remote finds it in the quick menu.
        final page = t.element(find.byType(AppShell));
        final notices = Services.read(page).notices;
        await notices.open(notices.kept.single, page);
      } else {
        await t.tap(find.text(ru.commonUndo));
      }
      await settle(t, 10);
      expect((await own(lib)).name, 'Ночь');
      expect(await ids(lib), ['t1', 't2', 't3']);

      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }

  testWidgets('the menu of a playlist card (BUG-454)', (t) async {
    final lib = await open(t, FormFactor.phone, const Size(390, 844));
    Future<void> menu(String id) async {
      await t.longPress(_key('music-playlist-$id'));
      await settle(t, 10);
    }

    await menu((await own(lib)).id);
    expect(find.byType(MusicPlaylistScreen), findsNothing);
    // The whole menu is on the screen, the last entry too.
    expect(
      t.getBottomLeft(_key('playlist-menu-delete')).dy,
      lessThanOrEqualTo(844),
    );
    await t.tap(_key('playlist-menu-rename'));
    await settle(t, 8);
    await t.enterText(_key('playlist-name'), 'Ночь');
    await t.tap(_key('playlist-name-ok'));
    await settle(t, 8);
    expect((await own(lib)).name, 'Ночь');

    await menu((await own(lib)).id);
    await t.tap(_key('playlist-menu-delete'));
    await settle(t, 10);
    expect((await lib.musicPlaylists().first).single.fromServer, isTrue);
    await t.tap(find.text(ru.commonUndo));
    await settle(t, 10);
    expect(await ids(lib), ['t1', 't2', 't3']);

    // A server's playlist is changed on the server.
    await menu(
      (await lib.musicPlaylists().first).firstWhere((p) => p.fromServer).id,
    );
    expect(_key('playlist-menu-play'), findsOneWidget);
    expect(_key('playlist-menu-rename'), findsNothing);
    expect(_key('playlist-menu-delete'), findsNothing);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('a track leaves the playlist and comes back in place', (t) async {
    final lib = await open(t, FormFactor.desktop, const Size(1280, 800));
    await t.tap(_key('music-playlist-${(await own(lib)).id}'));
    await settle(t, 8);
    await t.longPress(_key('track-t1'));
    await settle(t, 8);
    await t.tap(_key('track-menu-remove'));
    await settle(t, 10);
    expect(await ids(lib), ['t2', 't3']);
    expect(_key('track-t1'), findsNothing);
    expect(find.text(ru.musicPlaylistTrackRemoved('Coastline')), findsOne);
    await t.tap(find.text(ru.commonUndo));
    await settle(t, 10);
    expect(await ids(lib), ['t1', 't2', 't3']);
    expect(
      t.getTopLeft(_key('track-t1')).dy,
      lessThan(t.getTopLeft(_key('track-t2')).dy),
    );
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('a playlist of a server is not edited', (t) async {
    final lib = await open(t, FormFactor.desktop, const Size(1280, 800));
    final server = (await lib.musicPlaylists().first).firstWhere(
      (p) => p.fromServer,
    );
    await t.tap(_key('music-playlist-${server.id}'));
    await settle(t, 8);
    await t.tap(_key('detail-more'));
    await settle(t, 8);
    expect(_key('music-playlist-export'), findsOneWidget);
    expect(_key('music-playlist-rename'), findsNothing);
    expect(_key('music-playlist-delete'), findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 8);
    await t.longPress(_key('track-t1'));
    await settle(t, 8);
    expect(_key('track-menu-playlist'), findsOneWidget);
    expect(_key('track-menu-remove'), findsNothing);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('an empty playlist says so, its buttons are off', (t) async {
    final lib = await open(t, FormFactor.desktop, const Size(1280, 800));
    final empty = await lib.createMusicPlaylist('Пусто');
    await settle(t, 6);
    await t.tap(_key('music-playlist-${empty.id}'));
    await settle(t, 8);
    expect(find.text(ru.musicPlaylistEmptyHint), findsOneWidget);
    final play = _key('music-play');
    expect(t.widget<KButton>(play).onPressed, isNull);
    final text = t.widget<Text>(
      find.descendant(of: play, matching: find.text(ru.musicPlay)),
    );
    expect(text.style!.color!.a, lessThan(.6), reason: 'it is dimmed');
    expect(
      t.widget<DetailRoundButton>(_key('music-shuffle')).onPressed,
      isNull,
    );
    await t.tap(_key('detail-more'));
    await settle(t, 8);
    expect(
      t.widget<LongPressMenuEntry>(_key('music-playlist-export')).enabled,
      isFalse,
      reason: 'nothing to export',
    );
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('empty sections say why, folders are short', (t) async {
    await open(t, FormFactor.desktop, const Size(1280, 800));
    await section(t, 'composers');
    expect(find.text(ru.musicComposersEmpty), findsOneWidget);
    await section(t, 'genres');
    expect(find.text(ru.musicGenresEmpty), findsOneWidget);
    await section(t, 'folders');
    expect(find.text('Disc 1'), findsOneWidget);
    expect(find.textContaining('/srv/media'), findsNothing);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });
}

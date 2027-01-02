// SPDX-License-Identifier: MPL-2.0
//
// BUG-831: every section of the TV mode and the pages behind them, walked
// with the arrows: no lost focus, nothing off the screen, nothing in sight
// that cannot be reached. The settings, forms, dialogs and the pages of a
// film and a show are in tv_focus_screens_test.dart.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_personal_media.dart';
import 'package:kinolune/features/music/music_queue_store.dart'
    show musicRequest;
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/integration/player.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/audiobooks/book_player_screen.dart';
import 'package:kinolune/screens/downloads_screen.dart';
import 'package:kinolune/screens/file_browser_screen.dart';
import 'package:kinolune/screens/music/music_pages.dart';
import 'package:kinolune/screens/search_start.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/source_browser.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';
import 'support/tv_walk.dart';

void main() {
  setUpAll(loadAppFonts);

  Future<AppServices> open(WidgetTester t, Section section) async {
    setSurface(t, tvWalkSize, dpr: 2);
    final s = await demoServices(personal: FakePersonalMedia.demo());
    await s.setLocale(const Locale('en'));
    await s.setShowTwitch(true);
    await t.pumpWidget(testApp(s, formFactor: FormFactor.tv, section: section));
    await settle(t, 12);
    // From the menu into the page.
    for (var i = 0; i < 2; i++) {
      final on = FocusManager.instance.primaryFocus;
      if (on != null &&
          on is! FocusScopeNode &&
          !(on.debugLabel?.startsWith('menu-') ?? false)) {
        break;
      }
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      await settle(t, 4);
    }
    return s;
  }

  Future<void> done(WidgetTester t, AppServices s) async {
    s.music.pause();
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  for (final section in [
    Section.home,
    Section.movies,
    Section.shows,
    Section.twitch,
    Section.music,
    Section.audiobooks,
    Section.personal,
    Section.search,
  ]) {
    testWidgets('the section ${section.name}', (t) async {
      final s = await open(t, section);
      await expectNoTraps(
        t,
        section.name,
        menu: 'menu-${section.name}',
        most: 70,
      );
      await done(t, s);
    });
  }

  Future<MusicIndex> music(AppServices s) async => MusicIndex([
    for (final t in await s.library.tracks().first) MusicTrack.fromItem(t),
  ]);

  final pages = <(String, Future<Widget> Function(AppServices))>[
    ('a person', (_) async => const PersonScreen(name: 'Yui Hoshino')),
    ('downloads', (_) async => const DownloadsScreen()),
    (
      'an album',
      (s) async {
        final index = await music(s);
        return AlbumScreen(index: index, album: index.albums.first);
      },
    ),
    (
      'an artist',
      (s) async {
        final index = await music(s);
        return ArtistScreen(index: index, artist: index.artists.first);
      },
    ),
    ('files', (s) async => FileBrowserScreen(source: s.managedSources.first)),
  ];
  for (final (name, page) in pages) {
    testWidgets('the page: $name', (t) async {
      final s = await open(t, Section.movies);
      final shell = t.state<AppShellState>(find.byType(AppShell));
      final widget = await page(s);
      shell
          .navigatorOf(shell.section)!
          .push(MaterialPageRoute<void>(builder: (_) => widget))
          .ignore();
      await settle(t, 14);
      await expectNoTraps(t, name, menu: 'menu-movies', most: 70);
      expect(
        await backLeaves(t, topRoute(), gamepad: false),
        isTrue,
        reason: 'Back stays on $name',
      );
      await done(t, s);
    });
  }

  Future<AppServices> books(WidgetTester t) async {
    setSurface(t, tvWalkSize, dpr: 2);
    final library = FakeLibrary.demo(scanStepDelay: Duration.zero);
    library.audiobookList.value = [for (var i = 0; i < 9; i++) _book(i)];
    final s = await demoServices(library: library);
    await s.setLocale(const Locale('en'));
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.tv, section: Section.audiobooks),
    );
    await settle(t, 12);
    for (var i = 0; i < 2; i++) {
      final on = FocusManager.instance.primaryFocus;
      if (on != null &&
          on is! FocusScopeNode &&
          !(on.debugLabel?.startsWith('menu-') ?? false)) {
        break;
      }
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      await settle(t, 4);
    }
    return s;
  }

  testWidgets('the books, a book and its player', (t) async {
    final s = await books(t);
    await expectNoTraps(t, 'books', menu: 'menu-music', most: 70);
    final card = find.byKey(const ValueKey('audiobook-card-0')).first;
    await t.ensureVisible(card);
    await settle(t, 4);
    await t.tap(card);
    await settle(t, 14);
    await expectNoTraps(t, 'a book', menu: 'menu-music', most: 70);
    await t.tap(find.byKey(const ValueKey('audiobook-listen')));
    await settle(t, 8);
    if (find.byType(BookPlayerScreen).evaluate().isEmpty) {
      openBookPlayer(t.element(find.byKey(const ValueKey('audiobook-listen'))));
    }
    await settle(t, 14);
    expect(find.byType(BookPlayerScreen), findsOneWidget);
    await expectNoTraps(t, 'the player of books', most: 70);
    await done(t, s);
  });

  for (final queue in [false, true]) {
    testWidgets('the player of music${queue ? ' with its queue' : ''}', (
      t,
    ) async {
      final s = await open(t, Section.music);
      final tracks = await libraryMusic(s.library).musicTracks().first;
      await s.music.play([for (final x in tracks.take(5)) musicRequest(x)]);
      await settle(t, 6);
      await t.tap(find.byKey(const ValueKey('nav-tv-playing')));
      await settle(t, 20);
      if (queue) {
        await t.tap(find.byKey(const ValueKey('np-show-queue')));
        await settle(t, 20);
      }
      await expectNoTraps(t, 'the player of music', most: 70);
      await done(t, s);
    });
  }

  testWidgets('«Back» out of a folder is on that folder, however far', (
    t,
  ) async {
    final s = await open(t, Section.movies);
    final shell = t.state<AppShellState>(find.byType(AppShell));
    shell
        .navigatorOf(shell.section)!
        .push(
          MaterialPageRoute<void>(
            builder: (_) => FileBrowserScreen(
              source: s.managedSources.first,
              browser: _ManyFolders(),
            ),
          ),
        )
        .ignore();
    await settle(t, 14);
    String? row() {
      String? key;
      FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
        if (e.widget.key case final ValueKey<String> k
            when k.value.startsWith('browser-entry-')) {
          key = k.value;
        }
        return key == null;
      });
      return key;
    }

    expect(row(), 'browser-entry-f000');
    for (var i = 0; i < 120; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pump(const Duration(milliseconds: 60));
    }
    await settle(t, 4);
    expect(row(), 'browser-entry-f120');
    await pressKey(t, LogicalKeyboardKey.select);
    await settle(t, 10);
    expect(row(), 'browser-entry-f120/g0');
    await pressKey(t, LogicalKeyboardKey.escape);
    await settle(t, 14);
    expect(row(), 'browser-entry-f120');
    final rect = FocusManager.instance.primaryFocus!.rect;
    expect((Offset.zero & tvWalkSize).contains(rect.center), isTrue);
    await done(t, s);
  });

  testWidgets('a folder is read from its top, «Back» is where one was', (
    t,
  ) async {
    setSurface(t, const Size(1280, 800));
    final s = await demoServices();
    await t.pumpWidget(testApp(s, section: Section.movies));
    await settle(t, 6);
    final shell = t.state<AppShellState>(find.byType(AppShell));
    shell
        .navigatorOf(shell.section)!
        .push(
          MaterialPageRoute<void>(
            builder: (_) => FileBrowserScreen(
              source: s.managedSources.first,
              browser: _ManyFolders(inside: 300),
            ),
          ),
        )
        .ignore();
    await settle(t, 14);
    ScrollPosition page() => t
        .state<ScrollableState>(
          find
              .ancestor(
                of: find
                    .byWidgetPredicate(
                      (w) => '${w.key}'.contains('browser-entry-'),
                    )
                    .first,
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;
    page().jumpTo(4000);
    await settle(t, 4);
    await t.tap(
      find
          .byWidgetPredicate((w) => '${w.key}'.contains('browser-entry-'))
          .hitTestable()
          .first,
    );
    await settle(t, 10);
    expect(page().pixels, 0);
    expect(find.text('g0').hitTestable(), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.backspace);
    await settle(t, 10);
    expect(page().pixels, 4000);
    await done(t, s);
  });
}

const _min = 60 * 1000;

Audiobook _book(int i) => Audiobook(
  key: 'file:book$i',
  title: 'Book $i',
  author: 'Author $i',
  narrator: 'Narrator $i',
  sourceId: 1,
  relPath: 'Books/Book $i.m4b',
  durationMs: 200 * _min,
  parts: [
    LibraryItem(
      id: 'part$i',
      kind: ItemKind.track,
      title: 'Book $i',
      filePath: '/media/Books/Book $i.m4b',
      durationMs: 200 * _min,
    ),
  ],
  chapters: [
    for (var n = 0; n < 20; n++)
      BookChapter(
        title: 'Chapter ${n + 1}',
        part: 0,
        startMs: n * 10 * _min,
        bookStartMs: n * 10 * _min,
        durationMs: 10 * _min,
      ),
  ],
);

class _ManyFolders implements SourceBrowser {
  _ManyFolders({this.inside = 2});

  final int inside;

  @override
  Future<BrowseListing> list(ManagedSource source, String dir) async =>
      BrowseListing([
        for (var i = 0; i < (dir.isEmpty ? 300 : inside); i++)
          if (dir.isEmpty ? 'f${'$i'.padLeft(3, '0')}' : 'g$i' case final name)
            BrowseEntry(
              name: name,
              relPath: dir.isEmpty ? name : '$dir/$name',
              isFolder: true,
            ),
      ]);

  @override
  Future<BrowseEntry?> fileEntry(ManagedSource source, String relPath) async =>
      null;

  @override
  String? fileUri(ManagedSource source, String relPath) => null;
}

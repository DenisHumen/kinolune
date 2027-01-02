// SPDX-License-Identifier: MPL-2.0
//
// MUS-018: the «Аудиокниги» section is in the navigation only while the
// library has books; a book page with chapters; «Продолжить с …» from the
// saved place; the player with ±30 s, speed and the sleep timer; the
// place saved through the library; music and a book never play at once.
// With KINOLUNE_SCREENSHOTS_DIR set the frames are written (in Russian):
//   KINOLUNE_SCREENSHOTS_DIR=$PWD/../../../docs/screenshots/progress/mus-018 \
//     flutter test test/audiobooks_test.dart

import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/cast/cast_controller.dart';
import 'package:kinolune/cast/cast_plan.dart';
import 'package:kinolune/cast/cast_platform.dart';
import 'package:kinolune/cast/cast_play.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/integration/player.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/audiobooks/book_player_screen.dart'
    show openBookPlayer;
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/theme/kinolune_theme.dart' show KColors;
import 'package:kinolune/widgets/artwork.dart' show kDemoArtScheme;
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/fake_cast.dart';
import 'support/test_app.dart';

final ru = lookupAppLocalizations(const Locale('ru'));

Finder _key(String k) => find.byKey(ValueKey(k));

Future<void> _tapKey(WidgetTester t, String key) async {
  final f = _key(key).first;
  await t.ensureVisible(f);
  await t.pump();
  await t.tap(f);
  await settle(t, 6);
}

const _min = 60 * 1000;

LibraryItem _part(String id, String path, int minutes, String title) =>
    LibraryItem(
      id: id,
      kind: ItemKind.track,
      title: title,
      posterUrl: '${kDemoArtScheme}album',
      filePath: path,
      durationMs: minutes * _min,
    );

/// A folder of three parts by invented authors.
Audiobook _lighthouse({BookProgress? progress}) => Audiobook(
  key: 'file:aaaa',
  title: 'Дом у маяка',
  author: 'Анна Северова',
  narrator: 'Илья Громов',
  series: 'Северные истории',
  seriesNumber: 2,
  sourceId: 1,
  relPath: 'Аудиокниги/Анна Северова - Дом у маяка',
  coverUri: '${kDemoArtScheme}album',
  durationMs: 120 * _min,
  parts: [
    for (var n = 1; n <= 3; n++)
      _part('t$n', '/media/Аудиокниги/Дом у маяка/0$n.mp3', 40, 'Часть $n'),
  ],
  chapters: [
    for (var n = 0; n < 3; n++)
      BookChapter(
        title: 'Часть ${n + 1}',
        part: n,
        startMs: 0,
        bookStartMs: n * 40 * _min,
        durationMs: 40 * _min,
      ),
  ],
  progress: progress,
);

/// An m4b with chapters.
Audiobook _clockmaker() => Audiobook(
  key: 'file:bbbb',
  title: 'Часовщик',
  author: 'Пётр Ланской',
  sourceId: 1,
  relPath: 'Аудиокниги/Часовщик.m4b',
  coverUri: '${kDemoArtScheme}album2',
  durationMs: 90 * _min,
  parts: [_part('t9', '/media/Аудиокниги/Часовщик.m4b', 90, 'Часовщик')],
  chapters: [
    for (final (i, title) in ['Пролог', 'Мастерская', 'Буря', 'Эпилог'].indexed)
      BookChapter(
        title: title,
        part: 0,
        startMs: i * 20 * _min,
        bookStartMs: i * 20 * _min,
        durationMs: i == 3 ? 30 * _min : 20 * _min,
      ),
  ],
);

/// At the start of the second part.
final _started = BookProgress(
  positionMs: 40 * _min,
  durationMs: 120 * _min,
  updatedAt: DateTime(2026, 11, 14, 19),
);

Future<(AppServices, FakeLibrary, List<FakePlayerEngine>)> _open(
  WidgetTester t, {
  Size size = const Size(1280, 800),
  FormFactor formFactor = FormFactor.desktop,
  Section section = Section.home,
  double dpr = 1,
  List<Audiobook>? books,
}) async {
  setSurface(t, size, dpr: dpr);
  final engines = <FakePlayerEngine>[];
  final library = FakeLibrary.demo(scanStepDelay: Duration.zero);
  library.audiobookList.value =
      books ?? [_lighthouse(progress: _started), _clockmaker()];
  final s = await demoServices(
    library: library,
    engineFactory: ({bool video = true}) {
      final e = FakePlayerEngine(loadedDuration: const Duration(minutes: 40));
      engines.add(e);
      return e;
    },
  );
  s.locale.value = const Locale('ru');
  await t.pumpWidget(testApp(s, formFactor: formFactor, section: section));
  await settle(t);
  return (s, library, engines);
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

/// Every film starts on the TV at once: no relay and no sockets.
class _CastStarts extends CastController {
  _CastStarts() : super(platform: FakeCastPlatform(), techs: const []);

  @override
  Future<CastResult> cast(
    CastRequest request,
    CastDevice device, {
    Rect? anchor,
    bool force = false,
  }) async => const CastResult(CastOutcome.started);
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('no books: no section', (t) async {
    final (s, _, _) = await _open(t, books: const []);
    expect(find.text(ru.navAudiobooks), findsNothing);
    expect(s.audiobooks.shown.value, isFalse);
    await _close(t);
  });

  for (final (name, ff, size, dpr) in <(String, FormFactor, Size, double)>[
    ('desktop', FormFactor.desktop, const Size(1280, 800), 1),
    ('phone', FormFactor.phone, const Size(390, 844), 2),
  ]) {
    testWidgets('books have their own section on $name', (t) async {
      await _open(t, size: size, formFactor: ff, dpr: dpr);
      expect(find.text(ru.navAudiobooks), findsWidgets);
      await t.tap(find.text(ru.navAudiobooks).last);
      await settle(t, 8);
      expect(_key('audiobooks-screen'), findsOneWidget);
      // Started first, then all books.
      // The book listened to last stands large on top (DSN-054); with one
      // started there is no row of the others.
      expect(_key('audiobooks-hero'), findsOneWidget);
      expect(find.text(ru.audiobookContinue), findsOneWidget);
      expect(_key('audiobooks-continue'), findsNothing);
      expect(find.text('Дом у маяка'), findsWidgets);
      expect(find.text('Часовщик'), findsOneWidget);
      expect(
        find.text(ru.audiobookLeft(ru.formatHoursMinutes(1, 20))),
        findsWidgets,
      );
      await capture(t, '01-audiobooks-$name');

      // The book page: chapters, narrator, series, «Продолжить с 40:00».
      await _tapKey(t, 'audiobook-card-0');
      expect(find.text(ru.audiobookContinueFrom('40:00')), findsOneWidget);
      expect(
        find.textContaining(ru.audiobookNarrator('Илья Громов')),
        findsOneWidget,
      );
      expect(
        find.textContaining(ru.audiobookSeriesNumber('Северные истории', '2')),
        findsOneWidget,
      );
      expect(_key('audiobook-chapter-2'), findsOneWidget);
      await capture(t, '02-audiobook-page-$name');
      await _close(t);
    });

    testWidgets('the player on $name: resume, ±30 s, speed, sleep timer', (
      t,
    ) async {
      final (s, library, engines) = await _open(
        t,
        size: size,
        formFactor: ff,
        dpr: dpr,
        section: Section.audiobooks,
      );
      await settle(t, 4);
      await _tapKey(t, 'audiobook-card-0');
      await _tapKey(t, 'audiobook-listen');
      expect(_key('book-player'), findsOneWidget);
      final e = engines.lastWhere((e) => e.uris.length == 3);
      // Resumes at 40:00 = the start of the second part.
      expect(e.calls.first, 'open:3:1:0:true');
      final player = s.audiobooks.player;
      expect(player.position, const Duration(minutes: 40));
      expect(find.text('Часть 2'), findsWidgets);

      await _tapKey(t, 'book-forward30');
      expect(player.position, const Duration(minutes: 40, seconds: 30));
      await _tapKey(t, 'book-back30');
      await _tapKey(t, 'book-back30');
      expect(player.position, const Duration(minutes: 39, seconds: 30));
      // Back over the part boundary: the first part again.
      expect(e.state.value.playlistIndex, 0);

      await _tapKey(t, 'book-speed');
      await _tapKey(t, 'book-speed-1.5');
      expect(player.speed, 1.5);
      expect(e.state.value.rate, 1.5);
      expect(find.text('1,5×'), findsOneWidget);

      await _tapKey(t, 'book-sleep');
      await _tapKey(t, 'book-sleep-end-of-chapter');
      expect(player.sleepTimer, const SleepTimer.endOfChapter());
      expect(find.text(ru.audiobookSleepEndOfChapter), findsOneWidget);
      await capture(t, '03-book-player-$name');

      // «Часть 1» ends at 40:00: the timer pauses there.
      e.advance(const Duration(seconds: 31));
      await settle(t, 2);
      expect(player.playing, isFalse);
      expect(player.position, const Duration(minutes: 40));
      // The place went to the library.
      expect(library.bookPlaces['file:aaaa']?.positionMs, 40 * _min);

      // The chapter list jumps.
      await _tapKey(t, 'book-chapters');
      await _tapKey(t, 'book-chapter-2');
      expect(player.position, const Duration(minutes: 80));
      expect(library.bookPlaces['file:aaaa']?.positionMs, 80 * _min);

      // Closed: the mini bar of the book.
      await t.tap(find.byTooltip(ru.audiobookClose));
      await settle(t, 6);
      expect(_key('book-mini-bar'), findsOneWidget);
      await capture(t, '04-book-mini-bar-$name');
      await _close(t);
    });
  }

  testWidgets('half open, the player keeps off the fold (UI-080)', (t) async {
    void fold(Size size, Rect strip, {double side = 0}) {
      setSurface(t, size);
      t.view.padding = FakeViewPadding(top: 24, left: side, bottom: 20);
      t.view.displayFeatures = [
        DisplayFeature(
          bounds: strip,
          type: DisplayFeatureType.fold,
          state: DisplayFeatureState.postureHalfOpened,
        ),
      ];
    }

    await _open(
      t,
      size: const Size(669, 951),
      formFactor: FormFactor.phone,
      section: Section.audiobooks,
    );
    await settle(t, 4);
    await _tapKey(t, 'audiobook-card-0');
    await _tapKey(t, 'audiobook-listen');

    fold(const Size(669, 951), const Rect.fromLTRB(0, 455, 669, 495));
    await settle(t, 2);
    expect(t.getRect(_key('book-title')).top, greaterThanOrEqualTo(495));

    final cover = find.descendant(
      of: _key('book-player'),
      matching: find.byType(AspectRatio),
    );
    for (final side in [0.0, 59.0]) {
      fold(
        const Size(951, 669),
        const Rect.fromLTRB(455, 0, 495, 669),
        side: side,
      );
      await settle(t, 2);
      expect(t.getRect(cover.first).right, lessThanOrEqualTo(455));
      expect(t.getRect(_key('book-title')).left, greaterThanOrEqualTo(495));
    }
    await _close(t);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('a book and music never play at once', (t) async {
    final (s, _, _) = await _open(t, section: Section.audiobooks);
    final book = s.audiobooks.books.last;
    await s.audiobooks.play(book);
    await settle(t, 2);
    expect(s.audiobooks.player.playing, isTrue);
    final tracks = await libraryMusic(s.library).musicTracks().first;
    await s.music.play([
      PlayRequest(uri: tracks.first.item.playbackUri, title: 'x'),
    ]);
    await settle(t, 2);
    expect(s.music.playing, isTrue);
    expect(s.audiobooks.player.playing, isFalse);
    s.audiobooks.player.play();
    await settle(t, 2);
    expect(s.music.playing, isFalse);
    await _close(t);
  });

  // BUG-730: on an iPhone the book would be heard on the TV over the film.
  testWidgets('a film over AirPlay pauses the book', (t) async {
    final (s, _, _) = await _open(t, section: Section.audiobooks);
    await s.audiobooks.play(s.audiobooks.books.last);
    await settle(t, 2);
    expect(s.audiobooks.player.playing, isTrue);
    final c = _CastStarts();
    addTearDown(c.dispose);
    bool? started;
    castItem(
      t.element(find.byType(AppShell)),
      const LibraryItem(
        id: 'm1',
        kind: ItemKind.movie,
        title: 'Фильм',
        filePath: '/media/film.mp4',
      ),
      const CastDevice(id: 'airplay', name: '', tech: CastTech.airPlay),
      controller: c,
    ).then((v) => started = v).ignore();
    await settle(t, 4);
    expect(started, isTrue);
    expect(s.audiobooks.player.playing, isFalse);
    await _close(t);
  });

  testWidgets('TV: the remote starts at the speed that is set', (t) async {
    final (s, _, _) = await _open(
      t,
      size: const Size(960, 540),
      formFactor: FormFactor.tv,
      section: Section.audiobooks,
      dpr: 2,
    );
    await s.audiobooks.setSpeed(1.3);
    await s.audiobooks.play(s.audiobooks.books.last);
    await settle(t, 4);
    openBookPlayer(t.element(find.byType(Navigator).last));
    await settle(t, 20);
    await _tapKey(t, 'book-speed');
    await settle(t, 20);
    // The nearest to 1.3 is 1.25; one step to the right is 1.5.
    await pressKey(t, LogicalKeyboardKey.arrowRight);
    await pressKey(t, LogicalKeyboardKey.select);
    expect(s.audiobooks.player.speed, 1.5);
    await settle(t, 20);
    // The row under the remote is a white plate, the chosen one is not.
    await _tapKey(t, 'book-sleep');
    await settle(t, 20);
    await pressKey(t, LogicalKeyboardKey.arrowDown);
    ListTile row(String k) => t.widget<ListTile>(
      find.descendant(of: _key(k), matching: find.byType(ListTile)),
    );
    expect(row('book-sleep-end-of-chapter').tileColor, KColors.focusFill);
    expect(row('book-sleep-off').selected, isTrue);
    expect(row('book-sleep-off').selectedTileColor, isNot(KColors.focusFill));
    await _close(t);
  });

  testWidgets('TV: the chapters open on the one that plays, and the remote '
      'stays where it chose (BUG-815)', (t) async {
    final (s, _, _) = await _open(
      t,
      size: const Size(960, 540),
      formFactor: FormFactor.tv,
      section: Section.audiobooks,
      dpr: 2,
    );
    await s.audiobooks.play(s.audiobooks.books.last);
    await settle(t, 4);
    openBookPlayer(t.element(find.byType(Navigator).last));
    await settle(t, 20);
    String? on() {
      String? key;
      FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
        final k = e.widget.key;
        if (k is ValueKey<String> && k.value.startsWith('book-chapter')) {
          key = k.value;
        }
        return key == null;
      });
      return key;
    }

    final player = s.audiobooks.player;
    await _tapKey(t, 'book-chapters');
    await settle(t, 20);
    expect(on(), 'book-chapter-${player.chapterIndex}');
    await pressKey(t, LogicalKeyboardKey.arrowDown);
    final chosen = on();
    await pressKey(t, LogicalKeyboardKey.select);
    await settle(t, 6);
    expect('book-chapter-${player.chapterIndex}', chosen);
    expect(on(), chosen, reason: 'not the next one');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 20);
    expect(on(), 'book-chapters', reason: 'the button that opened it');
    await _close(t);
  });

  testWidgets('the speed is remembered', (t) async {
    final (s, _, _) = await _open(t);
    await s.audiobooks.setSpeed(1.75);
    expect(await s.preferences.read('audiobook_speed'), '1.75');
    await _close(t);
  });

  // DSN-071: one tab of a TV for all that is listened to.
  testWidgets('TV: the books are a shelf of «Music»', (t) async {
    await _open(
      t,
      size: const Size(960, 540),
      formFactor: FormFactor.tv,
      dpr: 2,
      section: Section.music,
    );
    expect(_key('tv-tab-music'), findsOneWidget);
    expect(_key('tv-tab-audiobooks'), findsNothing);
    await t.scrollUntilVisible(
      _key('music-audiobooks'),
      300,
      scrollable: find
          .descendant(
            of: find.byType(CustomScrollView).hitTestable().first,
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await settle(t, 6);
    expect(_key('music-audiobooks'), findsOneWidget);
    expect(find.text('Часовщик'), findsWidgets);
    await capture(t, 'dsn-071-books-shelf');
    // «All» of it is the page of the books, still under «Music».
    final shell = t.state<AppShellState>(find.byType(AppShell))
      ..openSection(Section.audiobooks);
    await settle(t, 40);
    expect(_key('audiobooks-screen'), findsOneWidget);
    expect(shell.tab, Section.music);
    // BUG-672: «Back» finds the tab, and the tab does not open «Music».
    await pressKey(t, LogicalKeyboardKey.escape);
    await settle(t, 40);
    expect(shell.menuFocus[Section.music]!.hasFocus, isTrue);
    expect(shell.section, Section.audiobooks);
    await pressKey(t, LogicalKeyboardKey.escape);
    await settle(t, 6);
    expect(shell.section, Section.home);
    await _close(t);
  });

  testWidgets('TV: books and no music: the tab is «Books»', (t) async {
    final library = _NoMusic();
    library.audiobookList.value = [_clockmaker()];
    setSurface(t, const Size(960, 540), dpr: 2);
    final s = await demoServices(library: library);
    s.locale.value = const Locale('ru');
    await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
    await settle(t);
    expect(_key('tv-tab-music'), findsNothing);
    expect(_key('tv-tab-audiobooks'), findsOneWidget);
    expect(find.text(ru.navAudiobooks), findsWidgets);
    await _close(t);
  });

  testWidgets('TV: the page of a book that plays', (t) async {
    final (s, _, _) = await _open(
      t,
      size: const Size(960, 540),
      formFactor: FormFactor.tv,
      dpr: 2,
    );
    await s.audiobooks.play(s.audiobooks.books.first);
    await settle(t);
    openBookPlayer(t.element(find.byType(AppShell)));
    await settle(t, 20);
    expect(t.takeException(), isNull);
    expect(
      t.getRect(_key('book-title')).left,
      greaterThan(360),
      reason: 'beside the cover',
    );
    await capture(t, 'dsn-071-book-player');
    await t.tap(_key('book-chapters'));
    await settle(t, 20);
    expect(t.takeException(), isNull);
    await capture(t, 'dsn-071-book-chapters');
    s.audiobooks.player.pause();
    await _close(t);
  });
}

class _NoMusic extends FakeLibrary {
  _NoMusic() : super.demo(scanStepDelay: Duration.zero);

  @override
  Stream<List<LibraryItem>> tracks() => Stream.value(const []);
}

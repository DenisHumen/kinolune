// SPDX-License-Identifier: MPL-2.0
//
// DSN-032: «Новое в медиатеке» as a banner — the art, the title and the
// ratings on it, what is new with the seasons and episodes, the overview;
// several titles turn as pages (swipe, arrows, Left/Right of the remote,
// by themselves); a tap or «Open» opens the title. Phone, desktop and TV;
// one title and several, without art and without ratings; a golden of the
// card. With KINOLUNE_SCREENSHOTS_DIR set the frames go there
// (docs/qa/redesign-2026-12-10/dsn-032/):
//   KINOLUNE_SCREENSHOTS_DIR=$PWD/../../../docs/qa/redesign-2026-12-10/dsn-032 \
//     flutter test test/new_media_banner_test.dart

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/widgets/artwork.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/notices/in_app_notices.dart';
import 'package:kinolune/notices/new_media_banner.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/notices/notice_feeds.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

final ru = lookupAppLocalizations(const Locale('ru'));
final en = lookupAppLocalizations(const Locale('en'));

final _card = find.byKey(const ValueKey('in-app-notice'));
final _glass = find.byKey(const ValueKey('in-app-notice-glass'));
final _banner = find.byKey(const ValueKey('notice-media'));
final _title = find.byKey(const ValueKey('notice-media-title'));
final _ratings = find.byKey(const ValueKey('notice-media-ratings'));
final _counts = find.byKey(const ValueKey('notice-media-counts'));
final _dots = find.byKey(const ValueKey('notice-media-dots'));
final _next = find.byKey(const ValueKey('notice-media-next'));
final _previous = find.byKey(const ValueKey('notice-media-previous'));
final _action = find.byKey(const ValueKey('notice-action'));

String? get _focusLabel => FocusManager.instance.primaryFocus?.debugLabel;

// Demo art (drawn in code) unless [art] is false.
LibraryItem _movie({bool art = true, String id = 'm-dune'}) => LibraryItem(
  id: id,
  kind: ItemKind.movie,
  title: 'Dune: Part Two', // l10n-ignore
  year: 2024,
  overview:
      'Paul Atreides unites with the Fremen while on a warpath of revenge '
      'against the conspirators who destroyed his family.', // l10n-ignore
  filePath: '/media/dune.mkv',
  backdropUrl: art ? 'demo:backdrop' : null,
  posterUrl: art ? 'demo:poster' : null,
);

const _show = LibraryItem(
  id: 's-frieren',
  kind: ItemKind.show,
  title: 'Frieren: Beyond Journey’s End', // l10n-ignore
  year: 2023,
  overview:
      'An elf mage outlives the hero party she travelled with and sets '
      'out to understand people.', // l10n-ignore
  filePath: '',
  backdropUrl: 'demo:backdrop',
);

const _episode = LibraryItem(
  id: 'e-frieren-2-3',
  kind: ItemKind.episode,
  title: 'The Northern Plateau', // l10n-ignore
  showId: 's-frieren',
  season: 2,
  episode: 3,
  filePath: '/media/frieren/s02e03.mkv',
);

const _ratingsAll = [
  ExternalRating(source: 'tmdb', value: 8.3),
  ExternalRating(source: 'imdb', value: 8.6),
];

const _ratingsAnime = [
  ExternalRating(source: 'shikimori', value: 9.1),
  ExternalRating(source: 'anilist', value: 9.0),
];

InAppNotice _notice(
  List<NoticeMedia> media, {
  String id = 'library-1',
  Duration duration = const Duration(seconds: 60),
}) => InAppNotice(
  id: id,
  kind: InAppNoticeKind.library,
  title: (l) => l.noticeNewInLibrary,
  body: (_) => media.map((m) => m.item.title).join(', '),
  duration: duration,
  media: media,
);

final _opened = <String>[];

NoticeMedia _m(
  LibraryItem item, {
  List<LibraryItem> episodes = const [],
  List<ExternalRating> ratings = const [],
  int? seasons,
  int? eps,
  bool open = true,
}) => NoticeMedia(
  item: item,
  episodes: episodes,
  ratings: ratings,
  seasonCount: seasons,
  episodeCount: eps,
  onOpen: open ? (_) => _opened.add(item.id) : null,
);

List<NoticeMedia> _three() => [
  _m(_movie(), ratings: _ratingsAll),
  _m(_show, episodes: [_episode], ratings: _ratingsAnime, seasons: 2, eps: 24),
  _m(
    const LibraryItem(
      id: 'm-arrival',
      kind: ItemKind.movie,
      title: 'Arrival', // l10n-ignore
      year: 2016,
      filePath: '/media/arrival.mkv',
    ),
  ),
];

Future<AppServices> _app(
  WidgetTester t, {
  FormFactor ff = FormFactor.desktop,
  Size size = const Size(1280, 800),
  double dpr = 1,
  Locale locale = const Locale('ru'),
  bool empty = false,
}) async {
  setSurface(t, size, dpr: dpr);
  final s = await demoServices(empty: empty);
  if (empty) await s.completeOnboarding();
  s.locale.value = locale;
  await t.pumpWidget(testApp(s, formFactor: ff));
  await settle(t);
  return s;
}

/// The capsule opens into the whole card (DSN-054).
Future<void> _openCard(WidgetTester t) async {
  final more = find.byKey(const ValueKey('notice-more'));
  if (more.evaluate().isEmpty) return;
  // Its words: the button stands under long ones (DSN-054).
  await t.tapAt(t.getTopLeft(more) + const Offset(24, 24));
  await settle(t, 6);
}

void main() {
  setUpAll(loadAppFonts);
  setUp(_opened.clear);

  final targets = <(String, FormFactor, Size, double)>[
    ('phone', FormFactor.phone, const Size(390, 844), 2),
    ('desktop', FormFactor.desktop, const Size(1440, 900), 1),
    ('tv', FormFactor.tv, const Size(960, 540), 2),
  ];

  group('one title', () {
    for (final (name, ff, size, dpr) in targets) {
      testWidgets('a movie with art and ratings, $name', (t) async {
        final s = await _app(t, ff: ff, size: size, dpr: dpr);
        s.notices.post(_notice([_m(_movie(), ratings: _ratingsAll)]));
        await settle(t, 6);
        await _openCard(t);
        expect(_banner, findsOneWidget);
        expect(find.text('Dune: Part Two'), findsOneWidget);
        expect(find.text(ru.noticeNewInLibrary), findsOneWidget);
        expect(find.text('2024 · ${ru.noticeNewMovie}'), findsOneWidget);
        expect(_ratings, findsOneWidget);
        expect(find.text('TMDB 8,3'), findsOneWidget);
        expect(find.text('IMDb 8,6'), findsOneWidget);
        expect(find.byKey(const ValueKey('notice-media-overview')), findsOne);
        // One title: no pages.
        expect(_dots, findsNothing);
        expect(_next, findsNothing);
        expect(
          find.byKey(const ValueKey('notice-media-position')),
          findsNothing,
        );
        expect(_action, findsOneWidget);
        // The card stays on screen whole.
        final box = t.getRect(_glass);
        expect(box.left, greaterThanOrEqualTo(0));
        expect(box.right, lessThanOrEqualTo(size.width));
        expect(box.bottom, lessThan(size.height));
        expect(t.takeException(), isNull);
        await capture(t, 'after-one-$name');
      });
    }

    testWidgets('without art and without ratings', (t) async {
      final s = await _app(t);
      s.notices.post(_notice([_m(_movie(art: false))]));
      await settle(t, 6);
      await _openCard(t);
      expect(_banner, findsOneWidget);
      expect(_title, findsOneWidget);
      // The brand placeholder stands in for the art.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('notice-media-art')),
          matching: find.byKey(const ValueKey('art-placeholder')),
        ),
        findsWidgets,
      );
      expect(_ratings, findsNothing);
      expect(_counts, findsNothing);
      expect(t.takeException(), isNull);
    });

    testWidgets('a show: the new episode and its seasons and episodes', (
      t,
    ) async {
      final s = await _app(t, locale: const Locale('en'));
      s.notices.post(
        _notice([
          _m(_show, episodes: [_episode], seasons: 2, eps: 24),
        ]),
      );
      await settle(t, 6);
      await _openCard(t);
      expect(
        find.text(
          '2023 · ${en.noticeNewEpisode('${en.showEpisodeCode(2, 3)} The Northern Plateau')}',
        ),
        findsOneWidget,
      );
      expect(
        find.text('${en.showSeasonCount(2)} · ${en.showEpisodeCount(24)}'),
        findsOneWidget,
      );
    });

    testWidgets('a tap on the banner opens the title and closes the card', (
      t,
    ) async {
      final s = await _app(t);
      s.notices.post(_notice([_m(_movie())]));
      await settle(t, 6);
      await _openCard(t);
      await t.tap(_title);
      await settle(t, 6);
      expect(_opened, ['m-dune']);
      expect(_card, findsNothing);
    });
  });

  group('several titles', () {
    for (final (name, ff, size, dpr) in targets) {
      testWidgets('pages with dots, $name', (t) async {
        final s = await _app(t, ff: ff, size: size, dpr: dpr);
        s.notices.post(_notice(_three()));
        await settle(t, 6);
        await _openCard(t);
        expect(_dots, findsOneWidget);
        expect(find.text(ru.noticeMediaPosition(1, 3)), findsOneWidget);
        expect(find.text('Dune: Part Two'), findsOneWidget);
        expect(t.takeException(), isNull);
        await capture(t, 'after-several-$name');
      });
    }

    testWidgets('arrows turn the pages; «Open» opens the page shown', (
      t,
    ) async {
      final s = await _app(t);
      s.notices.post(_notice(_three()));
      await settle(t, 6);
      await _openCard(t);
      expect(_previous, findsNothing);
      await t.tap(_next);
      await settle(t, 6);
      expect(find.text(_show.title), findsOneWidget);
      expect(find.text(ru.noticeMediaPosition(2, 3)), findsOneWidget);
      expect(find.text('Shikimori 9,1'), findsOneWidget);
      expect(find.text('AniList 9,0'), findsOneWidget);
      await t.tap(_previous);
      await settle(t, 6);
      expect(find.text('Dune: Part Two'), findsOneWidget);
      await t.tap(_next);
      await settle(t, 6);
      await t.tap(_action);
      await settle(t, 6);
      expect(_opened, ['s-frieren']);
    });

    testWidgets('a swipe turns the pages', (t) async {
      final s = await _app(
        t,
        ff: FormFactor.phone,
        size: const Size(390, 844),
        dpr: 2,
      );
      s.notices.post(_notice(_three()));
      await settle(t, 6);
      await _openCard(t);
      await t.fling(_title, const Offset(-200, 0), 1000);
      await settle(t, 6);
      expect(find.text(_show.title), findsOneWidget);
      await t.fling(_title, const Offset(200, 0), 1000);
      await settle(t, 6);
      expect(find.text('Dune: Part Two'), findsOneWidget);
      // Swiping sideways does not close the card.
      expect(_card, findsOneWidget);
    });

    testWidgets('the pages turn by themselves, but not under the pointer', (
      t,
    ) async {
      final s = await _app(t);
      s.notices.post(_notice(_three()));
      await settle(t, 6);
      await _openCard(t);
      await t.pump(noticeMediaPage);
      await settle(t, 6);
      expect(find.text(_show.title), findsOneWidget);
      final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: t.getCenter(_banner));
      await t.pump();
      await t.pump(noticeMediaPage * 2);
      await settle(t, 6);
      expect(find.text(_show.title), findsOneWidget);
      await mouse.removePointer();
    });

    testWidgets('Reduce Motion: no turning by itself', (t) async {
      t.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
      final s = await _app(t);
      s.notices.post(_notice(_three()));
      await settle(t, 6);
      await _openCard(t);
      await t.pump(noticeMediaPage * 2);
      await settle(t, 6);
      expect(find.text('Dune: Part Two'), findsOneWidget);
    });

    testWidgets('TV: the remote lands on the page; Left/Right turn it, '
        'Down reaches the buttons, OK opens', (t) async {
      final s = await _app(t, ff: FormFactor.tv, size: const Size(960, 540));
      s.notices.post(_notice(_three()));
      await settle(t, 6);
      await _openCard(t);
      await pressKey(t, LogicalKeyboardKey.f6);
      expect(_focusLabel, 'notice media');
      await settle(t, 4);
      await capture(t, 'after-tv-focused');
      await pressKey(t, LogicalKeyboardKey.arrowRight);
      await settle(t, 6);
      expect(find.text(_show.title), findsOneWidget);
      expect(_focusLabel, 'notice media');
      await pressKey(t, LogicalKeyboardKey.arrowRight);
      await settle(t, 6);
      expect(find.text('Arrival'), findsOneWidget);
      await pressKey(t, LogicalKeyboardKey.arrowLeft);
      await settle(t, 6);
      expect(find.text(_show.title), findsOneWidget);
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      expect(_focusLabel, anyOf('notice dismiss', 'notice action'));
      await pressKey(t, LogicalKeyboardKey.arrowUp);
      expect(_focusLabel, 'notice media');
      await pressKey(t, LogicalKeyboardKey.enter);
      await settle(t, 6);
      expect(_opened, ['s-frieren']);
      expect(_card, findsNothing);
    });

    testWidgets('TV: the pages stay put while the focus is on the buttons; '
        'OK on «Open» opens the page shown', (t) async {
      final s = await _app(t, ff: FormFactor.tv, size: const Size(960, 540));
      s.notices.post(_notice(_three()));
      await settle(t, 6);
      await _openCard(t);
      await pressKey(t, LogicalKeyboardKey.f6);
      await pressKey(t, LogicalKeyboardKey.arrowRight);
      await settle(t, 6);
      expect(find.text(_show.title), findsOneWidget);
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      if (_focusLabel != 'notice action') {
        await pressKey(t, LogicalKeyboardKey.arrowRight);
      }
      expect(_focusLabel, 'notice action');
      await t.pump(noticeMediaPage * 2);
      await settle(t, 6);
      expect(find.text(_show.title), findsOneWidget);
      await pressKey(t, LogicalKeyboardKey.enter);
      await settle(t, 6);
      expect(_opened, ['s-frieren']);
    });

    testWidgets('the pointer on the buttons holds the page too', (t) async {
      final s = await _app(t);
      s.notices.post(_notice(_three()));
      await settle(t, 6);
      await _openCard(t);
      final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: t.getCenter(_action));
      await t.pump();
      await t.pump(noticeMediaPage * 2);
      await settle(t, 6);
      expect(find.text('Dune: Part Two'), findsOneWidget);
      await mouse.removePointer();
    });

    testWidgets('a page turned by hand stops the turning by itself', (t) async {
      final s = await _app(
        t,
        ff: FormFactor.phone,
        size: const Size(390, 844),
        dpr: 2,
      );
      s.notices.post(_notice(_three()));
      await settle(t, 6);
      await _openCard(t);
      await t.fling(_title, const Offset(-200, 0), 1000);
      await settle(t, 6);
      expect(find.text(_show.title), findsOneWidget);
      await t.pump(noticeMediaPage * 2);
      await settle(t, 6);
      expect(find.text(_show.title), findsOneWidget);
    });

    testWidgets('a page that cannot be opened has no «Open»', (t) async {
      final s = await _app(t);
      s.notices.post(
        InAppNotice(
          id: 'library-1',
          kind: InAppNoticeKind.library,
          title: (l) => l.noticeNewInLibrary,
          duration: const Duration(seconds: 60),
          onAction: (_) => _opened.add('notice'),
          media: [
            _m(_movie()),
            _m(_show, episodes: [_episode], open: false),
          ],
        ),
      );
      await settle(t, 6);
      await _openCard(t);
      expect(_action, findsOneWidget);
      await t.tap(_next);
      await settle(t, 6);
      expect(find.text(_show.title), findsOneWidget);
      expect(_action, findsNothing);
      expect(_opened, isEmpty);
    });

    testWidgets('a grown batch, re-sorted, keeps the title shown', (t) async {
      final s = await _app(t);
      final three = _three();
      s.notices.post(_notice(three));
      await settle(t, 6);
      await _openCard(t);
      await t.tap(_next);
      await settle(t, 6);
      expect(find.text(_show.title), findsOneWidget);
      // A newer title comes first now.
      s.notices.post(_notice([_m(_movie(id: 'm-newer')), ...three]));
      await settle(t, 6);
      await _openCard(t);
      expect(find.text(_show.title), findsOneWidget);
      expect(find.text(ru.noticeMediaPosition(3, 4)), findsOneWidget);
      await t.tap(_action);
      await settle(t, 6);
      expect(_opened, ['s-frieren']);
    });

    testWidgets('a second post with ratings keeps the page shown', (t) async {
      final s = await _app(t);
      final plain = [
        _m(_movie()),
        _m(_show, episodes: [_episode]),
      ];
      s.notices.post(_notice(plain));
      await settle(t, 6);
      await _openCard(t);
      await t.tap(_next);
      await settle(t, 6);
      expect(_counts, findsNothing);
      s.notices.post(
        _notice([
          plain[0],
          _m(_show, episodes: [_episode], seasons: 2, eps: 24),
        ]),
      );
      await settle(t, 6);
      expect(find.text(_show.title), findsOneWidget);
      expect(_counts, findsOneWidget);
    });
  });

  testWidgets('phone: a long title and four ratings stay under the labels', (
    t,
  ) async {
    final s = await _app(
      t,
      ff: FormFactor.phone,
      size: const Size(390, 844),
      dpr: 2,
    );
    const long = LibraryItem(
      id: 'm-long',
      kind: ItemKind.movie,
      title:
          'The Apothecary Diaries: Whispers of the Rear Palace and '
          'the Moon Over the Jade Gate', // l10n-ignore
      year: 2023,
      filePath: '/media/apothecary.mkv',
      backdropUrl: 'demo:backdrop',
    );
    s.notices.post(
      _notice([
        _m(long, ratings: const [..._ratingsAll, ..._ratingsAnime]),
        ..._three(),
      ]),
    );
    await settle(t, 6);
    await _openCard(t);
    final label = t.getRect(find.byKey(const ValueKey('notice-media-label')));
    final position = t.getRect(
      find.byKey(const ValueKey('notice-media-position')),
    );
    final title = t.getRect(_title);
    expect(title.top, greaterThanOrEqualTo(label.bottom));
    expect(title.top, greaterThanOrEqualTo(position.bottom));
    final art = t.getRect(find.byKey(const ValueKey('notice-media-art')));
    expect(t.getRect(_ratings).bottom, lessThanOrEqualTo(art.bottom));
    // The title keeps clear of the arrow.
    expect(title.right, lessThanOrEqualTo(t.getRect(_next).left));
    expect(t.takeException(), isNull);
    await capture(t, 'after-long-title-phone');
  });

  group('feed', () {
    testWidgets('a scan posts a banner of the new titles, then their counts', (
      t,
    ) async {
      setSurface(t, const Size(1280, 800));
      final s = await demoServices(empty: true);
      await s.completeOnboarding();
      await t.pumpWidget(testApp(s));
      await settle(t);
      await s.library.addSource(
        const MediaSource(
          id: 'src-new',
          kind: SourceKind.localFolder,
          name: 'Films',
          path: '/media',
        ),
      );
      await t.runAsync(() => s.library.scan(sourceId: 'src-new').drain<void>());
      await settle(t, 6);
      // The ratings and the counts are read after the first post.
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await settle(t, 6);
      await _openCard(t);
      expect(_banner, findsOneWidget);
      final notice = s.notices.current!;
      expect(notice.media, isNotEmpty);
      expect(notice.media.length, lessThanOrEqualTo(maxNoticeMedia));
      final shows = notice.media.where((m) => m.item.kind == ItemKind.show);
      for (final m in shows) {
        expect(m.episodes, isNotEmpty);
        expect(m.episodeCount, isNotNull);
      }
      expect(_action, findsOneWidget);
    });

    testWidgets('BUG-654: what came with a source of another device is not '
        'news, the next film is', (t) async {
      setSurface(t, const Size(1280, 800));
      final s = await demoServices(empty: true, sync: FakeDeviceSync.demo());
      await s.completeOnboarding();
      await t.pumpWidget(testApp(s));
      await settle(t);
      await s.sourceManager.create(
        const SourceDraft(
          type: SourceType.smb,
          name: 'NAS',
          address: 'smb://nas/media',
          sync: SourceSyncMode.settings,
        ),
      );
      await s.arrivedForTest();
      for (var i = 0; i < 20; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await settle(t, 2);
      }
      final library = s.library as FakeLibrary;
      final came = await library.recentlyAdded(kind: ItemKind.movie).first;
      expect(came, isNotEmpty);
      expect(s.notices.current, isNull);
      library.addItems([
        LibraryItem(
          id: 'm-new',
          kind: ItemKind.movie,
          title: 'Metropolis',
          year: 1927,
          filePath: '/media/Metropolis (1927).mkv',
          posterUrl: '${kDemoArtScheme}metropolis',
          addedAt: DateTime.now().add(const Duration(seconds: 1)),
        ),
      ]);
      await settle(t, 6);
      await t.pump(NoticeFeeds.artWait);
      await settle(t, 6);
      expect(s.notices.current?.itemId, 'm-new');
    });
  });

  group('golden', () {
    for (final (name, ff, size) in const [
      ('phone', FormFactor.phone, Size(390, 844)),
      ('desktop', FormFactor.desktop, Size(1280, 800)),
      ('tv', FormFactor.tv, Size(960, 540)),
    ]) {
      testWidgets('new in the library banner, $name', (t) async {
        final s = await _app(t, ff: ff, size: size, empty: true);
        s.notices.post(_notice(_three()));
        await settle(t, 6);
        await _openCard(t);
        await expectLater(
          _glass,
          matchesGoldenFile('goldens/notice_media_$name.png'),
        );
      });
    }
  });
}

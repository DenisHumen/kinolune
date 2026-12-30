// SPDX-License-Identifier: MPL-2.0
//
// Glass and light (DSN-054), the library group: the menu of a card, its
// preview and the quick look, the rest of the film page, the show page with
// seasons, order, spoilers and an episode still to come, the panels of the
// player, Search from its start to «nothing found». On a phone (390×844), a
// tablet, a computer (1440×900) and a TV (1920×1080 pixels), like
// glass_screenshots_test.dart:
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots \
//     flutter test --enable-impeller test/glass_library_screenshots_test.dart

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/platform/system_transparency.dart';
import 'package:kinolune/screens/detail_actions.dart' show detailMoreKey;
import 'package:kinolune/screens/episode_row.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/screens/search_screen.dart';
import 'package:kinolune/screens/search_start.dart';
import 'package:kinolune/screens/show_detail_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show
        PaAmbientLight,
        PaAmbientMode,
        PaLiquidGlass,
        PaRoomField,
        PaRoomShader,
        PaSpectral;
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

const _targets = <(String, FormFactor, Size, double)>[
  ('phone', FormFactor.phone, Size(390, 844), 2),
  ('desktop', FormFactor.desktop, Size(1440, 900), 1),
  ('tablet', FormFactor.phone, Size(834, 1112), 1.5),
  ('tv', FormFactor.tv, Size(960, 540), 2),
];

/// A film that "plays": one of the open films' frames.
class _FrameEngine extends FakePlayerEngine {
  _FrameEngine(this.frame)
    : super(loadedDuration: const Duration(minutes: 12)) {
    openChapters = const [
      PlaybackChapter(start: Duration.zero, title: 'The bridge'),
      PlaybackChapter(start: Duration(minutes: 2), title: 'Forty years on'),
      PlaybackChapter(start: Duration(minutes: 6), title: 'The old church'),
      PlaybackChapter(start: Duration(minutes: 9), title: 'Memory'),
    ];
    openAudioTracks = const [
      MediaTrack(id: '1', language: 'eng', channels: 6, isDefault: true),
      MediaTrack(id: '2', language: 'ukr', channels: 2),
      MediaTrack(id: '4', language: 'eng', channels: 2, commentary: true),
    ];
    embeddedSubtitles = const [
      MediaTrack(id: '3', language: 'eng'),
      MediaTrack(id: '5', language: 'ukr', forced: true),
      MediaTrack(id: '6', language: 'eng', hearingImpaired: true),
    ];
  }

  final String frame;

  @override
  Widget buildVideo(BuildContext context, {BoxFit fit = BoxFit.contain}) =>
      SizedBox.expand(
        child: Image.asset('assets/demo-films/$frame.jpg', fit: BoxFit.cover),
      );
}

/// The demo library with previews of the timeline: the chapters show them.
class _Films extends FakeLibrary implements LibraryTrickplay {
  _Films() : super.demo(scanStepDelay: Duration.zero, openFilms: true);

  /// Nothing is answered until it completes.
  Completer<void>? hold;

  /// Every question fails.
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

  @override
  bool trickplayGenerate = false;

  @override
  Future<TrickplayPreviews?> trickplay(LibraryItem item) async => _Previews();
}

class _Previews implements TrickplayPreviews {
  @override
  Future<TrickplayPreview?> frameAt(int positionMs) async {
    final i = [0, 120, 360, 540].lastIndexWhere((s) => positionMs >= s * 1000);
    final file = File(
      'assets/demo-films/${const ['tears-of-steel', 'sintel', 'spring', 'cosmos-laundromat'][i]}-backdrop.jpg',
    );
    return TrickplayPreview(
      jpeg: file.readAsBytesSync(),
      imageId: i,
      positionMs: positionMs,
    );
  }

  @override
  void dispose() {}
}

/// Subtitles from the internet that answer when the test says so.
class _Subtitles implements SubtitleSearch {
  Completer<SubtitleSearchResult> next = Completer();
  final download_ = Completer<SubtitleDownloadResult>();

  @override
  Future<SubtitleSearchResult> search(List<String> languages) => next.future;

  @override
  Future<SubtitleDownloadResult> download(SubtitleOffer offer) =>
      download_.future;
}

const _offers = [
  SubtitleOffer(
    id: 'a',
    release: 'Tears.of.Steel.2012.1080p.BluRay',
    language: 'uk',
    downloads: 18420,
    hashMatch: true,
  ),
  SubtitleOffer(
    id: 'b',
    release: 'Tears.of.Steel.2012.WEB',
    language: 'en',
    downloads: 9310,
    hearingImpaired: true,
  ),
  SubtitleOffer(
    id: 'c',
    release: 'Tears of Steel (2012)',
    provider: 'SubDL',
    language: 'uk',
    forced: true,
  ),
  SubtitleOffer(
    id: 'd',
    release: 'tears_of_steel_720p',
    language: 'ru',
    downloads: 214,
    machineTranslated: true,
  ),
];

Future<AppServices> _services({
  String frame = 'tears-of-steel-backdrop',
  Preferences? preferences,
  FakeLibrary? library,
}) => demoServices(
  library: library ?? _Films(),
  preferences: preferences,
  engineFactory: ({bool video = true}) => _FrameEngine(frame),
);

/// One frame as it is now, without letting time pass.
Future<void> _frame(WidgetTester t, String name) async {
  final dir = Platform.environment['KINOLUNE_SCREENSHOTS_DIR'] ?? '';
  if (dir.isEmpty) return;
  final boundary =
      screenshotKey.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
  final bytes = await t.runAsync(() async {
    final ui.Image image = await boundary.toImage(
      pixelRatio: t.view.devicePixelRatio,
    );
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  });
  final file = File('$dir/$name.png');
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(bytes!);
}

/// Real time for decoders and colour measures, a few rounds.
Future<void> _load(WidgetTester t) async {
  await precacheScreen(t);
  for (var i = 0; i < 5; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await settle(t, 3);
  }
}

Future<void> _done(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

/// The machine under the test may have no mouse: cards answer to it only in
/// the «traditional» mode.
void _pointerFirst() {
  FocusManager.instance.highlightStrategy =
      FocusHighlightStrategy.alwaysTraditional;
  addTearDown(
    () => FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.automatic,
  );
}

Finder _card(String title) =>
    find.byWidgetPredicate((w) => w is PosterCard && w.item.title == title);

Future<void> _reveal(WidgetTester t, String title) async {
  if (_card(title).evaluate().isEmpty) {
    await t.scrollUntilVisible(
      _card(title),
      200,
      scrollable: pageScrollables().first,
    );
  }
  await showClearOfBar(t, _card(title).first);
  await settle(t, 4);
}

Future<void> _open(WidgetTester t, String title) async {
  await _reveal(t, title);
  await t.tap(_card(title).hitTestable().first);
  await settle(t, 20);
}

/// Down the page of a TV by the remote, as far as it goes; the focus and the
/// page come to rest before the picture.
Future<void> _down(WidgetTester t, int times) async {
  for (var i = 0; i < times; i++) {
    await pressKey(t, LogicalKeyboardKey.arrowDown);
    await settle(t, 12);
  }
  await settle(t, 40);
}

/// Scrolls the page a widget of [type] is on.
Future<void> _scroll(WidgetTester t, Type type, double dy) async {
  final p = t
      .state<ScrollableState>(
        find
            .descendant(
              of: find.byType(type),
              matching: find.byType(Scrollable),
            )
            .first,
      )
      .position;
  p.jumpTo((p.pixels + dy).clamp(p.minScrollExtent, p.maxScrollExtent));
  await settle(t, 10);
}

void main() {
  setUpAll(() async {
    await loadAppFonts();
    await PaLiquidGlass.preload();
    await PaSpectral.preload();
    await PaRoomShader.preload();
    PaRoomField.synchronous = true;
  });
  setUp(() {
    PaAmbientLight.forceMode = PaAmbientMode.still;
    resetImageCache();
  });
  tearDown(() => PaAmbientLight.forceMode = PaAmbientMode.off);

  /// Real soft shadows: the test renderer draws them as hard shapes.
  void film(String name, Future<void> Function(WidgetTester t) body) =>
      testWidgets(name, (t) async {
        debugDisableShadows = false;
        try {
          await body(t);
        } finally {
          debugDisableShadows = true;
        }
      });

  for (final (name, ff, size, dpr) in _targets) {
    final tv = ff == FormFactor.tv;
    final desktop = ff == FormFactor.desktop;

    Future<void> start(
      WidgetTester t,
      Section section, {
      AppServices? services,
    }) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(
          services ?? await _services(),
          formFactor: ff,
          section: section,
        ),
      );
      await settle(t, 20);
    }

    Future<void> menuOf(WidgetTester t, Finder card) async {
      desktop
          ? await t.tapAt(t.getCenter(card), buttons: kSecondaryButton)
          : await t.longPress(card);
      await settle(t, 14);
    }

    for (final (id, title) in const [
      ('dark', 'Tears of Steel'),
      ('bright', 'Big Buck Bunny'),
    ]) {
      film('menu of a card, $id, $name', (t) async {
        await start(t, Section.movies);
        await _reveal(t, title);
        await _load(t);
        await menuOf(t, _card(title).hitTestable().first);
        await _load(t);
        await _frame(t, 'card-menu-$id-$name');
        await _done(t);
      });
    }

    film('menu of a show, $name', (t) async {
      await start(t, Section.shows);
      await _reveal(t, 'Caminandes');
      await _load(t);
      await menuOf(t, _card('Caminandes').hitTestable().first);
      await _load(t);
      await _frame(t, 'card-menu-show-$name');
      await _done(t);
    });

    if (desktop) {
      film('quick look, $name', (t) async {
        _pointerFirst();
        await start(t, Section.movies);
        await _load(t);
        final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        await mouse.moveTo(t.getCenter(_card('Tears of Steel').first));
        await settle(t, 6);
        await t.sendKeyEvent(LogicalKeyboardKey.space);
        await settle(t, 14);
        await _load(t);
        await _frame(t, 'quick-look-$name');
        await mouse.removePointer();
        await _done(t);
      });

      film('preview of a card in a row, $name', (t) async {
        _pointerFirst();
        await start(t, Section.home);
        final still = find.byType(LandscapeCard);
        await t.scrollUntilVisible(
          still.first,
          200,
          scrollable: pageScrollables().first,
        );
        // The middle of the page: the window opens over the card.
        await t.drag(pageScrollables().first, const Offset(0, -120));
        await settle(t, 10);
        await _load(t);
        final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        await mouse.moveTo(t.getCenter(still.hitTestable().first));
        await settle(t, 40);
        await _load(t);
        await _frame(t, 'preview-$name');
        await mouse.removePointer();
        await _done(t);
      });
    }

    for (final (id, title) in const [
      ('made', 'Copper Sky'),
      ('real', 'Tears of Steel'),
      ('bright', 'Big Buck Bunny'),
    ]) {
      film('film page, $id, $name', (t) async {
        await start(t, Section.movies);
        await _open(t, title);
        expect(find.byType(MovieDetailScreen), findsOneWidget);
        await _load(t);
        await _frame(t, 'film-$id-top-$name');
        tv
            ? await _down(t, 1)
            : await _scroll(t, MovieDetailScreen, size.height * .7);
        await _load(t);
        await _frame(t, 'film-$id-below-$name');
        tv ? await _down(t, 9) : await _scroll(t, MovieDetailScreen, 9999);
        await _load(t);
        await _frame(t, 'film-$id-end-$name');
        await _done(t);
      });
    }

    for (final (id, title) in const [
      ('one', 'Caminandes'),
      ('many', 'Orchard Street'),
    ]) {
      film('show, $id, $name', (t) async {
        await start(t, Section.shows);
        await _open(t, title);
        expect(find.byType(ShowDetailScreen), findsOneWidget);
        await _load(t);
        await _frame(t, 'show-$id-$name');
        if (tv) {
          await pressKey(t, LogicalKeyboardKey.arrowDown, times: 3);
          await settle(t, 10);
        } else {
          await showClearOfBar(t, find.byType(EpisodeRow));
        }
        await _load(t);
        await _frame(t, 'show-$id-episodes-$name');
        tv ? await _down(t, 9) : await _scroll(t, ShowDetailScreen, 9999);
        await _load(t);
        await _frame(t, 'show-$id-end-$name');
        await _done(t);
      });
    }

    film('show: an episode to come, spoilers hidden, $name', (t) async {
      final library = FakeLibrary.demo(
        scanStepDelay: Duration.zero,
        openFilms: true,
      );
      library.setAiring(
        ShowAiring(
          showId: 'show-caminandes',
          status: AiringStatus.airing,
          next: NextAiring(
            season: 1,
            episode: 4,
            date: demoNow.add(const Duration(days: 5)),
          ),
          source: 'tmdb',
          checkedAt: demoNow,
        ),
      );
      final services = await _services(library: library);
      await services.setHideSpoilers(true);
      await start(t, Section.shows, services: services);
      await _open(t, 'Caminandes');
      await _load(t);
      await _frame(t, 'show-airing-top-$name');
      await showClearOfBar(t, find.byType(EpisodeRow));
      final row = t.widget<ListView>(find.byKey(episodeRowKey)).controller!;
      row.jumpTo(row.position.maxScrollExtent);
      await settle(t, 8);
      await _load(t);
      await _frame(t, 'show-airing-$name');
      await _done(t);
    });

    film('show: menus of an episode and the order, $name', (t) async {
      await start(t, Section.shows);
      await _open(t, 'Orchard Street');
      await showClearOfBar(t, find.byType(EpisodeRow));
      await _load(t);
      await menuOf(
        t,
        find
            .descendant(
              of: find.byType(EpisodeRow),
              matching: find.byType(AspectRatio),
            )
            .hitTestable()
            .first,
      );
      await _load(t);
      await _frame(t, 'episode-menu-$name');
      await t.tapAt(const Offset(4, 4));
      await settle(t, 14);
      await _scroll(t, ShowDetailScreen, -9999);
      final more = find.byKey(const ValueKey('detail-more'));
      await t.tap(more);
      await settle(t, 14);
      await _frame(t, 'show-more-$name');
      final order = find.byKey(showOrderKey);
      if (order.evaluate().isNotEmpty) {
        await t.tap(order);
        await settle(t, 14);
        await _frame(t, 'show-order-$name');
      }
      await _done(t);
    });

    film('show: every episode, $name', (t) async {
      await start(t, Section.shows);
      await _open(t, 'Orchard Street');
      if (tv) {
        // DSN-067: in «…» there.
        await t.tap(find.byKey(detailMoreKey));
        await settle(t, 8);
      } else {
        await showClearOfBar(t, find.byKey(showAllEpisodesKey));
      }
      await t.tap(find.byKey(showAllEpisodesKey));
      await settle(t, 14);
      if (tv) await pressKey(t, LogicalKeyboardKey.arrowDown);
      await _load(t);
      await _frame(t, 'show-all-$name');
      await _done(t);
    });

    for (final (id, frame) in const [
      ('dark', 'tears-of-steel-backdrop'),
      ('bright', 'big-buck-bunny-backdrop'),
    ]) {
      film('panels of the player, $id, $name', (t) async {
        await start(t, Section.movies, services: await _services(frame: frame));
        await _open(t, 'Tears of Steel');
        await t.tap(find.byKey(detailPlayKey));
        await settle(t, 8);
        await _load(t);
        final player = t.state<PlayerScreenState>(find.byType(PlayerScreen));
        for (final p
            in id == 'dark'
                ? const [
                    OsdPanel.settings,
                    OsdPanel.audio,
                    OsdPanel.subtitles,
                    OsdPanel.video,
                    OsdPanel.speed,
                    OsdPanel.chapters,
                    OsdPanel.info,
                    OsdPanel.sleepTimer,
                  ]
                : const [OsdPanel.settings, OsdPanel.subtitles]) {
          player.osd.openPanel(p);
          await settle(t, 10);
          await _load(t);
          await _frame(t, 'panel-$id-${p.name}-$name');
        }
        player.osd.closePanel();
        player.setStatsVisible(true);
        await settle(t, 14);
        await _frame(t, 'panel-$id-stats-$name');
        if (tv && id == 'dark') {
          // What a TV offers over the clean film (DSN-068).
          player.setStatsVisible(false);
          player.osd.hide();
          player.upNext.show(
            UpNextItem(
              request: const PlayRequest(uri: '/e2.mkv', title: 'S1 E2 Memory'),
              onProgress: (_, _) {},
              picture: (_) => const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [Color(0xFF7A3B12), Color(0xFFE0A050)],
                  ),
                ),
              ),
            ),
          );
          await settle(t, 20);
          await _frame(t, 'offer-next-$name');
          player.upNext.hide();
        }
        await _done(t);
      });
    }

    film('search, $name', (t) async {
      final prefs = MemoryPreferences();
      await start(
        t,
        Section.search,
        services: await _services(preferences: prefs),
      );
      await _load(t);
      await _frame(t, 'search-start-$name');
      final field = find.byType(TextField).hitTestable().first;
      for (final q in const ['copper', 'the quiet orbit', 'coast']) {
        await t.enterText(field, q);
        await t.testTextInput.receiveAction(TextInputAction.search);
        await settle(t, 6);
      }
      await _load(t);
      await _frame(t, 'search-coast-$name');
      await t.enterText(field, '');
      await settle(t, 10);
      await _load(t);
      await _frame(t, 'search-history-$name');
      await t.enterText(field, 'the');
      await settle(t, 20);
      await _load(t);
      await _frame(t, 'search-results-$name');
      await t.enterText(field, 'coper skii');
      await settle(t, 20);
      await _load(t);
      await _frame(t, 'search-nothing-$name');
      if (tv) {
        await t.enterText(field, 'the');
        await settle(t, 20);
        await pressKey(t, LogicalKeyboardKey.arrowDown);
        await _load(t);
        await _frame(t, 'search-focus-$name');
      }
      await _done(t);
    });

    film('quiet, $name', (t) async {
      final services = await _services();
      await services.setReduceTransparencyMode(ReduceTransparencyMode.on);
      await start(t, Section.shows, services: services);
      await _open(t, 'Caminandes');
      await _load(t);
      await _frame(t, 'quiet-show-$name');
      await _done(t);
    });
  }

  // States that come and go (DSN-054): waiting, nothing there, a failure.
  for (final (name, ff, size, dpr) in _targets) {
    final tv = ff == FormFactor.tv;

    film('technical info open, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(await _services(), formFactor: ff, section: Section.movies),
      );
      await settle(t, 20);
      await _open(t, 'Copper Sky');
      await _load(t);
      await _scroll(t, MovieDetailScreen, 9999);
      await settle(t, 20);
      final fold = find.byKey(const ValueKey('detail-tech-fold'));
      if (tv) {
        // By the remote: the focus is on the line that opened.
        for (var i = 0; i < 12; i++) {
          if (Focus.of(
            t.element(
              find.descendant(of: fold, matching: find.byType(Row)).first,
            ),
          ).hasPrimaryFocus) {
            break;
          }
          await pressKey(t, LogicalKeyboardKey.arrowDown);
          await settle(t, 14);
        }
        await pressKey(t, LogicalKeyboardKey.select);
      } else {
        await t.tap(fold);
      }
      await settle(t, 20);
      await _scroll(t, MovieDetailScreen, 9999);
      await settle(t, 20);
      await _load(t);
      await _frame(t, 'film-tech-open-$name');
      await _done(t);
    });

    film('states of Search and its pages, $name', (t) async {
      final library = _Films();
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(
          await _services(library: library),
          formFactor: ff,
          section: Section.search,
        ),
      );
      await settle(t, 20);
      await _load(t);
      final field = find.byType(TextField).hitTestable().first;

      // A started title: «Resume» and the ring.
      for (final (q, shot) in const [
        ('the quiet orbit', 'search-resume'),
        ('caminandes', 'search-resume-show'),
      ]) {
        await t.enterText(field, q);
        await settle(t, 20);
        await _load(t);
        await _frame(t, '$shot-$name');
      }

      library.hold = Completer();
      await t.enterText(field, '');
      await t.enterText(field, 'lighthouse');
      await settle(t, 40);
      await _frame(t, 'search-waiting-$name');
      library.broken = true;
      library.hold!.complete();
      await settle(t, 20);
      expect(find.byKey(const ValueKey('search-error')), findsOneWidget);
      await _frame(t, 'search-error-$name');
      library
        ..hold = null
        ..broken = false;
      await t.tap(find.byKey(const ValueKey('search-retry')));
      await settle(t, 20);
      expect(find.byKey(const ValueKey('search-error')), findsNothing);

      final page = Navigator.of(t.element(find.byType(SearchScreen)));
      Future<void> open(Widget screen, String shot, {int frames = 40}) async {
        unawaited(page.push(MaterialPageRoute<void>(builder: (_) => screen)));
        await settle(t, frames);
        if (library.hold == null) await _load(t);
        await _frame(t, '$shot-$name');
      }

      Future<void> back() async {
        page.pop();
        await settle(t, 30);
      }

      await open(const SearchGenreScreen(genre: 'Animation'), 'genre');
      await back();
      await open(const SearchGenresScreen(), 'genres');
      await back();
      await open(const SearchGenreScreen(genre: 'Western'), 'genre-empty');
      await back();
      library.hold = Completer();
      await open(const SearchGenreScreen(genre: 'Drama'), 'genre-waiting');
      library.broken = true;
      library.hold!.complete();
      await settle(t, 20);
      await _frame(t, 'genre-error-$name');
      library
        ..hold = null
        ..broken = false;
      await _done(t);
    });

    film('player: subtitles from the internet, questions, $name', (t) async {
      final services = await _services();
      final search = _Subtitles();
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(services, formFactor: ff, section: Section.movies),
      );
      await settle(t, 20);
      unawaited(
        Navigator.of(
          t.element(find.byType(Scaffold).first),
          rootNavigator: true,
        ).push(
          MaterialPageRoute<void>(
            fullscreenDialog: true,
            builder: (_) => PlayerScreen(
              request: PlayRequest(
                uri: 'file:///films/tears-of-steel.mkv',
                title: 'Tears of Steel',
                subtitleSearch: search,
              ),
              engineFactory: services.playerEngineFactory,
              onProgress: (_, _) {},
              sleepTimer: services.sleepTimer,
              tvLayout: tv,
            ),
          ),
        ),
      );
      await settle(t, 20);
      await _load(t);
      final player = t.state<PlayerScreenState>(find.byType(PlayerScreen));
      Future<void> shot(String id) async {
        await settle(t, 24);
        await _frame(t, 'subsearch-$id-$name');
      }

      Future<void> ask(SubtitleSearchResult r) async {
        player.osd.openPanel(OsdPanel.subtitles);
        await settle(t, 6);
        search.next = Completer();
        player.osd.openPanel(OsdPanel.subtitleSearch);
        await settle(t, 40);
        if (r.offers.isNotEmpty) await shot('waiting');
        search.next.complete(r);
        await settle(t, 6);
      }

      await ask(const SubtitleSearchResult(offers: _offers));
      await shot('results');
      await t.tap(find.byKey(const ValueKey('subsearch-offer-b')));
      await shot('downloading');
      search.download_.complete(
        const SubtitleDownloadResult(failure: SubtitleSearchFailure.network),
      );
      await shot('failed-download');
      await ask(const SubtitleSearchResult());
      await shot('nothing');
      await ask(
        const SubtitleSearchResult(failure: SubtitleSearchFailure.network),
      );
      await shot('failure');
      player.osd.closePanel();
      await settle(t, 20);

      final sleep = player.sleepTimer;
      for (var i = 0; i < sleep.stillWatchingAfter; i++) {
        sleep.autoAdvanced();
      }
      await settle(t, 24);
      expect(find.byKey(const ValueKey('still-watching')), findsOneWidget);
      await _frame(t, 'still-watching-$name');
      sleep
        ..stillWatching()
        ..set(SleepTimerOption.endOfItem);
      await player.engine.seek(const Duration(minutes: 11, seconds: 36));
      await settle(t, 4);
      expect(find.byKey(const ValueKey('sleep-warning')), findsOneWidget);
      await _frame(t, 'sleep-warning-$name');
      sleep.cancel();
      await _done(t);
    });
  }

  // Long words and large letters: Russian and Ukrainian, and text at 200 %.
  for (final (id, language, scale, ff, size, dpr) in const [
    ('ru-phone', 'ru', 1.0, FormFactor.phone, Size(390, 844), 2.0),
    ('uk-phone', 'uk', 1.0, FormFactor.phone, Size(360, 740), 2.0),
    ('ru-200-phone', 'ru', 2.0, FormFactor.phone, Size(390, 844), 2.0),
    ('ru-narrow', 'ru', 1.0, FormFactor.desktop, Size(760, 900), 1.0),
    ('uk-desktop', 'uk', 1.0, FormFactor.desktop, Size(1440, 900), 1.0),
    ('ru-200-desktop', 'ru', 2.0, FormFactor.desktop, Size(1440, 900), 1.0),
    ('ru-tv', 'ru', 1.0, FormFactor.tv, Size(960, 540), 2.0),
  ]) {
    film('words, $id', (t) async {
      setSurface(t, size, dpr: dpr);
      t.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final prefs = MemoryPreferences();
      await prefs.write(
        Preferences.searchHistory,
        '["тихая орбита над северным побережьем","маяк","coast"]',
      );
      final services = await _services(preferences: prefs);
      services.locale.value = Locale(language);
      Future<void> at(Section section) async {
        await t.pumpWidget(const SizedBox());
        await t.pumpWidget(testApp(services, formFactor: ff, section: section));
        await settle(t, 20);
        await _load(t);
      }

      await at(Section.search);
      await _frame(t, 'words-search-$id');
      final field = find.byType(TextField).hitTestable().first;
      await t.enterText(field, 'coper skii');
      await settle(t, 20);
      await _frame(t, 'words-nothing-$id');
      await t.enterText(field, 'the');
      await settle(t, 20);
      await _load(t);
      await _frame(t, 'words-best-$id');

      await at(Section.shows);
      await _open(t, 'Orchard Street');
      await _load(t);
      await _frame(t, 'words-show-$id');
      await _scroll(t, ShowDetailScreen, 9999);
      await _load(t);
      await _frame(t, 'words-show-end-$id');

      await at(Section.movies);
      await _reveal(t, 'Tears of Steel');
      final card = _card('Tears of Steel').hitTestable().first;
      ff == FormFactor.desktop
          ? await t.tapAt(t.getCenter(card), buttons: kSecondaryButton)
          : await t.longPress(card);
      await settle(t, 14);
      await _load(t);
      await _frame(t, 'words-menu-$id');
      final more = find.byKey(const ValueKey('item-menu-more'));
      await t.ensureVisible(more);
      await t.tap(more);
      await settle(t, 14);
      await _frame(t, 'words-menu-more-$id');

      await at(Section.movies);
      await _open(t, 'Tears of Steel');
      await t.tap(find.byKey(detailPlayKey));
      await settle(t, 8);
      await _load(t);
      final player = t.state<PlayerScreenState>(find.byType(PlayerScreen));
      for (final p in const [
        OsdPanel.settings,
        OsdPanel.subtitles,
        OsdPanel.sleepTimer,
      ]) {
        player.osd.openPanel(p);
        await settle(t, 10);
        await _frame(t, 'words-panel-${p.name}-$id');
      }
      expect(t.takeException(), isNull);
      await _done(t);
    });
  }
}

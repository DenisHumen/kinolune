// SPDX-License-Identifier: MPL-2.0
//
// The banner over Movies, TV Shows and Home, and the quick look (BUG-203):
// the pointer or the focus chooses the title, no window opens beside the
// poster, the trailer plays muted after 3 s, once, with a sound button;
// Space opens and closes the quick look; the grid fills the width and
// nothing covers the search and the filters.

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/integration/player.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/trailers/trailer_platform.dart';
import 'package:kinolune/trailers/trailer_settings.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

final _now = DateTime(2026, 12, 22, 12);

const _names = [
  'Arrival of the Night Train',
  'Blue Harbour',
  'Cold Lamp',
  'Distant Shore',
  'Empty Quarter',
  'Far from the Lighthouse Keeper of the North',
];

final _items = [
  for (final (i, n) in _names.indexed)
    LibraryItem(
      id: 'm-$i',
      kind: ItemKind.movie,
      title: n,
      year: 2010 + i,
      overview: 'A quiet story about a lighthouse and the people around it.',
      filePath: '/media/Movies/$n.mkv',
      durationMs: 100 * 60000,
      addedAt: _now.subtract(Duration(days: 60 + i)),
    ),
];

const _details = ItemDetails(
  genres: ['Drama', 'Mystery'],
  extras: [
    MediaExtra(
      title: 'Trailer',
      kind: MediaExtraKind.trailer,
      filePath: '/media/Movies/Trailers/t.mkv',
      durationMs: 90000,
    ),
  ],
);

class _Surface implements TrailerSurface {
  @override
  bool refused = false;

  _Surface(this.trailer, {required this.loop});
  final Trailer trailer;
  final bool loop;
  bool playing = false, disposed = false, muted = true;

  @override
  final ValueNotifier<bool> showing = ValueNotifier(false);
  @override
  final ValueNotifier<bool> failed = ValueNotifier(false);
  @override
  final ValueNotifier<bool> ended = ValueNotifier(false);

  @override
  Widget build(BuildContext context) =>
      const ColoredBox(key: ValueKey('fake-video'), color: Color(0xFF2A4A6A));

  @override
  Future<void> play() async => showing.value = playing = true;
  @override
  Future<void> pause() async => playing = false;
  @override
  Future<void> setMuted(bool m) async => muted = m;
  @override
  Future<void> dispose() async => disposed = true;
}

class _Platform extends TrailerPlatform {
  final surfaces = <_Surface>[];

  @override
  bool get webEmbed => true;
  @override
  Future<bool> powerSaving() async => false;
  @override
  Future<bool> metered() async => false;
  @override
  TrailerSurface? surface(
    Trailer trailer, {
    required bool muted,
    required bool loop,
    required PlayerEngineFactory engines,
    String language = 'en',
  }) {
    expect(muted, isTrue);
    final s = _Surface(trailer, loop: loop);
    surfaces.add(s);
    return s;
  }
}

late _Platform _platform;

Future<AppServices> _services({Map<String, String> prefs = const {}}) async {
  final lib = FakeLibrary.items(
    _items,
    details: {'m-1': _details, 'm-2': _details},
  );
  lib.onlineTrailers['m-3'] = const Trailer(
    source: TrailerSource.youtube,
    url: 'https://www.youtube.com/watch?v=abcdefghijk',
    videoKey: 'abcdefghijk',
    name: 'Official Trailer',
    language: 'en',
  );
  final s = AppServices(
    library: lib,
    secureStore: MemorySecureStore(),
    preferences: MemoryPreferences()..values.addAll(prefs),
    playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    clock: () => _now,
  );
  await s.init();
  return s;
}

const _banner = ValueKey('library-banner');
const _sound = ValueKey('title-banner-sound');
const _quickLook = ValueKey('quick-look');
Finder _bannerOf(int i) => find.byKey(ValueKey('library-banner-m-$i'));
Finder _poster(int i) =>
    find.byWidgetPredicate((w) => w is PosterCard && w.item.id == 'm-$i');

Future<TestGesture> _open(
  WidgetTester t, {
  Size size = const Size(1280, 800),
  FormFactor ff = FormFactor.desktop,
  Section section = Section.movies,
  Map<String, String> prefs = const {},
}) async {
  FocusManager.instance.highlightStrategy =
      FocusHighlightStrategy.alwaysTraditional;
  addTearDown(
    () => FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.automatic,
  );
  setSurface(t, size, dpr: ff == FormFactor.tv ? 2 : 1);
  await t.pumpWidget(
    testApp(
      await _services(prefs: prefs),
      formFactor: ff,
      section: section,
    ),
  );
  await settle(t, 10);
  final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: Offset.zero);
  addTearDown(mouse.removePointer);
  return mouse;
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

Future<void> _focus(WidgetTester t, int i) async {
  Focus.of(
    t.element(
      find
          .descendant(of: _poster(i), matching: find.byType(AnimatedScale))
          .first,
    ),
  ).requestFocus();
  await settle(t, 5);
}

void main() {
  setUpAll(loadAppFonts);
  setUp(() => TrailerPlatform.instance = _platform = _Platform());
  tearDown(() => TrailerPlatform.instance = TrailerPlatform());

  testWidgets('the pointer chooses the title of the banner; no window opens, '
      'the trailer plays muted, once', (t) async {
    final mouse = await _open(t);
    expect(_bannerOf(0), findsOneWidget);
    await mouse.moveTo(t.getCenter(_poster(1)));
    await settle(t, 5);
    expect(_bannerOf(1), findsOneWidget);
    expect(find.textContaining('Drama, Mystery'), findsOneWidget);
    // Before 3 s nothing is even prepared.
    expect(_platform.surfaces, isEmpty);
    await settle(t, 40);
    await capture(t, 'desktop_hover');
    expect(find.byKey(const ValueKey('card-preview')), findsNothing);
    final s = _platform.surfaces.single;
    expect((s.playing, s.muted, s.loop), (true, true, false));
    expect(find.byKey(const ValueKey('fake-video')), findsOneWidget);

    await t.tap(find.byKey(_sound));
    await settle(t, 2);
    expect(s.muted, isFalse);

    // It has ended: the banner with its picture stays, without the video.
    s.ended.value = true;
    await settle(t, 3);
    expect(s.playing, isFalse);
    expect(_bannerOf(1), findsOneWidget);
    expect(find.byKey(const ValueKey('fake-video')), findsNothing);
    expect(find.byKey(_sound), findsNothing);

    // Another title: its own trailer, the old one is let go.
    await mouse.moveTo(t.getCenter(_poster(2)));
    await settle(t, 45);
    expect(s.disposed, isTrue);
    expect(_platform.surfaces.last.playing, isTrue);
    // Off the posters the choice stays.
    await mouse.moveTo(const Offset(1270, 790));
    await settle(t, 5);
    expect(_bannerOf(2), findsOneWidget);
    await _close(t);
    expect(_platform.surfaces.last.disposed, isTrue);
  });

  testWidgets('passing over posters and the first title start no trailer', (
    t,
  ) async {
    final mouse = await _open(t);
    await settle(t, 45);
    expect(_platform.surfaces, isEmpty);
    await mouse.moveTo(t.getCenter(_poster(1)));
    await t.pump(const Duration(milliseconds: 60));
    await mouse.moveTo(t.getCenter(_poster(4)));
    await settle(t, 45);
    expect(_bannerOf(4), findsOneWidget);
    expect(_platform.surfaces, isEmpty);
    await _close(t);
  });

  testWidgets('«never» in the settings: the banner without a trailer', (
    t,
  ) async {
    final mouse = await _open(
      t,
      prefs: {TrailerSettings.autoplayKey: TrailerAutoplay.never.name},
    );
    await mouse.moveTo(t.getCenter(_poster(1)));
    await settle(t, 45);
    expect(_bannerOf(1), findsOneWidget);
    expect(_platform.surfaces, isEmpty);
    await _close(t);
  });

  testWidgets('an online trailer: a frame nothing covers', (t) async {
    final mouse = await _open(t);
    await mouse.moveTo(t.getCenter(_poster(3)));
    await settle(t, 45);
    final frame = t.getRect(find.byKey(const ValueKey('trailer-frame')));
    final banner = t.getRect(find.byKey(_banner));
    await capture(t, 'desktop_online');
    expect(frame.width / frame.height, closeTo(16 / 9, .01));
    expect(banner.contains(frame.topLeft), isTrue);
    expect(frame.bottom, lessThanOrEqualTo(banner.bottom));
    for (final f in [
      _bannerOf(3),
      find.byKey(_sound),
      find.byKey(const ValueKey('library-banner-play')),
      find.byKey(const ValueKey('library-banner-details')),
    ]) {
      expect(t.getRect(f).overlaps(frame), isFalse, reason: '$f');
    }
    await _close(t);
  });

  testWidgets('Space opens and closes the quick look, Esc closes, Enter '
      'opens the page', (t) async {
    final mouse = await _open(t);
    // Under the pointer, nothing focused.
    await mouse.moveTo(t.getCenter(_poster(1)));
    await settle(t, 3);
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    await settle(t, 6);
    expect(find.byKey(_quickLook), findsOneWidget);
    expect(find.byType(MovieDetailScreen), findsNothing);
    await capture(t, 'desktop_quick_look');
    final box = t.getRect(find.byKey(_quickLook));
    expect(box.center.dx, closeTo(640, 1));
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    await settle(t, 6);
    expect(find.byKey(_quickLook), findsNothing);

    // In the focus.
    await mouse.moveTo(const Offset(1270, 790));
    await _focus(t, 2);
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    await settle(t, 6);
    expect(
      find.descendant(
        of: find.byKey(_quickLook),
        matching: find.text(_names[2]),
      ),
      findsOneWidget,
    );
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 6);
    expect(find.byKey(_quickLook), findsNothing);
    expect(find.byType(MovieDetailScreen), findsNothing);
    await _focus(t, 2);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(t, 6);
    expect(find.byType(MovieDetailScreen), findsOneWidget);
    await _close(t);
  });

  testWidgets('Space in the search field is a space', (t) async {
    final mouse = await _open(t);
    await openLibrarySearch(t);
    await mouse.moveTo(t.getCenter(_poster(1)));
    await settle(t, 3);
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    await settle(t, 6);
    expect(find.byKey(_quickLook), findsNothing);
    await _close(t);
  });

  for (final width in const [1024.0, 1280.0, 1600.0, 1920.0, 2560.0]) {
    testWidgets('the grid fills a window of $width', (t) async {
      final mouse = await _open(t, size: Size(width, 900));
      await mouse.moveTo(t.getCenter(_poster(0)));
      await settle(t, 40);
      final grid = t
          .renderObject<RenderSliverGrid>(find.byType(SliverGrid))
          .constraints
          .crossAxisExtent;
      final first = t.getRect(_poster(0));
      final second = t.getRect(_poster(1));
      final column = second.left - first.left;
      final columns = (grid / column).round();
      final filled = columns * column - (column - first.width);
      expect(grid - filled, lessThan(column / 2));
      // The search and the filters are under the banner, over the posters.
      final banner = t.getRect(find.byKey(_banner));
      final search = t.getRect(
        find.byKey(const ValueKey('library-open-search')),
      );
      expect(search.top, greaterThan(banner.bottom));
      expect(search.bottom, lessThan(first.top));
      // A row of posters is on the first screen.
      expect(first.top + first.height * .5, lessThan(900));
      await capture(t, 'desktop_${width.toInt()}');
      expect(t.takeException(), isNull);
      await _close(t);
    });
  }

  testWidgets('a long name takes two lines', (t) async {
    await _open(t, size: const Size(1920, 1080));
    final style = find.descendant(
      of: _poster(5),
      matching: find.text(_names[5]),
    );
    final long = t.getSize(style.last);
    final short = t.getSize(
      find.descendant(of: _poster(2), matching: find.text(_names[2])).last,
    );
    expect(long.height, closeTo(short.height * 2, 1));
    await _close(t);
  });

  testWidgets('TV: the focused title is the banner, which stays on top', (
    t,
  ) async {
    await _open(t, size: const Size(960, 540), ff: FormFactor.tv);
    final before = t.getRect(find.byKey(_banner));
    await capture(t, 'tv_first');
    // Down from the menu and the filters lands on a poster under them.
    await pressKey(t, LogicalKeyboardKey.arrowDown, times: 2);
    await pressKey(t, LogicalKeyboardKey.arrowLeft, times: 8);
    await pressKey(t, LogicalKeyboardKey.arrowRight, times: 2);
    await settle(t, 45);
    await capture(t, 'tv_focus');
    expect(_bannerOf(2), findsOneWidget);
    expect(find.byKey(const ValueKey('card-preview')), findsNothing);
    expect(_platform.surfaces.single.playing, isTrue);
    final banner = t.getRect(find.byKey(_banner));
    expect(banner, before);
    final poster = t.getRect(_poster(2));
    // With its name and lifted edges.
    expect(poster.top, greaterThan(banner.bottom + 8));
    expect(poster.bottom, lessThan(540 - 8));
    await _close(t);
  });

  testWidgets('Home: the pointer over a poster chooses the banner', (t) async {
    final mouse = await _open(
      t,
      size: const Size(1280, 1100),
      section: Section.home,
    );
    final card = find.descendant(
      of: find.byKey(const ValueKey('home-shelf-recent')),
      matching: _poster(1),
    );
    await mouse.moveTo(t.getCenter(card));
    await settle(t, 45);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('home-hero')),
        matching: find.text(_names[1]),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('card-preview')), findsNothing);
    expect(_platform.surfaces.single.playing, isTrue);
    await _close(t);
  });

  testWidgets('phone: no banner over the library', (t) async {
    await _open(t, size: const Size(390, 844), ff: FormFactor.phone);
    expect(find.byKey(_banner), findsNothing);
    await _close(t);
  });
}

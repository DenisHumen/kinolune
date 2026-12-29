// SPDX-License-Identifier: MPL-2.0
//
// Trailer banner (UI-036, ADR-0100): muted autoplay after ~1.5 s, pauses
// (scrolled away, app in the background, TV focus away, covered by the full
// screen), «вверх» on the TV remote → full screen → «Назад» to the same
// place, «никогда» and internet trailers off, the online trailer's frame
// that nothing covers, and the embed page. The WebView and the player are
// replaced by fake surfaces ([TrailerPlatform.instance]). With
// KINOLUNE_SCREENSHOTS_DIR set the frames are saved:
//   KINOLUNE_SCREENSHOTS_DIR=$PWD/../../../docs/screenshots/progress/ui-036 \
//     flutter test test/trailers_test.dart

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/integration/player.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/detail_actions.dart'
    show DetailMoreButton, detailMoreKey;
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/trailers/trailer_banner.dart';
import 'package:kinolune/trailers/trailer_controller.dart';
import 'package:kinolune/trailers/trailer_platform.dart';
import 'package:kinolune/trailers/trailer_preparer.dart';
import 'package:kinolune/trailers/trailer_settings.dart';
import 'package:kinolune/widgets/artwork.dart' show kDemoArtScheme;
import 'package:kinolune/widgets/focusable.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

final _now = DateTime(2026, 11, 17, 20);

LibraryItem _movie(String id, String title, {int? tmdb}) => LibraryItem(
  id: id,
  kind: ItemKind.movie,
  title: title,
  year: 2016,
  overview: 'A linguist is recruited to talk to visitors.',
  filePath: '/media/Movies/$title/$title.mkv',
  durationMs: 116 * 60000,
  addedAt: _now,
  tmdbId: tmdb,
);

final _own = _movie('m-own', 'Arrival');
final _online = _movie('m-online', 'Dune', tmdb: 438631);

const _ownDetails = ItemDetails(
  genres: ['Drama'],
  credits: [
    CreditPerson(name: 'Ann Example', character: 'Louise'),
    CreditPerson(name: 'Bob Example', character: 'Ian'),
  ],
  extras: [
    MediaExtra(
      title: 'Arrival Trailer',
      kind: MediaExtraKind.trailer,
      filePath: '/media/Movies/Arrival/Trailers/Arrival Trailer.mkv',
      durationMs: 150000,
    ),
  ],
);

const _youtube = Trailer(
  source: TrailerSource.youtube,
  url: 'https://www.youtube.com/watch?v=abcdefghijk',
  videoKey: 'abcdefghijk',
  name: 'Official Trailer',
  language: 'en',
);

class _FakeSurface implements TrailerSurface {
  @override
  bool refused = false;

  _FakeSurface(this.trailer, {required this.muted, this.silent = false});
  final bool silent;

  final Trailer trailer;
  final bool muted;
  bool playing = false;
  bool disposed = false;
  int pauses = 0;

  @override
  final ValueNotifier<bool> showing = ValueNotifier(false);
  @override
  final ValueNotifier<bool> failed = ValueNotifier(false);
  @override
  final ValueNotifier<bool> ended = ValueNotifier(false);

  @override
  Future<void> setMuted(bool muted) async {}

  @override
  Widget build(BuildContext context) => ColoredBox(
    key: ValueKey(muted ? 'fake-banner-video' : 'fake-full-video'),
    color: const Color(0xFF2A4A6A),
  );

  @override
  Future<void> play() async {
    playing = true;
    showing.value = !silent;
  }

  @override
  Future<void> pause() async {
    playing = false;
    pauses++;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    playing = false;
  }
}

class _FakePlatform extends TrailerPlatform {
  final surfaces = <_FakeSurface>[];
  final opened = <Uri>[];
  bool web = true;
  bool saver = false;

  /// Online players never get to a picture.
  bool silent = false;

  @override
  bool get webEmbed => web;

  @override
  Future<bool> powerSaving() async => saver;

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
    if (trailer.source.online && !web) return null;
    final s = _FakeSurface(trailer, muted: muted, silent: silent);
    surfaces.add(s);
    return s;
  }

  @override
  Future<bool> openExternal(Uri url) async {
    opened.add(url);
    return true;
  }

  _FakeSurface? get banner => surfaces.where((s) => s.muted).lastOrNull;
}

late _FakePlatform _platform;

Future<(AppServices, FakeLibrary)> _services({
  Map<String, String> prefs = const {},
  PlayerEngineFactory? engines,
  FakeProfiles? profiles,
}) async {
  final lib = FakeLibrary.items(
    [_own, _online],
    details: {'m-own': _ownDetails},
  );
  lib.onlineTrailers['m-online'] = _youtube;
  final p = MemoryPreferences()..values.addAll(prefs);
  final s = AppServices(
    library: lib,
    secureStore: MemorySecureStore(),
    preferences: p,
    profileStore: profiles,
    playerEngineFactory: engines ?? ({bool video = true}) => FakePlayerEngine(),
    clock: () => _now,
  );
  await s.init();
  return (s, lib);
}

Future<void> _open(
  WidgetTester t,
  AppServices s,
  String title, {
  FormFactor ff = FormFactor.desktop,
  Size size = const Size(1280, 800),
}) async {
  setSurface(t, size);
  await t.pumpWidget(testApp(s, formFactor: ff, section: Section.movies));
  await settle(t, 10);
  await tapPoster(t, title);
  // Less than the autoplay delay.
  await settle(t, 5);
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

/// The Android back button / the TV remote's «Назад».
Future<void> _systemBack(WidgetTester t) async {
  await t.binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/navigation',
    const JSONMethodCodec().encodeMethodCall(const MethodCall('popRoute')),
    (_) {},
  );
  await settle(t, 6);
}

KButton? _focusedButton() => FocusManager.instance.primaryFocus?.context
    ?.findAncestorWidgetOfExactType<KButton>();

ScrollPosition _pageScroll(WidgetTester t) => t
    .state<ScrollableState>(
      find
          .descendant(
            of: find.byType(MovieDetailScreen),
            matching: find.byType(Scrollable),
          )
          .first,
    )
    .position;

void main() {
  setUp(() {
    _platform = _FakePlatform();
    TrailerPlatform.instance = _platform;
  });
  tearDown(() => TrailerPlatform.instance = TrailerPlatform());

  group('settings', () {
    test('defaults: always, internet on; stored as names', () async {
      final p = MemoryPreferences();
      var s = await TrailerSettings.read(p);
      expect(s.autoplay, TrailerAutoplay.always);
      expect(s.internet, isTrue);
      await TrailerSettings.writeAutoplay(p, TrailerAutoplay.wifiOnly);
      await TrailerSettings.writeInternet(p, false);
      s = await TrailerSettings.read(p);
      expect(s.autoplay, TrailerAutoplay.wifiOnly);
      expect(s.internet, isFalse);
      await TrailerSettings.writeAutoplay(p, TrailerAutoplay.always);
      await TrailerSettings.writeInternet(p, true);
      expect(p.values, isEmpty);
      expect(TrailerAutoplay.parse('bogus'), TrailerAutoplay.always);
    });
  });

  group('embed page', () {
    test('YouTube through youtube-nocookie, no download, escaped', () {
      final html = trailerEmbedHtml(
        TrailerSource.youtube,
        'abcdefghijk',
        muted: true,
        loop: true,
        language: 'ru-RU',
      );
      expect(html, contains("host: 'https://www.youtube-nocookie.com'"));
      expect(html, contains('https://www.youtube.com/iframe_api'));
      expect(html, contains('"key":"abcdefghijk"'));
      expect(html, contains('"muted":true'));
      expect(html, isNot(contains('googlevideo')));
      // A hostile id cannot close the script element.
      final evil = trailerEmbedHtml(
        TrailerSource.youtube,
        '</script><script>x',
        muted: false,
        loop: false,
      );
      expect(evil, isNot(contains('</script><script>x')));
    });

    test('Vimeo in its own player, muted background mode', () {
      final html = trailerEmbedHtml(
        TrailerSource.vimeo,
        '123456789',
        muted: true,
        loop: true,
      );
      expect(html, contains('https://player.vimeo.com/video/'));
      expect(html, contains('"site":"vimeo"'));
    });
  });

  testWidgets('own trailer: muted autoplay once the page has opened', (
    t,
  ) async {
    final (s, _) = await _services();
    await _open(t, s, 'Arrival');
    expect(find.byKey(trailerButtonKey), findsOneWidget);
    await settle(t, 12);
    final banner = _platform.banner!;
    expect(banner.muted, isTrue);
    expect(banner.playing, isTrue);
    expect(banner.trailer.source, TrailerSource.file);
    expect(find.byKey(const ValueKey('fake-banner-video')), findsOneWidget);
    await capture(t, 'banner_own_trailer_desktop');
    await _close(t);
    expect(banner.disposed, isTrue);
  });

  testWidgets('pauses when scrolled away and in the background', (t) async {
    final (s, _) = await _services();
    await _open(t, s, 'Arrival');
    await settle(t, 12);
    final banner = _platform.banner!;
    expect(banner.playing, isTrue);

    _pageScroll(t).jumpTo(700);
    await settle(t, 2);
    expect(banner.playing, isFalse, reason: 'scrolled away');
    _pageScroll(t).jumpTo(0);
    await settle(t, 2);
    expect(banner.playing, isTrue);

    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await settle(t, 2);
    expect(banner.playing, isFalse, reason: 'app in the background');
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(t, 2);
    expect(banner.playing, isTrue);

    // BUG-263: a Mac's window is closed, the app stays.
    final closed = SystemPip.instance.windowClosed;
    addTearDown(() => closed.value = false);
    closed.value = true;
    expect(banner.playing, isFalse, reason: 'no window');
    closed.value = false;
    expect(banner.playing, isTrue);
    await _close(t);
  });

  // BUG-270: the shell keeps the page alive behind the other section.
  testWidgets('pauses while another section of the shell is open', (t) async {
    final (s, _) = await _services();
    await _open(t, s, 'Arrival');
    await settle(t, 12);
    final banner = _platform.banner!;
    expect(banner.playing, isTrue);

    Future<void> section(String name) async {
      await t.tap(find.text(name).first);
      await settle(t, 6);
    }

    // DSN-053: the sections stand in words on the bar, Settings as a sign.
    await section('Music');
    expect(find.byType(MovieDetailScreen), findsNothing);
    expect(banner.playing, isFalse, reason: 'another section is open');
    await section('Movies');
    expect(find.byType(MovieDetailScreen), findsOneWidget);
    expect(banner.playing, isTrue);
    await _close(t);
  });

  testWidgets('Battery Saver and reduce motion: no autoplay', (t) async {
    _platform.saver = true;
    final (s, _) = await _services();
    await _open(t, s, 'Arrival');
    await settle(t, 20);
    expect(_platform.surfaces, isEmpty);
    expect(find.byKey(trailerButtonKey), findsOneWidget);
    await _close(t);

    _platform.saver = false;
    t.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final (s2, _) = await _services();
    await _open(t, s2, 'Arrival');
    await settle(t, 20);
    expect(_platform.surfaces, isEmpty, reason: 'reduce motion');
    await _close(t);
  });

  // BUG-385: the icon that stands in for a missing picture wandered over the
  // title.
  testWidgets('only a picture drifts behind the title', (t) async {
    double scale() => t
        .widget<Transform>(find.byKey(const ValueKey('trailer-live-backdrop')))
        .transform
        .storage[0];
    for (final (title, poster) in [
      ('Plain Film', null),
      ('Drawn Film', '${kDemoArtScheme}drawn'),
    ]) {
      final s = AppServices(
        library: FakeLibrary.items([
          LibraryItem(
            id: 'm-art',
            kind: ItemKind.movie,
            title: title,
            year: 2001,
            posterUrl: poster,
            filePath: '/media/Movies/film.mkv',
            addedAt: _now,
          ),
        ]),
        secureStore: MemorySecureStore(),
        playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
        clock: () => _now,
      );
      await s.init();
      await _open(
        t,
        s,
        title,
        ff: FormFactor.phone,
        size: const Size(390, 844),
      );
      await t.pump(const Duration(seconds: 12));
      expect(scale() > 1.001, poster != null, reason: title);
      await _close(t);
    }
  });

  testWidgets('«никогда»: no autoplay, the button still plays it', (t) async {
    final (s, _) = await _services(
      prefs: {TrailerSettings.autoplayKey: TrailerAutoplay.never.name},
    );
    await _open(t, s, 'Dune');
    await settle(t, 20);
    expect(_platform.surfaces, isEmpty);
    expect(find.byKey(const ValueKey('trailer-live-backdrop')), findsOneWidget);
    await t.tap(find.byKey(trailerButtonKey));
    await settle(t, 6);
    expect(find.byType(TrailerFullScreen), findsOneWidget);
    final full = _platform.surfaces.single;
    expect(full.muted, isFalse, reason: 'full screen has sound');
    expect(full.playing, isTrue);
    await capture(t, 'full_screen_online');
    // BUG-263: a Mac's window was closed, the app stays.
    SystemPip.instance.dismissals.value++;
    expect(full.playing, isFalse);
    // BUG-140: Esc on a computer goes back to the page.
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 6);
    expect(find.byType(TrailerFullScreen), findsNothing);
    expect(find.byKey(detailPlayKey), findsOneWidget);
    await _close(t);
  });

  testWidgets('internet trailers off: the core is asked without internet', (
    t,
  ) async {
    final (s, lib) = await _services(
      prefs: {TrailerSettings.internetKey: 'false'},
    );
    await _open(t, s, 'Dune');
    await settle(t, 20);
    expect(lib.trailerRequests, [('m-online', false)]);
    expect(find.byKey(trailerButtonKey), findsNothing);
    expect(_platform.surfaces, isEmpty);
    await _close(t);
  });

  for (final (what, profile, asked) in [
    (
      'a restricted profile: the core is asked without internet',
      const LibraryProfile(
        id: 1,
        syncId: 'kid',
        name: 'Kid',
        maxAge: 12,
        isRestricted: true,
      ),
      [('m-online', false)],
    ),
    (
      'a profile without artwork: no trailer at all',
      const LibraryProfile(
        id: 1,
        syncId: 'kid',
        name: 'Kid',
        hideArtwork: true,
        isRestricted: true,
      ),
      <(String, bool)>[],
    ),
  ]) {
    testWidgets('$what (BUG-297)', (t) async {
      final (s, lib) = await _services(
        profiles: FakeProfiles(profiles: [profile]),
      );
      expect(s.profileControl.restricted, isTrue);
      await _open(t, s, 'Dune');
      await settle(t, 20);
      expect(lib.trailerRequests, asked);
      expect(find.byKey(trailerButtonKey), findsNothing);
      expect(_platform.surfaces, isEmpty);
      await _close(t);
    });
  }

  testWidgets('online trailer plays in a frame nothing covers', (t) async {
    final (s, _) = await _services();
    await _open(t, s, 'Dune');
    await settle(t, 12);
    final banner = _platform.banner!;
    expect(banner.trailer.source, TrailerSource.youtube);
    expect(banner.playing, isTrue);
    final frame = t.getRect(find.byKey(const ValueKey('trailer-frame')));
    expect(frame.height, greaterThanOrEqualTo(trailerFrameMinHeight));
    expect(frame.width / frame.height, closeTo(16 / 9, .01));
    // BUG-138: whole on the page, to the right of the sidebar.
    expect(frame.right, lessThan(1280));
    for (final f in [
      find.byKey(detailPlayKey),
      find.byKey(trailerButtonKey),
      find.byKey(const ValueKey('detail-title')),
      find.byKey(const ValueKey('detail-meta')),
    ]) {
      if (f.evaluate().isEmpty) continue;
      expect(
        frame.overlaps(t.getRect(f)),
        isFalse,
        reason: '$f must not cover the player',
      );
    }
    await capture(t, 'banner_online_frame_desktop');
    // DSN-047: a paused video gives the page back to its artwork.
    double opacity() => t
        .widget<AnimatedOpacity>(
          find.byKey(const ValueKey('trailer-frame-fade')),
        )
        .opacity;
    expect(opacity(), 1);
    banner.showing.value = false;
    await t.pump();
    expect(opacity(), lessThan(.05));
    banner.showing.value = true;
    await t.pump();
    expect(opacity(), 1);
    await _close(t);
  });

  // UI-074: the frame is on the page before the video, with the picture of
  // the title; a tap on it opens the trailer.
  testWidgets('the frame stands on the page from the start', (t) async {
    final (s, _) = await _services();
    _platform.silent = true;
    await _open(t, s, 'Dune');
    final poster = find.byKey(const ValueKey('trailer-frame-poster'));
    expect(poster, findsOneWidget);
    await settle(t, 12);
    expect(_platform.banner!.playing, isTrue);
    // The player has not shown anything yet: still the picture.
    expect(
      t
          .widget<AnimatedOpacity>(
            find.byKey(const ValueKey('trailer-frame-fade')),
          )
          .opacity,
      lessThan(.05),
    );
    await t.tap(poster);
    await settle(t, 6);
    expect(find.byType(TrailerFullScreen), findsOneWidget);
    await _close(t);
  });

  testWidgets('trailers are picked ahead of time, in batches', (t) async {
    final (s, lib) = await _services();
    s.locale.value = const Locale('ru');
    lib.trailerBatches.addAll([40, 3]);
    final p = TrailerPreparer(s)..start();
    await t.pump(const Duration(seconds: 10));
    expect(lib.preparedLanguages, isEmpty, reason: 'waits for a quiet time');
    await t.pump(const Duration(seconds: 6));
    await t.pump(const Duration(seconds: 2));
    await t.pump(const Duration(seconds: 2));
    expect(lib.preparedLanguages, ['ru', 'ru', 'ru']);
    p.stop();
    await t.pump(const Duration(minutes: 5));
    expect(lib.preparedLanguages, hasLength(3));
  });

  testWidgets('internet trailers off: nothing is asked', (t) async {
    final (s, lib) = await _services(
      prefs: {TrailerSettings.internetKey: 'false'},
    );
    final p = TrailerPreparer(s)..start();
    await t.pump(const Duration(seconds: 20));
    expect(lib.preparedLanguages, isEmpty);
    p.stop();
  });

  // UI-054: without a web view the online video is not offered at all —
  // no button, nothing opened outside the app; the backdrop moves.
  testWidgets('no WebView: no online trailer is offered', (t) async {
    _platform.web = false;
    final (s, _) = await _services();
    await _open(t, s, 'Dune');
    await settle(t, 12);
    expect(_platform.surfaces, isEmpty);
    expect(find.byKey(const ValueKey('trailer-live-backdrop')), findsOneWidget);
    expect(find.byKey(trailerButtonKey), findsNothing);
    expect(_platform.opened, isEmpty);
    await _close(t);
  });

  testWidgets('TV: focus on Play, «вверх» → full screen → «Назад» back', (
    t,
  ) async {
    final (s, _) = await _services();
    await _open(t, s, 'Dune', ff: FormFactor.tv, size: const Size(960, 540));
    expect(_focusedButton()?.key, detailPlayKey);
    await settle(t, 12);
    final banner = _platform.banner;
    await capture(t, 'banner_online_tv');
    final offset = _pageScroll(t).pixels;

    await pressKey(t, LogicalKeyboardKey.arrowUp);
    expect(find.byType(TrailerFullScreen), findsOneWidget);
    final full = _platform.surfaces.firstWhere((x) => !x.muted);
    expect(full.playing, isTrue);
    if (banner != null) {
      expect(banner.playing, isFalse, reason: 'covered by the full screen');
    }

    await _systemBack(t);
    expect(find.byType(TrailerFullScreen), findsNothing);
    expect(full.disposed, isTrue);
    expect(_focusedButton()?.key, detailPlayKey, reason: 'same place');
    expect(_pageScroll(t).pixels, offset);
    if (banner != null) expect(banner.playing, isTrue);
    await _close(t);
  });

  testWidgets('TV: own trailer full screen in the player; back returns', (
    t,
  ) async {
    final (s, _) = await _services();
    await _open(t, s, 'Arrival', ff: FormFactor.tv, size: const Size(960, 540));
    await settle(t, 12);
    final banner = _platform.banner!;
    expect(banner.playing, isTrue);
    await capture(t, 'banner_own_trailer_tv');

    // Focus moves down out of the top part: the banner pauses.
    await pressKey(t, LogicalKeyboardKey.arrowDown, times: 3);
    expect(banner.playing, isFalse, reason: 'focus left the top');
    // Back up to Play, one row at a time («вверх» on Play itself would
    // open the trailer).
    for (var i = 0; i < 6 && _focusedButton()?.key != detailPlayKey; i++) {
      await pressKey(t, LogicalKeyboardKey.arrowUp);
    }
    expect(_focusedButton()?.key, detailPlayKey);
    expect(find.byType(PlayerScreen), findsNothing);
    expect(banner.playing, isTrue);

    await pressKey(t, LogicalKeyboardKey.arrowUp);
    expect(find.byType(PlayerScreen), findsOneWidget);
    expect(banner.playing, isFalse);
    await _systemBack(t);
    expect(find.byType(PlayerScreen), findsNothing);
    expect(_focusedButton()?.key, detailPlayKey);
    await _close(t);
  });

  testWidgets('phone: a tap on the banner opens the trailer', (t) async {
    final (s, _) = await _services();
    await _open(
      t,
      s,
      'Arrival',
      ff: FormFactor.phone,
      size: const Size(390, 844),
    );
    await settle(t, 12);
    await capture(t, 'banner_own_trailer_phone');
    await t.tapAt(const Offset(300, 120));
    await settle(t, 6);
    expect(find.byType(PlayerScreen), findsOneWidget);
    await _close(t);
  });

  // UI-036: the site's end screen with other videos never stays.
  testWidgets('the end of the full screen returns to the page', (t) async {
    final (s, _) = await _services();
    await _open(t, s, 'Dune', ff: FormFactor.tv, size: const Size(960, 540));
    await settle(t, 12);
    final offset = _pageScroll(t).pixels;
    await pressKey(t, LogicalKeyboardKey.arrowUp);
    final full = _platform.surfaces.firstWhere((x) => !x.muted);
    full.ended.value = true;
    await settle(t, 6);
    expect(find.byType(TrailerFullScreen), findsNothing);
    expect(full.disposed, isTrue);
    expect(_focusedButton()?.key, detailPlayKey, reason: 'same place');
    expect(_pageScroll(t).pixels, offset);
    await _close(t);
  });

  testWidgets('the end of an own trailer returns to the page', (t) async {
    late FakePlayerEngine engine;
    final (s, _) = await _services(
      engines: ({bool video = true}) => engine = FakePlayerEngine(),
    );
    await _open(t, s, 'Arrival');
    await settle(t, 12);
    await t.tap(find.byKey(trailerButtonKey));
    await settle(t, 6);
    expect(find.byType(PlayerScreen), findsOneWidget);
    engine.emit(
      (state) => state.copyWith(
        duration: const Duration(seconds: 150),
        position: const Duration(seconds: 150),
        playing: false,
        completed: true,
      ),
    );
    await settle(t, 6);
    expect(find.byType(PlayerScreen), findsNothing);
    expect(find.byKey(detailPlayKey), findsOneWidget);
    await _close(t);
  });

  testWidgets('a video that may not be embedded gives way to the next', (
    t,
  ) async {
    const second = Trailer(
      source: TrailerSource.youtube,
      url: 'https://www.youtube.com/watch?v=lmnopqrstuv',
      videoKey: 'lmnopqrstuv',
      name: 'Teaser',
    );
    final (s, lib) = await _services();
    lib.nextTrailers['m-online'] = [second];
    await _open(t, s, 'Dune');
    await settle(t, 12);
    final first = _platform.banner!;
    first.refused = true;
    first.failed.value = true;
    await settle(t, 6);
    expect(lib.refusedTrailers, ['abcdefghijk']);
    expect(first.disposed, isTrue);
    expect(_platform.banner!.trailer.videoKey, 'lmnopqrstuv');
    expect(_platform.banner!.playing, isTrue);

    // That one is refused full screen: none is left, so no button either.
    await t.tap(find.byKey(trailerButtonKey));
    await settle(t, 6);
    final full = _platform.surfaces.firstWhere((x) => !x.muted);
    full.refused = true;
    full.failed.value = true;
    await settle(t, 6);
    expect(lib.refusedTrailers, ['abcdefghijk', 'lmnopqrstuv']);
    expect(find.byType(TrailerFullScreen), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 6);
    expect(find.byKey(trailerButtonKey), findsNothing);
    expect(find.byKey(const ValueKey('trailer-live-backdrop')), findsOneWidget);
    expect(_platform.opened, isEmpty);
    await _close(t);
  });

  group('the language of the trailer (DSN-019)', () {
    const russian = Trailer(
      source: TrailerSource.youtube,
      videoKey: 'ruTrailer01',
      language: 'ru',
    );
    const japanese = Trailer(
      source: TrailerSource.youtube,
      videoKey: 'jaTrailer01',
      language: 'ja',
    );
    final entry = find.byKey(trailerLanguageKey);

    test('kept per title; the usual one leaves nothing behind', () async {
      final p = MemoryPreferences();
      final a = _movie('1', 'A', tmdb: 10);
      final b = _movie('2', 'B', tmdb: 20);
      expect(await TrailerSettings.readLanguage(p, a), isNull);
      await TrailerSettings.writeLanguage(p, a, 'ja');
      await TrailerSettings.writeLanguage(p, b, 'ru');
      expect(await TrailerSettings.readLanguage(p, a), 'ja');
      expect(await TrailerSettings.readLanguage(p, b), 'ru');
      await TrailerSettings.writeLanguage(p, a, null);
      expect(await TrailerSettings.readLanguage(p, a), isNull);
      await TrailerSettings.writeLanguage(p, b, null);
      expect(p.values, isEmpty);
      for (final broken in ['[]', 'ja', '{"a": 1}']) {
        p.values[TrailerSettings.languagesKey] = broken;
        expect(await TrailerSettings.readLanguage(p, a), isNull);
      }
    });

    test('belongs to the film, not to its row in the library', () async {
      final p = MemoryPreferences();
      await TrailerSettings.writeLanguage(p, _movie('1', 'A', tmdb: 10), 'ja');
      // The library made anew: the rows are given out in another order.
      Future<String?> read(LibraryItem i) => TrailerSettings.readLanguage(p, i);
      expect(await read(_movie('7', 'A', tmdb: 10)), 'ja');
      expect(await read(_movie('1', 'B', tmdb: 20)), isNull);
      expect(await read(_movie('1', 'C')), isNull);
      // A show may have the number of a film.
      const show = LibraryItem(
        id: '1',
        kind: ItemKind.show,
        title: 'A',
        filePath: '',
        tmdbId: 10,
      );
      expect(await read(show), isNull);
      await TrailerSettings.writeLanguage(p, _movie('3', 'C'), 'ja');
      expect(await read(_movie('3', 'C')), isNull);
    });

    testWidgets('chosen in «•••», plays at once and on the next visit', (
      t,
    ) async {
      final (s, lib) = await _services();
      lib.nextTrailers['m-online'] = [russian, japanese];
      await _open(t, s, 'Dune');
      await settle(t, 12);
      final first = _platform.banner!;
      expect(first.trailer.language, 'en');

      await t.tap(find.byKey(detailMoreKey));
      await settle(t, 6);
      expect(find.text('Trailer language'), findsOneWidget);
      await t.tap(entry);
      await settle(t, 6);
      for (final name in ['English', 'Русский', '日本語']) {
        expect(find.text(name), findsOneWidget);
      }
      await capture(t, 'trailer_language_desktop');
      await t.tap(find.text('日本語'));
      await settle(t, 6);
      expect(first.disposed, isTrue);
      expect(_platform.banner!.trailer.videoKey, 'jaTrailer01');
      expect(_platform.banner!.playing, isTrue);
      expect(_platform.banner!.muted, isTrue);

      // The page opened again, and the full screen of its button.
      await _close(t);
      await _open(t, s, 'Dune');
      await settle(t, 12);
      expect(_platform.banner!.trailer.videoKey, 'jaTrailer01');
      await t.tap(find.byKey(trailerButtonKey));
      await settle(t, 6);
      expect(_platform.surfaces.last.muted, isFalse);
      expect(_platform.surfaces.last.trailer.videoKey, 'jaTrailer01');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(t, 6);

      // Back to the usual one: no choice is kept.
      await t.tap(find.byKey(detailMoreKey));
      await settle(t, 6);
      await t.tap(entry);
      await settle(t, 6);
      await t.tap(find.text('English'));
      await settle(t, 6);
      expect(_platform.banner!.trailer.videoKey, 'abcdefghijk');
      expect(await s.preferences.read(TrailerSettings.languagesKey), isNull);
      await _close(t);
    });

    testWidgets('TV: the remote reaches it and comes back', (t) async {
      final (s, lib) = await _services();
      lib.nextTrailers['m-online'] = [russian];
      await _open(t, s, 'Dune', ff: FormFactor.tv, size: const Size(960, 540));
      await settle(t, 12);
      bool onMore() =>
          FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<DetailMoreButton>() !=
          null;
      for (var i = 0; i < 8 && !onMore(); i++) {
        await pressKey(t, LogicalKeyboardKey.arrowRight);
      }
      expect(onMore(), isTrue);
      await pressKey(t, LogicalKeyboardKey.select);
      await settle(t, 6);
      bool on(Key key) {
        final focused = FocusManager.instance.primaryFocus?.context;
        final row = find.byKey(key).evaluate().firstOrNull;
        if (focused == null || row == null) return false;
        var inside = identical(focused, row);
        focused.visitAncestorElements((e) {
          inside = inside || identical(e, row);
          return !inside;
        });
        return inside;
      }

      for (var i = 0; i < 8 && !on(trailerLanguageKey); i++) {
        await pressKey(t, LogicalKeyboardKey.arrowDown);
      }
      expect(on(trailerLanguageKey), isTrue);
      await pressKey(t, LogicalKeyboardKey.select);
      await settle(t, 6);
      expect(on(const ValueKey('trailer-language-en')), isTrue);
      await capture(t, 'trailer_language_tv');
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      expect(on(const ValueKey('trailer-language-ru')), isTrue);
      await pressKey(t, LogicalKeyboardKey.select);
      await settle(t, 6);
      expect(onMore(), isTrue, reason: 'the focus is where it was');
      expect(await TrailerSettings.readLanguage(s.preferences, _online), 'ru');
      // «Вверх» plays it, in the language that was chosen.
      await pressKey(t, LogicalKeyboardKey.arrowUp);
      final full = _platform.surfaces.last;
      expect(full.muted, isFalse);
      expect(full.trailer.videoKey, 'ruTrailer01');
      await _systemBack(t);
      expect(onMore(), isTrue);
      await _close(t);
    });

    testWidgets('nothing to choose from: no entry', (t) async {
      for (final title in ['Dune', 'Arrival']) {
        final (s, lib) = await _services();
        // A film with its own trailer never offers those of the internet.
        lib.onlineTrailers['m-own'] = _youtube;
        lib.nextTrailers['m-own'] = [russian];
        await _open(t, s, title);
        await settle(t, 12);
        await t.tap(find.byKey(detailMoreKey));
        await settle(t, 6);
        expect(find.byType(DetailMoreButton), findsOneWidget);
        expect(entry, findsNothing, reason: title);
        await _close(t);
      }
    });
  });

  testWidgets('full screen goes on with the next video', (t) async {
    const second = Trailer(
      source: TrailerSource.youtube,
      videoKey: 'lmnopqrstuv',
    );
    final (s, lib) = await _services(
      prefs: {TrailerSettings.autoplayKey: TrailerAutoplay.never.name},
    );
    lib.nextTrailers['m-online'] = [second];
    await _open(t, s, 'Dune');
    await settle(t, 12);
    await t.tap(find.byKey(trailerButtonKey));
    await settle(t, 6);
    final first = _platform.surfaces.single;
    // No network: the same video stays.
    first.failed.value = true;
    await settle(t, 6);
    expect(lib.refusedTrailers, isEmpty);
    first.failed.value = false;
    first.refused = true;
    first.failed.value = true;
    await settle(t, 6);
    expect(first.disposed, isTrue);
    expect(_platform.surfaces.last.trailer.videoKey, 'lmnopqrstuv');
    expect(_platform.surfaces.last.playing, isTrue);
    await _close(t);
  });

  testWidgets('a page that leaves by itself opens nothing', (t) async {
    var now = DateTime(2026);
    UserPress.clock = () => now;
    addTearDown(() => UserPress.clock = DateTime.now);
    UserPress.watch();
    await t.pumpWidget(const SizedBox());
    final link = Uri.parse('https://www.youtube.com/watch?v=abcdefghijk');
    await t.tapAt(const Offset(10, 10));
    now = now.add(const Duration(seconds: 5));
    openTrailerLink(link);
    expect(_platform.opened, isEmpty);
    await t.tapAt(const Offset(10, 10));
    now = now.add(const Duration(milliseconds: 300));
    openTrailerLink(link);
    expect(_platform.opened, [link]);
    openTrailerLink(Uri.parse('intent://x'));
    expect(_platform.opened, hasLength(1));
  });
}

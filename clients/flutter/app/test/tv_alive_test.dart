// SPDX-License-Identifier: MPL-2.0
//
// DSN-065: the large picture of Home on a TV comes alive 3 s after the focus
// came to stay: the film's own trailer, without sound, once.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/integration/player.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/trailers/trailer_platform.dart';
import 'package:kinolune/trailers/trailer_settings.dart';
import 'package:kinolune/widgets/hero_art.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart' hide pressKey;

final _now = DateTime.now();

LibraryItem _film(int i) => LibraryItem(
  id: 'm-$i',
  kind: ItemKind.movie,
  title: 'Film $i',
  year: 2020 + i,
  backdropUrl: 'demo:backdrop/m-$i',
  posterUrl: 'demo:poster/m-$i',
  filePath: '/media/Movies/Film $i.mkv',
  durationMs: 100 * 60000,
  addedAt: _now.subtract(Duration(days: 60 + i)),
);

final _show = LibraryItem(
  id: 'show',
  kind: ItemKind.show,
  title: 'Long Voyage',
  year: 2021,
  backdropUrl: 'demo:backdrop/show',
  posterUrl: 'demo:poster/show',
  filePath: '/media/Shows/Long Voyage',
  addedAt: _now.subtract(const Duration(days: 70)),
);

LibraryItem _episode(int e) => LibraryItem(
  id: 'e-$e',
  kind: ItemKind.episode,
  title: 'Part $e',
  showId: 'show',
  season: 1,
  episode: e,
  backdropUrl: 'demo:backdrop/e-$e',
  filePath: '/media/Shows/Long Voyage/S1E$e.mkv',
  durationMs: 44 * 60000,
  addedAt: _now.subtract(const Duration(days: 70)),
);

const _own = ItemDetails(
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
  _Surface({required this.loop});

  final bool loop;
  bool playing = false, disposed = false;

  @override
  bool refused = false;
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
  Future<void> setMuted(bool m) async => fail('it stays silent');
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
    final s = _Surface(loop: loop);
    surfaces.add(s);
    return s;
  }
}

void main() {
  late _Platform platform;
  final video = find.byKey(const ValueKey('fake-video'));

  setUp(() {
    platform = _Platform();
    final was = TrailerPlatform.instance;
    TrailerPlatform.instance = platform;
    addTearDown(() => TrailerPlatform.instance = was);
  });

  Future<void> open(
    WidgetTester t, {
    Map<String, String> prefs = const {},
    bool reduce = false,
    int watched = 0,
  }) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    if (reduce) {
      t.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
    }
    // The last one watched is film 0; 1 has a trailer of its own, 2 one of a
    // site, 3 none.
    final library = FakeLibrary.items(
      [
        for (var i = 0; i < 4; i++) _film(i),
        // Beside film 0: [watched] episodes, and the next one is started.
        if (watched > 0) ...[
          _show,
          for (var e = 1; e <= watched + 3; e++) _episode(e),
        ],
      ],
      details: {'m-0': _own, 'm-1': _own},
      progress: [
        for (var i = 0; i < 4; i++)
          Progress(
            itemId: 'm-$i',
            positionMs: 30 * 60000,
            durationMs: 100 * 60000,
            updatedAt: _now.subtract(Duration(hours: 1 + i)),
          ),
        for (var e = 1; watched > 0 && e <= watched + 1; e++)
          Progress(
            itemId: 'e-$e',
            positionMs: (e <= watched ? 44 : 20) * 60000,
            durationMs: 44 * 60000,
            updatedAt: _now.subtract(Duration(minutes: 100 - e)),
            watched: e <= watched,
          ),
      ],
    );
    library.onlineTrailers['m-2'] = const Trailer(
      source: TrailerSource.youtube,
      url: 'https://www.youtube.com/watch?v=abcdefghijk',
      videoKey: 'abcdefghijk',
      name: 'Official Trailer',
      language: 'en',
    );
    final s = await demoServices(
      library: library,
      preferences: MemoryPreferences()..values.addAll(prefs),
    );
    // As at the start of the app.
    await s.tvMode.load();
    await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
    await settle(t, 10);
    for (
      var i = 0;
      i < 4 && !'${_focus?.debugLabel}'.startsWith('tv-first-');
      i++
    ) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(t, 4);
    }
    expect(_focus?.debugLabel, 'tv-first-m-0');
  }

  Future<void> right(WidgetTester t) async {
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle(t, 6);
  }

  Future<void> stand(WidgetTester t) async {
    await t.pump(const Duration(seconds: 3));
    await settle(t, 10);
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  testWidgets('«Оживающие кадры» off: the picture stays one', (t) async {
    await open(t, prefs: {Preferences.tvLivingStills: 'false'});
    await right(t);
    await stand(t);
    expect(video, findsNothing);
    expect(platform.surfaces, isEmpty);
    await close(t);
  });

  testWidgets('the trailer plays once where the focus stands, and goes with '
      'the focus', (t) async {
    await open(t);
    // Nothing was pressed in the row yet: the picture is what is seen first.
    await stand(t);
    expect(platform.surfaces, isEmpty);

    await right(t);
    expect(_focus?.debugLabel, 'tv-first-m-1');
    expect(video, findsNothing);
    await stand(t);
    expect(video, findsOneWidget);
    final first = platform.surfaces.single;
    expect(first.playing, isTrue);
    expect(first.loop, isFalse);

    // At its end the picture is back, and it does not begin again.
    first.ended.value = true;
    await settle(t, 6);
    expect(video, findsNothing);
    await stand(t);
    expect(platform.surfaces, hasLength(1));

    // One of a site has no frame here, one without a trailer stays still.
    await right(t);
    expect(first.disposed, isTrue);
    await stand(t);
    await right(t);
    await stand(t);
    expect(platform.surfaces, hasLength(1));
    expect(video, findsNothing);
    await close(t);
  });

  testWidgets('down the page and a quick walk leave it alone', (t) async {
    await open(t);
    await right(t);
    await t.pump(const Duration(milliseconds: 1500));
    await right(t);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await settle(t, 6);
    await t.pump(const Duration(milliseconds: 1500));
    expect(platform.surfaces, isEmpty);
    await stand(t);
    expect(platform.surfaces.single.playing, isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(t, 10);
    expect(platform.surfaces.single.disposed, isTrue);
    expect(video, findsNothing);
    await close(t);
  });

  double stills(WidgetTester t) {
    final f = find.byKey(const ValueKey('tv-first-stills'));
    return f.evaluate().isEmpty ? 0 : t.widget<AnimatedOpacity>(f).opacity;
  }

  String? still(WidgetTester t) => t
      .widgetList<HeroArt>(
        find.descendant(
          of: find.byKey(const ValueKey('tv-first-stills')),
          matching: find.byType(HeroArt),
        ),
      )
      .lastOrNull
      ?.backdropUrl;

  testWidgets('a show without a trailer: the last four watched episodes, '
      'once', (t) async {
    await open(t, watched: 6);
    await right(t);
    expect(_focus?.debugLabel, 'tv-first-e-7');
    expect(stills(t), 0);
    await stand(t);
    expect(stills(t), 1);
    final told = <String?>{};
    for (var i = 0; i < 40 && stills(t) == 1; i++) {
      told.add(still(t));
      if (i == 1) await capture(t, 'dsn-065-home-stills');
      await t.pump(const Duration(milliseconds: 500));
    }
    // Neither the started one nor those after it.
    expect(told, {for (var e = 3; e <= 6; e++) 'demo:backdrop/e-$e'});
    // The picture of the show is back and stays.
    await settle(t, 10);
    await stand(t);
    await stand(t);
    expect(stills(t), 0);
    expect(platform.surfaces, isEmpty);
    await close(t);
  });

  testWidgets('the stills go with the focus; one episode is not enough', (
    t,
  ) async {
    await open(t, watched: 6);
    await right(t);
    await stand(t);
    expect(stills(t), 1);
    await right(t);
    expect(stills(t), 0);
    await close(t);
    await open(t, watched: 1);
    await right(t);
    expect(_focus?.debugLabel, 'tv-first-e-2');
    await stand(t);
    expect(stills(t), 0);
    await close(t);
  });

  for (final (name, prefs, reduce) in [
    (
      '«Never» of trailers',
      {TrailerSettings.autoplayKey: TrailerAutoplay.never.name},
      false,
    ),
    ('Reduce Motion', const <String, String>{}, true),
  ]) {
    testWidgets('$name: the picture stays a picture', (t) async {
      await open(t, prefs: prefs, reduce: reduce);
      await right(t);
      await stand(t);
      expect(platform.surfaces, isEmpty);
      await close(t);
      await open(t, prefs: prefs, reduce: reduce, watched: 6);
      await right(t);
      await stand(t);
      expect(stills(t), 0);
      await close(t);
    });
  }
}

FocusNode? get _focus => FocusManager.instance.primaryFocus;

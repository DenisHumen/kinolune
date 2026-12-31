// SPDX-License-Identifier: MPL-2.0
//
// PLAY-005 in the app: playVideo saves progress to the library and plays
// the next episode of the show after the Up Next countdown, resuming it.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/screens/playback.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' show PlayerScreen;
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);

  testWidgets('episode: progress saved, Up Next plays the next one', (t) async {
    setSurface(t, const Size(1280, 800));
    final engine = FakePlayerEngine(
      loadedDuration: const Duration(minutes: 40),
    );
    final library = FakeLibrary.demo(scanStepDelay: Duration.zero);
    final services = AppServices(
      library: library,
      secureStore: MemorySecureStore(),
      playerEngineFactory: ({bool video = true}) => engine,
    );
    await services.init();
    await t.pumpWidget(testApp(services));
    await settle(t);

    const id = 'show-moonlit-bureau-s2e4';
    final item = (await library.item(id))!;
    final next = (await library.nextEpisode(id))!;
    expect((next.season, next.episode), (2, 5));
    // The next episode was half watched elsewhere: Up Next resumes it.
    await library.saveProgress(
      Progress(
        itemId: next.id,
        positionMs: 600000,
        durationMs: 2400000,
        updatedAt: DateTime(2026),
      ),
    );

    final context = t.element(find.byType(Scaffold).first);
    playVideo(context, item, startPositionMs: 1000000);
    await settle(t);
    expect(find.byType(PlayerScreen), findsOneWidget);
    expect(engine.uris, [item.filePath]);

    // Every 5 s while playing.
    for (var i = 0; i < 6; i++) {
      engine.advance(const Duration(seconds: 1));
      await t.pump(const Duration(seconds: 1));
    }
    final saved = (await library.progress(id))!;
    expect(saved.positionMs, greaterThanOrEqualTo(1004000));

    engine.finish();
    await t.pump();
    expect((await library.progress(id))!.watched, isTrue);
    expect(find.byKey(const ValueKey('up-next')), findsOneWidget);
    await t.pump(const Duration(seconds: 10));
    await t.pump();
    expect(engine.uris, [next.filePath]);
    expect(engine.calls.last, 'open:1:0:600000:true');

    for (var i = 0; i < 6; i++) {
      engine.advance(const Duration(seconds: 1));
      await t.pump(const Duration(seconds: 1));
    }
    expect((await library.progress(next.id))!.positionMs, greaterThan(600000));

    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('continuous playback off: Up Next stays, no autoplay', (t) async {
    // QA-015: turning it off removed the card; now only the countdown goes.
    setSurface(t, const Size(1280, 800));
    final engine = FakePlayerEngine(
      loadedDuration: const Duration(minutes: 40),
    );
    final library = FakeLibrary.demo(scanStepDelay: Duration.zero);
    final services = AppServices(
      library: library,
      secureStore: MemorySecureStore(),
      playerEngineFactory: ({bool video = true}) => engine,
    );
    await services.init();
    await services.setContinuousPlayback(false);
    services.locale.value = const Locale('ru');
    await t.pumpWidget(testApp(services));
    await settle(t);

    const id = 'show-moonlit-bureau-s2e4';
    final item = (await library.item(id))!;
    final next = (await library.nextEpisode(id))!;
    final context = t.element(find.byType(Scaffold).first);
    playVideo(context, item, startPositionMs: 1000000);
    await settle(t);
    expect(
      t.widget<PlayerScreen>(find.byType(PlayerScreen)).continuousPlayback,
      isFalse,
    );

    engine.finish();
    await t.pump();
    await t.pump();
    expect(find.byKey(const ValueKey('up-next')), findsOneWidget);
    expect(find.byKey(const ValueKey('up-next-countdown')), findsNothing);
    await capture(t, 'qa-015-up-next-no-countdown');
    await t.pump(const Duration(seconds: 15));
    await t.pump();
    expect(engine.uris, [item.filePath], reason: 'no autoplay');
    expect(find.byKey(const ValueKey('up-next')), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('up-next-play')));
    await t.pump();
    await t.pump();
    expect(engine.uris, [next.filePath]);

    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('the show is over: the next title of the franchise is offered', (
    t,
  ) async {
    setSurface(t, const Size(1280, 800));
    final engine = FakePlayerEngine(
      loadedDuration: const Duration(minutes: 40),
    );
    final library = FakeLibrary.demo(scanStepDelay: Duration.zero);
    final services = AppServices(
      library: library,
      secureStore: MemorySecureStore(),
      playerEngineFactory: ({bool video = true}) => engine,
    );
    await services.init();
    services.locale.value = const Locale('ru');
    final show = (await library.shows().first).firstWhere(
      (s) => s.id == 'show-moonlit-bureau',
    );
    final other = (await library.shows().first).firstWhere(
      (s) => s.id == 'show-coastline',
    );
    final last = (await library.episodes(show.id).first).last;
    final first = (await library.episodes(other.id).first).first;
    library.franchises[last.id] = FranchiseNext(title: other, play: first);
    await t.pumpWidget(testApp(services));
    await settle(t);

    final context = t.element(find.byType(Scaffold).first);
    playVideo(context, last);
    await settle(t);
    engine.finish();
    await t.pump();
    await t.pump();
    expect(find.text('Дальше по франшизе'), findsOneWidget);
    expect(
      t.widget<Text>(find.byKey(const ValueKey('up-next-title'))).data,
      other.title,
    );
    expect(find.byKey(const ValueKey('up-next-episode')), findsOneWidget);
    await capture(t, 'meta-044-up-next');
    await t.pump(const Duration(seconds: 15));
    expect(engine.uris, [last.filePath], reason: 'offered, not started');

    await t.tap(find.byKey(const ValueKey('up-next-play')));
    await t.pump();
    await t.pump();
    expect(engine.uris, [first.filePath]);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('a movie something follows offers it, any other does not', (
    t,
  ) async {
    setSurface(t, const Size(1280, 800));
    final library = FakeLibrary.demo(scanStepDelay: Duration.zero);
    final services = AppServices(
      library: library,
      secureStore: MemorySecureStore(),
      playerEngineFactory: ({bool video = true}) =>
          FakePlayerEngine(loadedDuration: const Duration(minutes: 40)),
    );
    await services.init();
    final movies = await library.movies().first;
    library.franchises[movies[0].id] = FranchiseNext(
      title: movies[1],
      play: movies[1],
    );
    await t.pumpWidget(testApp(services));
    await settle(t);
    for (final (movie, follows) in [(movies[0], true), (movies[1], false)]) {
      playVideo(t.element(find.byType(Scaffold).first), movie);
      await settle(t);
      final player = t.widget<PlayerScreen>(find.byType(PlayerScreen));
      expect(player.loadNext != null, follows, reason: movie.title);
      if (follows) {
        final next = (await player.loadNext!())!;
        expect(next.franchiseTitle, movies[1].title);
        expect(next.loadNext, isNull);
      }
      Navigator.of(t.element(find.byType(PlayerScreen))).pop();
      await settle(t);
    }
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('a movie that has just left the library still opens', (t) async {
    setSurface(t, const Size(1280, 800));
    final demo = FakeLibrary.demo(scanStepDelay: Duration.zero);
    final services = AppServices(
      library: _NoNext([(await demo.movies().first).first]),
      secureStore: MemorySecureStore(),
      playerEngineFactory: ({bool video = true}) =>
          FakePlayerEngine(loadedDuration: const Duration(minutes: 40)),
    );
    await services.init();
    final movie = (await services.library.movies().first).single;
    await t.pumpWidget(testApp(services));
    await settle(t);
    playVideo(t.element(find.byType(Scaffold).first), movie);
    await settle(t);
    // What is wrong with the file is said by the player, not by silence.
    final player = t.widget<PlayerScreen>(find.byType(PlayerScreen));
    expect(player.loadNext, isNull);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('movies have no Up Next', (t) async {
    final library = FakeLibrary.demo(scanStepDelay: Duration.zero);
    final movie = (await library.movies().first).first;
    expect(await library.nextEpisode(movie.id), isNull);
  });
}

/// The core does not know the title any more.
class _NoNext extends FakeLibrary {
  _NoNext(super.items) : super.items();

  @override
  Future<FranchiseNext?> franchiseNext(String itemId) async =>
      throw StateError('not found');
}

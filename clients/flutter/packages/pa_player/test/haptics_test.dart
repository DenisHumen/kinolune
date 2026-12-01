// SPDX-License-Identifier: MPL-2.0
//
// UI-062: which haptic event the player fires for which action.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_haptics/pa_haptics.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/src/ui/scrubber.dart';
import 'package:pa_player/testing.dart';

FakeHapticsBackend _fakeHaptics() {
  final fake = FakeHapticsBackend();
  var now = DateTime(2026, 12, 1);
  final previous = Haptics.debugReplace(
    Haptics(
      backend: fake,
      reduceMotion: () => false,
      // Every event a second apart: the throttle never drops one here.
      clock: () => now = now.add(const Duration(seconds: 1)),
    )..supported = true,
  );
  addTearDown(() => Haptics.debugReplace(previous));
  return fake;
}

void main() {
  testWidgets('play button: pause, then play', (t) async {
    final fake = _fakeHaptics();
    final engine = FakePlayerEngine(
      loadedDuration: const Duration(minutes: 30),
    );
    await t.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          request: const PlayRequest(uri: '/media/movie.mkv', title: 'Movie'),
          onProgress: (_, _) {},
          engineFactory: ({bool video = true}) => engine,
        ),
      ),
    );
    await t.pumpAndSettle();
    fake.clear();
    await t.tap(find.byKey(const ValueKey('osd-play')));
    await t.pump();
    await t.tap(find.byKey(const ValueKey('osd-play')));
    await t.pump();
    expect(fake.events, [HapticEvent.pause, HapticEvent.play]);

    fake.clear();
    t.state<PlayerScreenState>(find.byType(PlayerScreen)).startHold();
    expect(fake.events, [HapticEvent.longPress]);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('scrubbing: ticks on steps, a click on a chapter start', (
    t,
  ) async {
    final fake = _fakeHaptics();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 400,
              child: Scrubber(
                key: const ValueKey('bar'),
                position: Duration.zero,
                duration: const Duration(minutes: 100),
                onSeek: (_) {},
                showTimes: false,
                chapters: const [
                  PlaybackChapter(start: Duration.zero),
                  PlaybackChapter(start: Duration(minutes: 50)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    final bar = t.getRect(find.byKey(const ValueKey('bar')));
    final g = await t.startGesture(Offset(bar.left + 4, bar.center.dy));
    // 30 px steps over 400 px: every move crosses at least one 5 % step.
    for (var i = 0; i < 10; i++) {
      await g.moveBy(const Offset(30, 0));
      await t.pump();
    }
    await g.up();
    await t.pump();
    expect(fake.events, contains(HapticEvent.scrubTick));
    // The drag passed 50 % (the second chapter) once.
    expect(
      fake.events.where((e) => e == HapticEvent.scrubChapter),
      hasLength(1),
    );
    expect(fake.events.toSet(), {
      HapticEvent.scrubTick,
      HapticEvent.scrubChapter,
    });
  });

  testWidgets('a track swiped out of the queue is a swipe', (t) async {
    final fake = _fakeHaptics();
    final c = MusicPlayerController(
      engineFactory: ({bool video = true}) => FakePlayerEngine(),
    );
    await c.play([
      for (var i = 0; i < 3; i++)
        PlayRequest(uri: '/music/$i.flac', title: 'Track $i'),
    ]);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: NowPlayingQueue(controller: c)),
      ),
    );
    await t.pumpAndSettle();
    fake.clear();
    final row = find.byWidgetPredicate(
      (w) => w is Dismissible && '${w.key}'.contains('queue-entry-'),
    );
    expect(row, findsWidgets);
    await t.drag(row.first, const Offset(-600, 0));
    await t.pumpAndSettle();
    expect(fake.events, [HapticEvent.swipe]);
    expect(c.queue.upNext, hasLength(1));
    await t.pumpWidget(const SizedBox());
    c.dispose();
  });

  testWidgets('nothing on desktops and TVs', (t) async {
    final fake = _fakeHaptics();
    Haptics.instance.supported = false;
    final engine = FakePlayerEngine(
      loadedDuration: const Duration(minutes: 30),
    );
    await t.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          request: const PlayRequest(uri: '/media/movie.mkv', title: 'Movie'),
          onProgress: (_, _) {},
          engineFactory: ({bool video = true}) => engine,
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('osd-play')));
    await t.pump();
    expect(fake.played, isEmpty);
    await t.pumpWidget(const SizedBox());
  });
}

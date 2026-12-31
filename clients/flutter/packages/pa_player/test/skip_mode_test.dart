// SPDX-License-Identifier: MPL-2.0
//
// PLAY-011: what the player does in an intro or credits segment — the
// button, an automatic skip after 3 s with a countdown, at once, or nothing.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

const _intro = SkipSegment(
  kind: SkipKind.intro,
  start: Duration(seconds: 30),
  end: Duration(seconds: 90),
);
const _credits = SkipSegment(
  kind: SkipKind.credits,
  start: Duration(minutes: 28),
  end: Duration(minutes: 30),
);

class _Harness {
  _Harness(this.mode);

  final SkipMode mode;
  final engine = FakePlayerEngine(loadedDuration: const Duration(minutes: 30));
  Future<UpNextItem?> Function()? loadNext;
  List<SkipSegment> segments = const [_intro, _credits];

  Future<void> open(WidgetTester t, {int startMs = 0}) async {
    await t.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          request: PlayRequest(
            uri: '/m/e1.mkv',
            title: 'E1',
            startPositionMs: startMs,
            skipSegments: segments,
          ),
          onProgress: (_, _) {},
          engineFactory: ({bool video = true}) => engine,
          loadNext: loadNext,
          skipMode: mode,
        ),
      ),
    );
    await t.pump(const Duration(milliseconds: 300));
  }

  Future<void> advance(WidgetTester t, Duration d) async {
    engine.advance(d);
    await t.pump();
  }

  /// [seconds] of the clock, second by second.
  Future<void> wait(WidgetTester t, int seconds) async {
    for (var i = 0; i < seconds; i++) {
      await t.pump(const Duration(seconds: 1));
    }
  }

  int get opens => engine.calls.where((c) => c.startsWith('open:')).length;

  List<String> get seeks =>
      engine.calls.where((c) => c.startsWith('seek:')).toList();
}

Future<UpNextItem?> _episode2() async => UpNextItem(
  request: const PlayRequest(uri: '/m/e2.mkv', title: 'Episode 2'),
  onProgress: (_, _) {},
);

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 1));
}

void main() {
  testWidgets('button: nothing happens by itself', (t) async {
    final h = _Harness(SkipMode.button);
    await h.open(t, startMs: 31000);
    await h.advance(t, const Duration(seconds: 10));
    expect(find.text('Skip Intro'), findsOneWidget);
    expect(h.seeks, isEmpty);
    await _close(t);
  });

  testWidgets('auto: counts down 3 s of playback, then skips once', (t) async {
    final h = _Harness(SkipMode.auto);
    await h.open(t, startMs: 29000);
    expect(find.textContaining('Skip Intro'), findsNothing);
    await h.advance(t, const Duration(seconds: 1)); // 30 s: enters
    expect(find.text('Skip Intro (3)'), findsOneWidget);
    await h.advance(t, const Duration(milliseconds: 1500));
    expect(find.text('Skip Intro (2)'), findsOneWidget);
    expect(h.seeks, isEmpty);
    // Paused: the count stops.
    await h.engine.pause();
    await t.pump();
    expect(h.seeks, isEmpty);
    await h.engine.play();
    await h.advance(t, const Duration(milliseconds: 1500));
    expect(h.seeks, ['seek:90000']);
    // Back into the intro: offered, not skipped again.
    await h.engine.seek(const Duration(seconds: 40));
    await h.advance(t, const Duration(seconds: 5));
    expect(h.seeks, ['seek:90000', 'seek:40000']);
    expect(find.text('Skip Intro'), findsOneWidget);
    await _close(t);
  });

  testWidgets('instant: skips on entry; credits to the end play Up Next', (
    t,
  ) async {
    final h = _Harness(SkipMode.instant)
      ..loadNext = () async => UpNextItem(
        request: const PlayRequest(uri: '/m/e2.mkv', title: 'Episode 2'),
        onProgress: (_, _) {},
      );
    await h.open(t, startMs: 29500);
    await h.advance(t, const Duration(seconds: 1));
    expect(h.seeks, ['seek:90000']);
    await h.engine.seek(const Duration(minutes: 27, seconds: 59));
    await h.advance(t, const Duration(seconds: 2));
    // Episode 2 opened instead of seeking to the end.
    expect(h.engine.uris, ['/m/e2.mkv']);
    await _close(t);
  });

  testWidgets('instant: a recap and an intro at the start, one jump at a time '
      '(BUG-480)', (t) async {
    final h = _Harness(SkipMode.instant)
      ..segments = const [
        SkipSegment(
          kind: SkipKind.recap,
          start: Duration.zero,
          end: Duration(seconds: 8),
        ),
        SkipSegment(
          kind: SkipKind.intro,
          start: Duration(seconds: 8),
          end: Duration(seconds: 26),
        ),
      ];
    await h.open(t);
    expect(h.seeks, isEmpty, reason: 'the file is still opening');
    const tick = Duration(milliseconds: 100);
    await h.advance(t, tick);
    expect(h.seeks, ['seek:8000'], reason: 'the second waits for the first');
    await h.advance(t, tick);
    expect(h.seeks, ['seek:8000', 'seek:26000']);
    await h.advance(t, tick);
    expect(h.seeks, hasLength(2));
    await _close(t);
  });

  testWidgets('instant: the next episode is opened once, without the card '
      '(BUG-233)', (t) async {
    final h = _Harness(SkipMode.instant)..loadNext = _episode2;
    await h.open(t, startMs: 27 * 60000);
    await h.engine.seek(const Duration(minutes: 27, seconds: 59));
    await h.advance(t, const Duration(seconds: 2));
    expect(h.engine.uris, ['/m/e2.mkv']);
    expect(find.byKey(const ValueKey('up-next')), findsNothing);
    await h.wait(t, 12);
    expect(h.opens, 2, reason: 'each episode once');
    await _close(t);
  });

  testWidgets('instant: opened inside the credits, they are not skipped '
      '(BUG-480)', (t) async {
    final h = _Harness(SkipMode.instant)..loadNext = _episode2;
    await h.open(t, startMs: 29 * 60000);
    await h.advance(t, const Duration(seconds: 2));
    expect(h.seeks, isEmpty);
    expect(h.opens, 1);
    expect(find.byKey(const ValueKey('up-next')), findsOneWidget);
    await _close(t);
  });

  testWidgets('instant: the next episode waits for «Still watching?» '
      '(BUG-480)', (t) async {
    final h = _Harness(SkipMode.instant)..loadNext = _episode2;
    await h.open(t, startMs: 27 * 60000);
    final sleep = t
        .state<PlayerScreenState>(find.byType(PlayerScreen))
        .sleepTimer;
    sleep
      ..stillWatchingAfter = 1
      ..autoAdvanced();
    await h.engine.seek(const Duration(minutes: 27, seconds: 59));
    await h.advance(t, const Duration(seconds: 2));
    await h.advance(t, const Duration(seconds: 2));
    expect(sleep.asking, isTrue);
    expect(h.opens, 1);
    sleep.stillWatching();
    await h.advance(t, const Duration(seconds: 1));
    expect(h.opens, 2);
    expect(h.engine.uris, ['/m/e2.mkv']);
    await _close(t);
  });

  testWidgets('the media Next key during the credits: the old countdown does '
      'not start the episode again (BUG-233)', (t) async {
    final h = _Harness(SkipMode.button)..loadNext = _episode2;
    await h.open(t);
    await h.engine.seek(const Duration(minutes: 28, seconds: 5));
    await t.pump();
    expect(find.byKey(const ValueKey('up-next')), findsOneWidget);
    SystemMediaSession.instance.send(MediaSessionCommand.next);
    await t.pump();
    expect(h.engine.uris, ['/m/e2.mkv']);
    expect(find.byKey(const ValueKey('up-next')), findsNothing);
    await h.wait(t, 12);
    expect(h.opens, 2, reason: 'each episode once');
    await _close(t);
  });

  for (final media in [false, true]) {
    testWidgets('a pause during the credits stops the countdown, play goes on '
        'with it (${media ? 'media key' : 'Space'}, BUG-233)', (t) async {
      final h = _Harness(SkipMode.button)..loadNext = _episode2;
      await h.open(t);
      await h.engine.seek(const Duration(minutes: 28, seconds: 5));
      await t.pump();
      await h.wait(t, 4);
      media
          ? SystemMediaSession.instance.send(MediaSessionCommand.pause)
          : await t.sendKeyEvent(LogicalKeyboardKey.space);
      await t.pump();
      expect(h.engine.state.value.playing, isFalse);
      await h.wait(t, 12);
      expect(h.engine.uris, ['/m/e1.mkv']);
      expect(find.byKey(const ValueKey('up-next')), findsOneWidget);
      expect(find.byKey(const ValueKey('up-next-countdown')), findsNothing);
      await h.engine.play();
      await h.wait(t, 4);
      expect(h.engine.uris, ['/m/e1.mkv']);
      await h.wait(t, 3);
      expect(h.engine.uris, ['/m/e2.mkv']);
      await _close(t);
    });
  }

  testWidgets('the countdown of the credits goes on past the end (BUG-503)', (
    t,
  ) async {
    final h = _Harness(SkipMode.button)..loadNext = _episode2;
    await h.open(t);
    await h.engine.seek(const Duration(minutes: 28, seconds: 5));
    await t.pump();
    await h.wait(t, 4);
    await h.engine.seek(h.engine.state.value.duration);
    await t.pump();
    h.engine.finish();
    await t.pump();
    expect(h.engine.uris, ['/m/e1.mkv']);
    await h.wait(t, 7);
    expect(h.engine.uris, ['/m/e2.mkv'], reason: '10 s in all, not 4 + 10');
    await _close(t);
  });

  testWidgets('off: no button, no skip', (t) async {
    final h = _Harness(SkipMode.off);
    await h.open(t, startMs: 31000);
    await h.advance(t, const Duration(seconds: 10));
    expect(find.byKey(const ValueKey('osd-skip-segment')), findsNothing);
    expect(h.seeks, isEmpty);
    await _close(t);
  });
}

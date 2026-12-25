// SPDX-License-Identifier: MPL-2.0
//
// BUG-352 and BUG-354: which positions of libmpv the player believes. The
// page is driven by what libmpv really says (player_end_libmpv_test.dart),
// passed through the guard as MediaKitEngine does it.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

const _film = Duration(minutes: 10);
Duration _s(num seconds) => Duration(milliseconds: (seconds * 1000).round());

/// An engine that hears about a seek late, like libmpv in a 4K film.
class _LateEngine extends FakePlayerEngine {
  _LateEngine() : super(loadedDuration: _film);

  final guard = SeekGuard();

  void reports(Duration now) =>
      emit((s) => s.copyWith(position: guard.reported(now, s)));

  @override
  Future<void> open(
    List<String> uris, {
    int index = 0,
    Duration start = Duration.zero,
    bool play = true,
    bool autoLoadSubtitles = true,
  }) {
    guard.opened(start);
    return super.open(uris, index: index, start: start, play: play);
  }

  @override
  Future<void> seek(Duration position) async {
    calls.add('seek:${position.inMilliseconds}');
    guard.asked(position);
    emit((s) => s.copyWith(position: position, completed: false));
  }

  List<String> get seeks => [
    for (final c in calls)
      if (c.startsWith('seek:')) c.substring(5),
  ];
}

void main() {
  const playing = EngineState(duration: _film, playing: true);
  final over = playing.copyWith(playing: false, completed: true);

  group('SeekGuard', () {
    test('the leap to the end after a lost seek is not believed', () {
      final g = SeekGuard()..reported(_s(100), playing);
      g.asked(_s(480));
      expect(g.reported(_s(480), playing), _s(480));
      expect(g.reported(_s(480), over), _s(480));
      expect(g.reported(_film, over), _s(480));
      expect(g.reported(_film, over), _s(480));
    });

    test('nor when it is told before the end of the file', () {
      final g = SeekGuard()..reported(_s(100), playing);
      g.asked(_s(480));
      expect(g.reported(_film, playing), _s(480));
      expect(g.reported(_film, over), _s(480));
    });

    test('nor after a lost start (Retry with the server still off)', () {
      final g = SeekGuard()..opened(_s(480));
      expect(g.reported(_film, over), _s(480));
    });

    test('a seek to the end ends the film', () {
      for (final to in [_film, _s(595)]) {
        final g = SeekGuard()..reported(_s(100), playing);
        g.asked(to);
        expect(g.reported(_s(599.96), over), _s(599.96));
      }
    });

    test('a film played to its end ends there', () {
      final g = SeekGuard()..asked(_s(580));
      for (var t = 580.0; t < 600; t += .5) {
        expect(g.reported(_s(t), playing), _s(t));
      }
      expect(g.reported(_film, over), _film);
    });

    test('nor is the last buffered frame', () {
      final g = SeekGuard()..reported(_s(100), playing);
      g.asked(_s(480));
      expect(g.reported(_s(480), playing), _s(480));
      // Told before the end of the file, and after it.
      expect(g.reported(_s(131), playing), _s(480));
      expect(g.reported(_s(131), over), _s(480));
    });

    test('a file shorter than it says stops where it stops', () {
      final g = SeekGuard()..asked(_s(480));
      for (var t = 480.0; t <= 500; t += .5) {
        expect(g.reported(_s(t), playing), _s(t));
      }
      expect(g.reported(_s(500.5), over), _s(500.5));
    });

    test('the end stays the end where the picture ends long before', () {
      final g = SeekGuard()..reported(_s(599.9), playing);
      expect(g.reported(_s(300), over), _s(599.9));
    });

    test('the end is believed when the film plays on there', () {
      final g = SeekGuard()..reported(_s(100), playing);
      expect(g.reported(_s(590), playing), _s(100));
      expect(g.reported(_s(590.04), playing), _s(590.04));
    });

    test('a late position does not bring the old place back', () {
      final g = SeekGuard()..reported(_s(100), playing);
      g.asked(_s(110));
      expect(g.reported(_s(100.04), playing), _s(110));
      g.asked(_s(120));
      // The seek before this one landed.
      expect(g.reported(_s(110), playing), _s(120));
      expect(g.reported(_s(120), playing), _s(120));
      expect(g.reported(_s(120.04), playing), _s(120.04));
    });

    test('a refused seek and a far keyframe are believed after 2 s', () {
      for (final (from, to) in [(100.0, 90.0), (104.0, 110.0)]) {
        final g = SeekGuard()..asked(_s(to));
        for (var t = from; t < from + 1.99; t += .04) {
          expect(g.reported(_s(t), playing), _s(to));
        }
        expect(g.reported(_s(from + 2), playing), _s(from + 2));
      }
    });

    test('the next track starts at its own start', () {
      final g = SeekGuard()..asked(_s(300));
      g.moved();
      expect(g.reported(_s(.1), playing), _s(.1));
      // The last one ended without a seek.
      g
        ..reported(_s(4), playing)
        ..moved();
      expect(g.reported(_s(60), playing), _s(60));
    });
  });

  group('the player page', () {
    late _LateEngine engine;
    late List<(int, int)> progress;
    late int finished;

    Future<void> open(WidgetTester t, {Duration at = Duration.zero}) async {
      engine = _LateEngine();
      progress = [];
      finished = 0;
      await t.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            request: PlayRequest(
              uri: '/m/film.mkv',
              title: 'Film',
              startPositionMs: at.inMilliseconds,
            ),
            onProgress: (p, d) => progress.add((p, d)),
            onFinished: () => finished++,
            engineFactory: ({bool video = true}) => engine,
          ),
        ),
      );
      await t.pump(const Duration(milliseconds: 500));
    }

    Future<void> close(WidgetTester t) async {
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 1));
    }

    final error = find.byKey(const ValueKey('player-error'));

    testWidgets('a lost seek: the place is kept, Retry goes on there', (
      t,
    ) async {
      await open(t);
      engine.reports(_s(103));
      SystemMediaSession.instance.send(MediaSessionCommand.seek, _s(480));
      engine.reports(_s(480));
      await t.pump(const Duration(seconds: 12));
      engine.emit((s) => s.copyWith(playing: false));
      engine.emit((s) => s.copyWith(completed: true));
      await t.pump(const Duration(milliseconds: 87));
      engine.reports(_film);
      await t.pump(const Duration(seconds: 2));
      expect(error, findsOneWidget);
      expect(finished, 0);
      expect(progress.last, (480000, 600000));

      await t.tap(find.byKey(const ValueKey('player-error-retry')));
      await t.pump();
      expect(engine.calls.last, startsWith('open:1:0:480000:'));
      expect(error, findsNothing);
      await close(t);
      expect(progress.map((p) => p.$1), everyElement(lessThan(600000)));
    });

    testWidgets('a seek to the very end finishes the film', (t) async {
      await open(t);
      engine.reports(_s(103));
      SystemMediaSession.instance.send(MediaSessionCommand.seek, _s(598));
      engine.emit((s) => s.copyWith(playing: false));
      engine.emit((s) => s.copyWith(completed: true));
      engine.reports(_s(599.96));
      await t.pump();
      expect(error, findsNothing);
      expect(finished, 1);
      expect(progress.last, (600000, 600000));
      await close(t);
    });

    testWidgets('quick steps add up, there and back', (t) async {
      await open(t, at: _s(100));
      engine.reports(_s(100));
      Future<void> press(LogicalKeyboardKey k, Duration heard) async {
        await t.sendKeyEvent(k);
        engine.reports(heard);
        await t.pump(const Duration(milliseconds: 40));
      }

      const right = LogicalKeyboardKey.arrowRight;
      const left = LogicalKeyboardKey.arrowLeft;
      await press(right, _s(100.04));
      await press(right, _s(100.04));
      await press(right, _s(110));
      await press(right, _s(110));
      expect(engine.seeks, ['110000', '120000', '130000', '140000']);
      await press(left, _s(120));
      await press(left, _s(140));
      await press(right, _s(130));
      expect(engine.seeks.skip(4), ['130000', '120000', '130000']);
      await close(t);
    });
  });
}

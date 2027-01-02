// SPDX-License-Identifier: MPL-2.0
//
// DSN-068: the arrows of a remote in the player of a TV. A short press jumps,
// a held one runs a strip and tells the engine once, at the end.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/src/video/osd_panels.dart' show localFolderOf;
import 'package:pa_player/src/video/tv/tv_thread.dart';
import 'package:pa_player/src/video/tv/tv_waiting.dart';
import 'package:pa_player/testing.dart';

const _s = Duration(seconds: 1);

class _Frames implements TrickplaySource {
  final asked = <Duration>[];

  /// One white pixel.
  static final _png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=',
  );

  @override
  Future<TrickplayFrame?> frameAt(Duration position) async {
    asked.add(position);
    return TrickplayFrame(image: _png, imageId: 1, position: position);
  }

  @override
  void dispose() {}
}

void main() {
  late FakePlayerEngine engine;

  Future<PlayerScreenState> open(
    WidgetTester t, {
    TrickplaySource? frames,
    bool tv = true,
  }) async {
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    engine = FakePlayerEngine(loadedDuration: const Duration(hours: 2));
    await t.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          request: PlayRequest(
            uri: 'file:///film.mkv',
            title: 'Film',
            trickplay: frames,
          ),
          tvLayout: tv,
          onProgress: (_, _) {},
          engineFactory: ({bool video = true}) => engine,
        ),
      ),
    );
    await t.pump(const Duration(milliseconds: 300));
    // The controls go away by themselves.
    await t.pump(const Duration(seconds: 5));
    await t.pump(_s);
    final state = t.state<PlayerScreenState>(find.byType(PlayerScreen));
    expect(state.osd.visible, isFalse);
    engine.calls.clear();
    return state;
  }

  Iterable<String> seeks() => engine.calls.where((c) => c.startsWith('seek'));

  Future<void> close(WidgetTester t) async {
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
    await t.pump(_s);
  }

  testWidgets('a short press jumps ten seconds, the film goes on, only the '
      'line is seen', (t) async {
    final state = await open(t);
    final from = engine.state.value.position;
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump(const Duration(milliseconds: 200));
    expect(seeks(), hasLength(2));
    expect(state.thread!.phase, TvThreadPhase.jump);
    expect(state.thread!.at - from, greaterThanOrEqualTo(_s * 20));
    expect(state.thread!.at - from, lessThan(_s * 22));
    expect(engine.calls, isNot(contains('pause')));
    expect(state.osd.visible, isFalse);
    await t.pump(const Duration(milliseconds: 1600));
    expect(state.thread!.phase, TvThreadPhase.hidden);
    await close(t);
  });

  testWidgets('a held arrow: a pause, a strip, one seek at «OK»', (t) async {
    final frames = _Frames();
    final state = await open(t, frames: frames);
    await t.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await t.pump(const Duration(milliseconds: 450));
    expect(state.thread!.open, isTrue);
    expect(engine.calls, contains('pause'));
    expect(state.osd.visible, isFalse, reason: 'no controls of a pause');
    for (var i = 0; i < 20; i++) {
      await t.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(seeks(), isEmpty, reason: 'the engine is left alone');
    await t.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    final chosen = state.thread!.at;
    await t.pump(_s);
    expect(state.thread!.at, chosen, reason: 'it stands');
    expect(chosen, greaterThan(const Duration(minutes: 3)));
    expect(frames.asked, contains(isNot(Duration.zero)));
    expect(find.byKey(const ValueKey('tv-thread')), findsOneWidget);

    // Over the strip a press only chooses.
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.pump();
    expect(state.thread!.at, chosen - _s * 10);
    expect(seeks(), isEmpty);

    engine.calls.clear();
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await t.pump(const Duration(milliseconds: 100));
    expect(seeks(), hasLength(1));
    expect(engine.calls, contains('play'));
    expect(state.thread!.open, isFalse);
    expect(state.osd.visible, isFalse);
    await close(t);
  });

  testWidgets('«Back» leaves the film where it was; four seconds of nothing '
      'take the chosen place', (t) async {
    final state = await open(t);
    Future<void> hold() async {
      await t.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
      await t.pump(const Duration(milliseconds: 900));
      await t.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
      await t.pump();
    }

    await hold();
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump();
    expect(seeks(), isEmpty);
    expect(engine.calls.last, 'play');
    expect(find.byType(PlayerScreen), findsOneWidget);

    await hold();
    await t.pump(const Duration(milliseconds: 3900));
    expect(state.thread!.open, isTrue);
    await t.pump(const Duration(milliseconds: 200));
    expect(state.thread!.open, isFalse);
    expect(seeks(), hasLength(1));
    await close(t);
  });

  // DSN-082: the buttons of the computer, one row for the arrows.
  testWidgets('the panel: «OK» pauses, the arrows walk the buttons, '
      '«Down» to the line and to the choices', (t) async {
    final state = await open(t);
    Finder key(String k) => find.byKey(ValueKey(k));
    bool on(String k) {
      final ctx = FocusManager.instance.primaryFocus?.context;
      var found = false;
      ctx?.visitAncestorElements((e) {
        found = e.widget.key == ValueKey(k);
        return !found;
      });
      return found;
    }

    Future<void> press(LogicalKeyboardKey k) async {
      await t.sendKeyEvent(k);
      await t.pump(const Duration(milliseconds: 400));
    }

    await press(LogicalKeyboardKey.arrowUp);
    expect(state.osd.visible, isTrue);
    expect(engine.calls, isNot(contains('pause')), reason: '«Up» only looks');
    expect(key('tv-panel'), findsOneWidget);
    // A TV is full screen and has a volume of its own.
    for (final k in ['osd-fullscreen', 'osd-volume']) {
      expect(key(k), findsNothing);
    }
    final panel = t.getRect(key('tv-panel'));
    // No plate any more: the picture is seen between the drops.
    expect(panel.height, lessThan(540 / 3));
    // The ring stands in the middle of the picture.
    expect(t.getCenter(key('osd-play')).dx, closeTo(480, 1));
    expect(on('osd-play'), isTrue);
    // Only the button in focus says its word.
    final word = find.text('Subtitles');
    expect(word, findsNothing);
    await press(LogicalKeyboardKey.arrowRight);
    expect(on('osd-fwd10'), isTrue);
    await press(LogicalKeyboardKey.arrowRight);
    expect(on('osd-subtitles'), isTrue);
    expect(word, findsOneWidget);
    await press(LogicalKeyboardKey.arrowRight);
    expect(on('osd-audio'), isTrue);
    expect(word, findsNothing);
    for (final k in ['osd-subtitles', 'osd-fwd10', 'osd-play', 'osd-back10']) {
      await press(LogicalKeyboardKey.arrowLeft);
      expect(on(k), isTrue, reason: k);
    }
    await press(LogicalKeyboardKey.arrowLeft);
    await press(LogicalKeyboardKey.arrowLeft);
    expect(on('osd-previous'), isTrue, reason: 'the end of the row');
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.arrowRight);
    expect(on('osd-play'), isTrue);
    await press(LogicalKeyboardKey.select);
    expect(engine.calls, contains('pause'));
    await press(LogicalKeyboardKey.arrowDown);
    expect(on('osd-scrubber'), isTrue);
    await press(LogicalKeyboardKey.arrowDown);
    expect(state.osd.panel, OsdPanel.subtitles);
    await close(t);
  });

  testWidgets('a long pause leaves the ring and the time, a key brings the '
      'panel back', (t) async {
    final state = await open(t);
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await t.pump(_s);
    expect(engine.calls, contains('pause'));
    final time = find.byKey(const ValueKey('tv-panel-time'));
    await t.pump(const Duration(seconds: 28));
    expect(time, findsNothing);
    await t.pump(const Duration(seconds: 2));
    await t.pump(_s);
    expect(time, findsOneWidget);
    expect(state.osd.visible, isTrue);
    double seen(String k) => t
        .widgetList<AnimatedOpacity>(
          find.ancestor(
            of: find.byKey(ValueKey(k)),
            matching: find.byType(AnimatedOpacity),
          ),
        )
        .fold(1, (a, o) => a * o.opacity);
    expect(seen('osd-title'), 0);
    expect(seen('osd-play'), 1);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await t.pump(_s);
    expect(time, findsNothing);
    expect(seen('osd-title'), 1);
    await close(t);
  });

  for (final (uri, word) in [
    ('https://nas/film.mkv', true),
    ('file:///film.mkv', false),
  ]) {
    testWidgets('waiting: nothing, the ring, then a word: $uri', (t) async {
      t.view.physicalSize = const Size(1920, 1080);
      t.view.devicePixelRatio = 2;
      addTearDown(t.view.reset);
      Widget waiting(bool on) => MaterialApp(
        home: on
            ? TvWaiting(word: localFolderOf(uri) == null ? 'Waiting' : null)
            : const SizedBox(),
      );
      await t.pumpWidget(waiting(true));
      final ring = find.byKey(const ValueKey('tv-waiting'));
      final said = find.byKey(const ValueKey('tv-waiting-word'));
      await t.pump(const Duration(milliseconds: 350));
      expect(ring, findsNothing, reason: 'a short stop does not blink');
      await t.pump(const Duration(milliseconds: 100));
      expect(t.getCenter(ring), const Offset(480, 270));
      expect(said, findsNothing);
      await t.pump(const Duration(seconds: 5));
      expect(said, word ? findsOneWidget : findsNothing);
      expect(t.getCenter(ring), const Offset(480, 270));
      await t.pumpWidget(waiting(false));
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('elsewhere the arrows do what they did', (t) async {
    final state = await open(t, tv: false);
    expect(state.thread, isNull);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    expect(seeks(), hasLength(1));
    expect(state.osd.visible, isTrue);
    await close(t);
  });

  testWidgets('two hours take about twenty seconds; a chapter holds it', (
    t,
  ) async {
    var at = Duration.zero;
    final seen = <Duration>[];
    final thread = TvThread(
      position: () => at,
      duration: () => const Duration(hours: 2),
      playing: () => true,
      seek: (to) => at = to,
      pause: () {},
      resume: () {},
      chapters: const [
        PlaybackChapter(start: Duration.zero),
        PlaybackChapter(start: Duration(minutes: 31, seconds: 7)),
      ],
    );
    thread.addListener(() => seen.add(thread.at));
    thread.down(1);
    var spent = Duration.zero;
    const step = Duration(milliseconds: 20);
    while (thread.at < const Duration(hours: 2)) {
      await t.pump(step);
      spent += step;
      expect(spent, lessThan(_s * 30));
    }
    thread.up();
    expect(spent, greaterThan(_s * 15));
    expect(spent, lessThan(_s * 23));
    expect(seen, contains(const Duration(minutes: 31, seconds: 7)));
    thread.dispose();
  });

  testWidgets('one message of a phone is a whole hold', (t) async {
    final thread = TvThread(
      position: () => _s * 100,
      duration: () => _s * 1000,
      playing: () => true,
      seek: (_) => fail('not yet'),
      pause: () {},
      resume: () {},
    );
    thread
      ..down(-1)
      ..again()
      ..up();
    expect(thread.open, isTrue);
    expect(thread.at, _s * 90);
    thread.dispose();
  });
}

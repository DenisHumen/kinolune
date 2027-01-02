// SPDX-License-Identifier: MPL-2.0
//
// BUG-803: the network goes away while music from a server plays. The engine
// skips what it cannot open and would run through the whole queue in
// silence: the track waits for its source instead and goes on from its place.
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/src/engine/source_check.dart';
import 'package:pa_player/testing.dart';

const _length = Duration(minutes: 3);

void main() {
  late FakePlayerEngine engine;
  late MusicPlayerController c;
  late SourceAnswer answer;
  late List<String> asked;

  List<PlayRequest> tracks(String folder) => [
    for (var i = 0; i < 4; i++)
      PlayRequest(uri: '$folder/$i.flac', itemId: '$i', title: 'Track $i'),
  ];

  setUp(() {
    engine = FakePlayerEngine(loadedDuration: _length);
    c = MusicPlayerController(engineFactory: ({bool video = true}) => engine);
    answer = SourceAnswer.gives;
    asked = [];
    final ask = MusicPlayerController.ask;
    MusicPlayerController.ask = (uri) async {
      asked.add(uri);
      return answer;
    };
    addTearDown(() => MusicPlayerController.ask = ask);
  });

  void at(Duration position) => engine.emit(
    (s) => s.copyWith(position: position, duration: _length, playing: true),
  );
  void goesTo(int index) =>
      engine.emit((s) => s.copyWith(playlistIndex: index, playing: true));
  int opened() => engine.calls.where((e) => e.startsWith('open:')).length;

  Future<void> play(WidgetTester t, {String from = 'http://h/a'}) async {
    await c.play(tracks(from), index: 1);
    await t.pump();
    at(const Duration(seconds: 1));
    at(const Duration(seconds: 40));
  }

  testWidgets('the track waits for the network and goes on from its place', (
    t,
  ) async {
    await play(t);
    answer = SourceAnswer.away;
    goesTo(2);
    goesTo(3);
    await t.pump();
    expect(asked, ['http://h/a/1.flac']);
    expect(c.queue.position, 1);
    expect(c.position, const Duration(seconds: 40));
    expect(c.waitsForSource, isTrue);
    expect((c.playing, c.buffering, c.slow), (true, true, true));
    expect(c.recent.map((r) => r.title), ['Track 1'], reason: 'not skipped');

    await t.pump(const Duration(seconds: 20));
    expect(opened(), 1);
    answer = SourceAnswer.gives;
    await t.pump(const Duration(seconds: 5));
    await t.pump();
    expect(c.waitsForSource, isFalse);
    expect(opened(), 2);
    expect(engine.calls.last, contains(':40000'));
    expect(c.queue.position, 1);
    expect(c.recent.map((r) => r.title), ['Track 1']);
    c.dispose();
  });

  testWidgets('pause ends the waiting, play goes on from the place', (t) async {
    await play(t);
    answer = SourceAnswer.away;
    goesTo(2);
    await t.pump();
    c.pause();
    expect((c.playing, c.waitsForSource), (false, false));
    answer = SourceAnswer.gives;
    await t.pump(const Duration(minutes: 1));
    expect(opened(), 1);
    c.resume();
    await t.pump();
    expect(engine.calls.last, contains(':40000'));
    c.dispose();
  });

  testWidgets('nobody waits for ever', (t) async {
    await play(t);
    answer = SourceAnswer.away;
    goesTo(2);
    for (var i = 0; i < 130; i++) {
      await t.pump(const Duration(seconds: 5));
    }
    expect((c.playing, c.waitsForSource), (false, false));
    expect(c.position, const Duration(seconds: 40));
    c.dispose();
  });

  testWidgets('a cut track goes on, a broken one is left out', (t) async {
    await play(t);
    goesTo(2);
    await t.pump();
    await t.pump();
    // Its server is there: the network was away for a moment.
    expect(opened(), 2);
    expect(engine.calls.last, contains(':40000'));
    expect((c.queue.position, c.playing), (1, true));
    // It breaks at the same place again: the file is broken.
    at(const Duration(seconds: 1));
    at(const Duration(seconds: 40));
    goesTo(2);
    await t.pump();
    await t.pump();
    expect(c.queue.position, 2);
    expect(opened(), 2);
    c.dispose();
  });

  testWidgets('a track that fails has its source asked once', (t) async {
    await play(t);
    answer = SourceAnswer.refuses;
    engine.emit(
      (s) => s.copyWith(
        playing: false,
        error: const PlaybackError(PlaybackErrorCode.openFailed),
      ),
    );
    await t.pump();
    for (var i = 0; i < 5; i++) {
      engine.emit((s) => s.copyWith(buffering: i.isEven));
      await t.pump();
    }
    expect(asked, hasLength(1));
    expect(c.waitsForSource, isFalse);
    // The next one is not taken for a broken one.
    goesTo(2);
    at(const Duration(seconds: 3));
    await t.pump();
    expect(asked, hasLength(1));
    expect(c.queue.position, 2);
    c.dispose();
  });

  testWidgets('it plays while its source is asked, unless paused', (t) async {
    await play(t);
    answer = SourceAnswer.away;
    engine.emit((s) => s.copyWith(playing: false, completed: true));
    expect((c.playing, c.position), (true, const Duration(seconds: 40)));
    c.pause();
    expect(c.playing, isFalse);
    await t.pump();
    expect(opened(), 1);
    // Without a network still: Play waits, and the place is kept.
    c.resume();
    await t.pump();
    engine.emit((s) => s.copyWith(playing: false, completed: true));
    await t.pump();
    await t.pump();
    expect(c.position, const Duration(seconds: 40));
    c.dispose();
  });

  testWidgets('a track at its end is followed by the next one', (t) async {
    await play(t);
    at(_length - const Duration(milliseconds: 200));
    // The place of the next track may come before its number.
    at(Duration.zero);
    goesTo(2);
    expect(c.queue.position, 2);
    expect(asked, isEmpty);
    c.dispose();
  });

  testWidgets('a track that says nothing has its source asked', (t) async {
    await play(t);
    at(_length);
    goesTo(2);
    await t.pump(const Duration(seconds: 14));
    expect(asked, isEmpty);
    answer = SourceAnswer.away;
    await t.pump(const Duration(seconds: 2));
    expect(asked, ['http://h/a/2.flac']);
    expect(c.waitsForSource, isTrue);
    expect(c.position, Duration.zero);
    c.dispose();
  });

  testWidgets('«next» leaves the waiting track', (t) async {
    await play(t);
    answer = SourceAnswer.away;
    goesTo(2);
    await t.pump();
    c.next();
    await t.pump();
    expect(c.queue.position, 2);
    expect(c.waitsForSource, isFalse);
    c.dispose();
  });

  testWidgets('a track that stands still says so after a moment', (t) async {
    await play(t);
    engine.emit((s) => s.copyWith(buffering: true));
    await t.pump(const Duration(seconds: 1));
    expect(c.slow, isFalse);
    await t.pump(const Duration(seconds: 2));
    expect(c.slow, isTrue);
    engine.emit((s) => s.copyWith(buffering: false));
    expect(c.slow, isFalse);
    c.dispose();
  });

  testWidgets('files of this device are not asked about', (t) async {
    await play(t, from: '/music');
    goesTo(2);
    await t.pump(const Duration(minutes: 1));
    expect(asked, isEmpty);
    expect(c.queue.position, 2);
    c.dispose();
  });
}

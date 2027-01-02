// SPDX-License-Identifier: MPL-2.0
//
// SRV-031: the player away from home. A film that stops goes on in a lower
// quality from the same place and with the same audio track and subtitles,
// and is itself again when the connection allows; subtitles that cannot go
// along keep the file; a server that cannot make it changes nothing.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

const _full = 'http://127.0.0.1:1/t/3/Films/Dune.mkv';

class _Source implements QualitySource {
  bool away = true;
  bool known = true;
  int? kbps = 6000;

  /// So many of the next requests the network loses.
  int lost = 0;
  bool free = true;

  /// The subtitles inside the file are text.
  bool text = true;
  final asked = <String>[];

  @override
  int? get fileKbps => 50000;

  @override
  Future<QualityLink> link() async =>
      QualityLink(away: away, kbps: kbps, known: known);

  @override
  Future<String?> uriAt(int kbps, {int? audio, int? subtitle}) async {
    asked.add(subtitle == null ? '$kbps/$audio' : '$kbps/$audio/$subtitle');
    if (lost > 0) {
      lost--;
      throw const FormatException('network');
    }
    if (subtitle != null && !text) return null;
    return free ? '$_full/$kbps/index.m3u8' : null;
  }
}

void main() {
  late FakePlayerEngine engine;
  late _Source source;

  Future<void> open(WidgetTester t, {List<MediaTrack> subs = const []}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1280, 720);
    addTearDown(t.view.reset);
    source = _Source();
    engine = FakePlayerEngine(loadedDuration: const Duration(hours: 2))
      ..openAudioTracks = const [
        MediaTrack(id: '1', language: 'en'),
        MediaTrack(id: '2', language: 'uk'),
      ]
      ..embeddedSubtitles = subs;
    await t.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          request: PlayRequest(
            uri: _full,
            title: 'Dune',
            subtitles: const [],
            quality: source,
          ),
          onProgress: (_, _) {},
          engineFactory: ({bool video = true}) => engine,
          captionStyleLoader: () async => null,
        ),
      ),
    );
    await t.pump();
  }

  Future<void> seconds(WidgetTester t, int n, {bool buffering = false}) async {
    engine.emit((s) => s.copyWith(buffering: buffering, playing: true));
    for (var i = 0; i < n; i++) {
      await t.pump(const Duration(seconds: 1));
    }
  }

  Future<void> close(WidgetTester t) => t.pumpWidget(const SizedBox());

  testWidgets('down when it stops, back when there is room', (t) async {
    await open(t);
    await seconds(t, 12);
    expect(engine.uris, [_full]);
    engine
      ..emit((s) => s.copyWith(audioTrack: s.audioTracks[1]))
      ..advance(const Duration(minutes: 30));
    await seconds(t, 6, buffering: true);
    expect(engine.uris, ['$_full/4000/index.m3u8']);
    expect(source.asked, ['4000/1'], reason: 'the chosen audio track');
    expect(
      engine.calls.lastWhere((c) => c.startsWith('open:')),
      startsWith('open:1:0:1800000:'),
    );

    source.kbps = 200000;
    await seconds(t, 75);
    expect(engine.uris, [_full]);
    expect(
      engine.state.value.position,
      greaterThan(const Duration(minutes: 29)),
    );
    await close(t);
  });

  testWidgets('a long wait is told in words, a short one is not (BUG-722)', (
    t,
  ) async {
    await open(t);
    final word = find.byKey(const ValueKey('player-waiting-network'));
    await seconds(t, 4, buffering: true);
    expect(word, findsNothing);
    await seconds(t, 2, buffering: true);
    expect(word, findsOneWidget);
    await seconds(t, 1);
    expect(word, findsNothing);
    await seconds(t, 2, buffering: true);
    expect(word, findsNothing, reason: 'a new wait begins from the start');
    await close(t);
  });

  testWidgets('at home nothing changes', (t) async {
    await open(t);
    source.away = false;
    await seconds(t, 12);
    await seconds(t, 30, buffering: true);
    expect(engine.uris, [_full]);
    expect(source.asked, isEmpty);
    await close(t);
  });

  const english = MediaTrack(id: '3', language: 'en');
  const ukrainian = MediaTrack(id: '4', language: 'uk');
  const carried = MediaTrack(id: '9', language: 'uk');

  testWidgets('subtitles inside the file go along and come back', (t) async {
    await open(t, subs: const [english, ukrainian]);
    await seconds(t, 12);
    engine
      ..emit((s) => s.copyWith(subtitleTrack: ukrainian))
      ..embeddedSubtitles = const [carried];
    await seconds(t, 6, buffering: true);
    expect(engine.uris, ['$_full/4000/index.m3u8']);
    expect(source.asked.single, endsWith('/1'), reason: 'the second ones');
    await seconds(t, 3);
    expect(engine.state.value.subtitleTrack, carried);

    source.kbps = 200000;
    engine.embeddedSubtitles = const [english, ukrainian];
    await seconds(t, 75);
    expect(engine.uris, [_full]);
    expect(engine.state.value.subtitleTrack, ukrainian);
    await close(t);
  });

  const pictures = MediaTrack(
    id: '5',
    language: 'uk',
    codec: 'hdmv_pgs_subtitle',
  );

  Future<void> downWithPictures(WidgetTester t) async {
    await open(t, subs: const [english, pictures]);
    await seconds(t, 12);
    engine
      ..emit((s) => s.copyWith(subtitleTrack: pictures))
      ..embeddedSubtitles = const [];
    await seconds(t, 6, buffering: true);
    expect(engine.uris, ['$_full/4000/index.m3u8']);
    expect(source.asked.single, endsWith('/1'));
  }

  PlayerScreenState player(WidgetTester t) =>
      t.state<PlayerScreenState>(find.byType(PlayerScreen));

  testWidgets('subtitles that are pictures are in the video', (t) async {
    await downWithPictures(t);
    await seconds(t, 10);
    expect(engine.uris, isNot([_full]), reason: 'no track is missed');
    expect(player(t).drawnSubtitle, pictures);

    source.kbps = 200000;
    engine.embeddedSubtitles = const [english, pictures];
    await seconds(t, 75);
    expect(engine.uris, [_full]);
    expect(engine.state.value.subtitleTrack, pictures);
    expect(player(t).drawnSubtitle, isNull);
    await close(t);
  });

  testWidgets('drawn subtitles can be turned off', (t) async {
    await downWithPictures(t);
    await player(t).selectSubtitle(pictures);
    expect(source.asked, hasLength(1), reason: 'already chosen');
    await player(t).selectSubtitle(MediaTrack.off);
    await seconds(t, 3);
    expect(source.asked.last, '4000/0');
    expect(source.asked, hasLength(2));
    expect(player(t).drawnSubtitle, isNull);

    // The file again: they stay off.
    source.kbps = 200000;
    engine.embeddedSubtitles = const [english, pictures];
    await seconds(t, 75);
    expect(engine.uris, [_full]);
    expect(engine.state.value.subtitleTrack?.isOff ?? true, isTrue);
    await close(t);
  });

  testWidgets('a server that cannot take them along: the file', (t) async {
    await open(t, subs: const [english]);
    source.text = false;
    await seconds(t, 12);
    engine.emit((s) => s.copyWith(subtitleTrack: english));
    await seconds(t, 30, buffering: true);
    expect(engine.uris, [_full]);
    expect(source.asked, hasLength(1));
    await close(t);
  });

  testWidgets('a player that does not show them there: the file', (t) async {
    await open(t, subs: const [english]);
    await seconds(t, 12);
    engine
      ..emit((s) => s.copyWith(subtitleTrack: english))
      ..embeddedSubtitles = const [];
    await seconds(t, 6, buffering: true);
    expect(engine.uris, isNot([_full]));
    engine.embeddedSubtitles = const [english];
    await seconds(t, 8);
    expect(engine.uris, [_full]);
    expect(engine.state.value.subtitleTrack, english);
    await seconds(t, 30, buffering: true);
    expect(engine.uris, [_full], reason: 'not tried again');
    await close(t);
  });

  testWidgets('no free place at the server: the film as it is', (t) async {
    await open(t);
    source.free = false;
    await seconds(t, 12);
    await seconds(t, 60, buffering: true);
    expect(engine.uris, [_full]);
    expect(source.asked, hasLength(1), reason: 'not asked again and again');
    await close(t);
  });

  testWidgets('a lost connection keeps the lower quality (BUG-791)', (t) async {
    await open(t);
    await seconds(t, 12);
    await seconds(t, 6, buffering: true);
    expect(engine.uris, ['$_full/4000/index.m3u8']);
    source
      ..away = false
      ..known = false;
    await seconds(t, 30, buffering: true);
    expect(engine.uris, ['$_full/4000/index.m3u8']);
    source.known = true;
    await seconds(t, 2);
    expect(engine.uris, [_full], reason: 'at home now');
    await close(t);
  });

  testWidgets('a request the network lost is made again (BUG-791)', (t) async {
    await open(t);
    source.lost = 1;
    await seconds(t, 12);
    await seconds(t, 6, buffering: true);
    expect(engine.uris, [_full]);
    expect(source.asked, hasLength(1));
    await seconds(t, 30, buffering: true);
    expect(source.asked.length, greaterThan(1));
    expect(engine.uris, isNot([_full]));
    await close(t);
  });

  testWidgets('a lower quality without its server opens again (BUG-791)', (
    t,
  ) async {
    await open(t);
    await seconds(t, 12);
    engine.advance(const Duration(minutes: 30));
    await seconds(t, 6, buffering: true);
    const lower = ['$_full/4000/index.m3u8'];
    expect(engine.uris, lower);
    int opens() => engine.calls.where((c) => c.startsWith('open:')).length;
    Future<void> fail() async {
      engine.emit(
        (s) => s.copyWith(
          error: const PlaybackError(PlaybackErrorCode.sourceAway, 'gone'),
        ),
      );
      await t.pump(const Duration(seconds: 1));
      await t.pump();
    }

    final before = opens();
    await fail();
    expect(engine.uris, lower);
    expect(opens(), before + 1);
    expect(engine.state.value.error, isNull);
    expect(
      engine.calls.lastWhere((c) => c.startsWith('open:')),
      startsWith('open:1:0:1800000:'),
    );

    // In vain again and again: the film as it is.
    for (var i = 0; i < 40 && engine.uris.single != _full; i++) {
      await fail();
    }
    expect(engine.uris, [_full]);
    expect(opens(), before + 3);
    await close(t);
  });

  testWidgets('a lower quality that does not open: the film again', (t) async {
    await open(t);
    await seconds(t, 12);
    await seconds(t, 6, buffering: true);
    expect(engine.uris, isNot([_full]));
    engine.emit(
      (s) => s.copyWith(
        error: PlaybackError(PlaybackErrorCode.values.first, 'gone'),
      ),
    );
    await seconds(t, 2);
    expect(engine.uris, [_full]);
    await close(t);
  });
}

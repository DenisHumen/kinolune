// SPDX-License-Identifier: MPL-2.0
//
// SRV-031: the player away from home. A film that stops goes on in a lower
// quality from the same place and with the same audio track, and is itself
// again when the connection allows; subtitles inside the file keep the
// file; a server that cannot make it changes nothing.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

const _full = 'http://127.0.0.1:1/t/3/Films/Dune.mkv';

class _Source implements QualitySource {
  bool away = true;
  int? kbps = 6000;
  bool free = true;
  final asked = <String>[];

  @override
  int? get fileKbps => 50000;

  @override
  Future<QualityLink> link() async => QualityLink(away: away, kbps: kbps);

  @override
  Future<String?> uriAt(int kbps, {int? audio}) async {
    asked.add('$kbps/$audio');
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

  testWidgets('at home nothing changes', (t) async {
    await open(t);
    source.away = false;
    await seconds(t, 12);
    await seconds(t, 30, buffering: true);
    expect(engine.uris, [_full]);
    expect(source.asked, isEmpty);
    await close(t);
  });

  testWidgets('subtitles inside the file keep the file', (t) async {
    const sub = MediaTrack(id: '3', language: 'uk');
    await open(t, subs: const [sub]);
    await seconds(t, 12);
    engine.emit((s) => s.copyWith(subtitleTrack: sub));
    await seconds(t, 30, buffering: true);
    expect(engine.uris, [_full]);
    expect(source.asked, isEmpty);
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

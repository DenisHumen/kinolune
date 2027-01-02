// SPDX-License-Identifier: MPL-2.0
//
// BUG-802 on real libmpv, over the network:
// * a film whose server is slow to answer is «buffering» until it moves: the
//   screen shows that it waits, and the quality may be lowered;
// * a piece of a lower quality that is refused for a while is asked for again
//   and not left out.
//
// Skipped unless PA_LIBMPV_TESTS=1 and PA_TEST_FFMPEG=<ffmpeg> are set (see
// player_end_libmpv_test.dart).
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:pa_player/pa_player.dart';

final _enabled = Platform.environment['PA_LIBMPV_TESTS'] == '1';
final _ffmpeg = Platform.environment['PA_TEST_FFMPEG'];

void main() {
  final skip = _enabled && _ffmpeg != null
      ? false
      : 'set PA_LIBMPV_TESTS=1 and PA_TEST_FFMPEG';
  late Directory tmp;
  late HttpServer server;
  late MediaKitEngine e;

  /// What the server does before it gives the file of this name.
  late Future<bool> Function(String name) gives;
  final asked = <String>[];

  Future<void> start(List<String> ffmpeg) async {
    mk.MediaKit.ensureInitialized(
      libmpv: Platform.environment['LIBMPV_LIBRARY_PATH'],
    );
    tmp = await Directory.systemTemp.createTemp('pa_bug802_');
    final made = await Process.run(_ffmpeg!, [
      ...['-v', 'error', '-y', '-f', 'lavfi'],
      ...['-i', 'testsrc2=size=320x240:rate=24:duration=24'],
      ...ffmpeg,
    ], workingDirectory: tmp.path);
    expect(made.exitCode, 0, reason: '${made.stderr}');
    asked.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    unawaited(
      server.forEach((request) async {
        final name = request.uri.pathSegments.last;
        asked.add(name);
        final response = request.response;
        if (await gives(name)) {
          final bytes = await File('${tmp.path}/$name').readAsBytes();
          response.contentLength = bytes.length;
          response.add(bytes);
        } else {
          response.statusCode = HttpStatus.gatewayTimeout;
        }
        await response.close().catchError((Object _) {});
      }),
    );
    e = MediaKitEngine(
      video: false,
      mpvOptions: const {'vid': 'auto', 'vo': 'null', 'ao': 'null'},
    );
    addTearDown(() async {
      await e.dispose();
      await server.close(force: true);
      await tmp.delete(recursive: true);
    });
  }

  Future<void> until(bool Function(EngineState s) there, String what) async {
    final deadline = DateTime.now().add(const Duration(seconds: 60));
    while (!there(e.state.value)) {
      if (DateTime.now().isAfter(deadline)) fail('$what: ${asked.join(' ')}');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  test(
    'a film that is slow to open waits, and says so until it moves',
    () async {
      final answer = Completer<bool>();
      gives = (_) => answer.future;
      await start(['-c:v', 'mpeg4', 'slow.mkv']);
      await e.open([
        'http://127.0.0.1:${server.port}/slow.mkv',
      ], autoLoadSubtitles: false);
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(e.state.value.buffering, isTrue, reason: '$i');
      }
      answer.complete(true);
      await until((s) => !s.buffering, 'still waits');
      expect(e.state.value.position, greaterThan(Duration.zero));
      expect(e.state.value.playing, isTrue);
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'BUG-804: paused while it opens, it stands ready',
    () async {
      final answer = Completer<bool>();
      gives = (_) => answer.future;
      await start(['-c:v', 'mpeg4', 'slow.mkv']);
      await e.open([
        'http://127.0.0.1:${server.port}/slow.mkv',
      ], autoLoadSubtitles: false);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await e.pause();
      expect(e.state.value.buffering, isTrue);
      answer.complete(true);
      await until((s) => !s.buffering, 'still waits');
      expect(e.state.value.playing, isFalse);
      expect(e.state.value.duration, greaterThan(Duration.zero));
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'a refused piece is asked for until it is there',
    () async {
      var refused = 0;
      gives = (name) async {
        if (name != '2.m4s' || refused >= 12) return true;
        refused++;
        await Future<void>.delayed(const Duration(milliseconds: 100));
        return false;
      };
      await start([
        ...['-c:v', 'mpeg4', '-g', '48', '-f', 'hls', '-hls_time', '2'],
        ...['-hls_segment_type', 'fmp4', '-hls_playlist_type', 'vod'],
        ...['-hls_segment_filename', '%d.m4s', 'index.m3u8'],
      ]);
      await e.open([
        'http://127.0.0.1:${server.port}/index.m3u8',
      ], autoLoadSubtitles: false);
      await until((s) => s.position > const Duration(seconds: 8), 'stands');
      expect(refused, 12);
      expect(asked.where((n) => n == '2.m4s').length, 13);
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

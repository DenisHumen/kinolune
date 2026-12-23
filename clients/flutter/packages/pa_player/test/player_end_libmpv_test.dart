// SPDX-License-Identifier: MPL-2.0
//
// BUG-233 on real libmpv: a server that goes away in the middle of the file
// ends playback as `completed`, with the position where it stopped. The
// player screen tells that from the end by the position.
//
// Skipped unless PA_LIBMPV_TESTS=1 and PA_TEST_FFMPEG=<ffmpeg> are set:
//   PA_LIBMPV_TESTS=1 PA_TEST_FFMPEG=<ffmpeg> \
//     LIBMPV_LIBRARY_PATH=<dir>/libmpv.so.2 \
//     flutter test test/player_end_libmpv_test.dart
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

  test(
    'a source lost in the middle: completed far from the end',
    () async {
      mk.MediaKit.ensureInitialized(
        libmpv: Platform.environment['LIBMPV_LIBRARY_PATH'],
      );
      final tmp = await Directory.systemTemp.createTemp('pa_bug233_');
      final path = '${tmp.path}/Lost.Test.2026.mkv';
      final made = await Process.run(_ffmpeg!, [
        ...['-v', 'error', '-y', '-f', 'lavfi'],
        ...['-i', 'testsrc2=size=320x240:rate=24:duration=60'],
        ...['-c:v', 'mpeg4', path],
      ]);
      expect(made.exitCode, 0, reason: '${made.stderr}');
      final bytes = await File(path).readAsBytes();

      // The first tenth of the file, then the connection is cut; whoever asks
      // for more is refused.
      final cut = bytes.length ~/ 10;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      unawaited(
        server.forEach((request) async {
          final range = RegExp(
            r'bytes=(\d+)-',
          ).firstMatch(request.headers.value('range') ?? '');
          final from = int.parse(range?.group(1) ?? '0');
          final socket = await request.response.detachSocket(
            writeHeaders: false,
          );
          if (from < cut) {
            socket.write(
              'HTTP/1.1 206 Partial Content\r\n'
              'Accept-Ranges: bytes\r\n'
              'Content-Type: video/x-matroska\r\n'
              'Content-Length: ${bytes.length - from}\r\n'
              'Content-Range: bytes $from-${bytes.length - 1}/${bytes.length}'
              '\r\n\r\n',
            );
            socket.add(bytes.sublist(from, cut));
            await socket.flush().catchError((Object _) {});
          }
          socket.destroy();
        }),
      );

      final e = MediaKitEngine(
        video: false,
        mpvOptions: const {'vid': 'auto', 'vo': 'null', 'ao': 'null'},
      );
      try {
        await e.open([
          'http://127.0.0.1:${server.port}/lost.mkv',
        ], autoLoadSubtitles: false);
        final deadline = DateTime.now().add(const Duration(seconds: 90));
        while (!e.state.value.completed) {
          if (DateTime.now().isAfter(deadline)) fail('not completed');
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        await Future<void>.delayed(const Duration(milliseconds: 300));
        final s = e.state.value;
        expect(s.duration, greaterThan(const Duration(seconds: 55)));
        expect(s.position, greaterThan(const Duration(seconds: 1)));
        expect(s.position, lessThan(const Duration(seconds: 30)));
        expect(s.playing, isFalse);
        expect(s.error, isNull, reason: 'libmpv does not call it an error');
      } finally {
        await e.dispose();
        await server.close(force: true);
        await tmp.delete(recursive: true);
      }
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

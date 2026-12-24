// SPDX-License-Identifier: MPL-2.0
//
// BUG-296 on real libmpv: a seek back in the last moment of the file. What
// the engine says (playing or paused) is what libmpv does.
//
// Skipped unless PA_LIBMPV_TESTS=1 and PA_TEST_FFMPEG=<ffmpeg> are set:
//   PA_LIBMPV_TESTS=1 PA_TEST_FFMPEG=<ffmpeg> \
//     LIBMPV_LIBRARY_PATH=<dir>/libmpv.so.2 \
//     flutter test test/seek_at_end_libmpv_test.dart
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
    'a seek around the end: the state is what libmpv does',
    () async {
      mk.MediaKit.ensureInitialized(
        libmpv: Platform.environment['LIBMPV_LIBRARY_PATH'],
      );
      final tmp = await Directory.systemTemp.createTemp('pa_bug296_');
      final path = '${tmp.path}/tone.flac';
      final made = await Process.run(_ffmpeg!, [
        ...['-v', 'error', '-y', '-f', 'lavfi'],
        ...['-i', 'sine=frequency=440:duration=6', path],
      ]);
      expect(made.exitCode, 0, reason: '${made.stderr}');

      final e = MediaKitEngine(video: false, mpvOptions: const {'ao': 'null'});
      Future<void> wait(int ms) =>
          Future<void>.delayed(Duration(milliseconds: ms));
      final wrong = <String>[];
      try {
        await e.open([path], autoLoadSubtitles: false);
        await wait(500);
        // One second is left after the seek: from well before the end to
        // well after it.
        for (var ms = 600; ms <= 1300; ms += 25) {
          await e.play();
          await e.seek(const Duration(seconds: 5));
          await wait(ms);
          await e.seek(const Duration(seconds: 1));
          await wait(300);
          final from = e.state.value.position;
          await wait(500);
          final moves =
              e.state.value.position - from > const Duration(milliseconds: 200);
          if (moves != e.state.value.playing) {
            wrong.add('$ms ms: moves $moves, playing ${e.state.value.playing}');
          }
        }
      } finally {
        await e.dispose();
        await tmp.delete(recursive: true);
      }
      expect(wrong, isEmpty);
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

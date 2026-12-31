// SPDX-License-Identifier: MPL-2.0
//
// BUG-480 on real libmpv: a paused video is moved to its very end. Play must
// then say that it is over, not stand still for ever.
//
// Skipped unless PA_LIBMPV_TESTS=1 and PA_TEST_FFMPEG=<ffmpeg> are set:
//   PA_LIBMPV_TESTS=1 PA_TEST_FFMPEG=<ffmpeg> \
//     LIBMPV_LIBRARY_PATH=<dir>/libmpv.so.2 \
//     flutter test test/play_at_end_libmpv_test.dart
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
    'paused, moved to the end, then Play: the item is over',
    () async {
      mk.MediaKit.ensureInitialized(
        libmpv: Platform.environment['LIBMPV_LIBRARY_PATH'],
      );
      final tmp = await Directory.systemTemp.createTemp('pa_bug480_');
      final path = '${tmp.path}/End.Test.2026.mkv';
      final made = await Process.run(_ffmpeg!, [
        ...['-v', 'error', '-y', '-f', 'lavfi'],
        ...['-i', 'testsrc2=size=320x240:rate=24:duration=20'],
        ...['-f', 'lavfi', '-i', 'anullsrc=r=48000:cl=stereo', '-t', '20'],
        ...['-c:v', 'mpeg4', '-c:a', 'aac', path],
      ]);
      expect(made.exitCode, 0, reason: '${made.stderr}');

      final e = MediaKitEngine(
        video: false,
        mpvOptions: const {'vid': 'auto', 'vo': 'null', 'ao': 'null'},
      );
      Future<void> wait(int ms) =>
          Future<void>.delayed(Duration(milliseconds: ms));
      try {
        await e.open([path], autoLoadSubtitles: false);
        await wait(700);
        await e.pause();
        await wait(300);
        await e.seek(const Duration(seconds: 20));
        await wait(1000);
        await e.play();
        await wait(700);
        expect(e.state.value.completed, isTrue);
        expect(e.state.value.playing, isFalse);

        // From a place before the end it plays on as always.
        await e.seek(const Duration(seconds: 16));
        await wait(300);
        await e.play();
        await wait(700);
        expect(e.state.value.completed, isFalse);
        expect(e.state.value.playing, isTrue);

        // Another file: the place in this one never shows as a place there.
        final seen = <Duration>[];
        void note() => seen.add(e.state.value.position);
        e.state.addListener(note);
        await e.open(
          [path],
          start: const Duration(seconds: 5),
          autoLoadSubtitles: false,
        );
        await wait(700);
        e.state.removeListener(note);
        expect(seen, isNotEmpty);
        expect(seen, everyElement(lessThan(const Duration(seconds: 8))));
      } finally {
        await e.dispose();
        await tmp.delete(recursive: true);
      }
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 1)),
  );
}

// SPDX-License-Identifier: MPL-2.0
//
// BUG-444 on real libmpv: a queue continued from the middle of a track starts
// there once. When the queue repeats, the track plays from its beginning.
//
// Skipped unless PA_LIBMPV_TESTS=1 and PA_TEST_FFMPEG=<ffmpeg> are set:
//   PA_LIBMPV_TESTS=1 PA_TEST_FFMPEG=<ffmpeg> \
//     LIBMPV_LIBRARY_PATH=<dir>/libmpv.so.2 \
//     flutter test test/start_once_libmpv_test.dart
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

  for (final (name, tracks, repeat) in [
    ('two tracks, repeat all', 2, QueueRepeat.all),
    ('one track, repeat all', 1, QueueRepeat.all),
    ('one track, repeat one', 1, QueueRepeat.one),
  ]) {
    test(
      'starts in the middle once: $name',
      () async {
        mk.MediaKit.ensureInitialized(
          libmpv: Platform.environment['LIBMPV_LIBRARY_PATH'],
        );
        final tmp = await Directory.systemTemp.createTemp('pa_bug444_');
        final files = [for (var i = 0; i < tracks; i++) '${tmp.path}/$i.wav'];
        for (final f in files) {
          final made = await Process.run(_ffmpeg!, [
            ...['-v', 'error', '-y', '-f', 'lavfi'],
            ...['-i', 'sine=frequency=440:duration=3', f],
          ]);
          expect(made.exitCode, 0, reason: '${made.stderr}');
        }
        final e = MediaKitEngine(
          video: false,
          mpvOptions: const {'ao': 'null'},
        );
        // (track, position) as reported.
        final seen = <(int, Duration)>[];
        e.state.addListener(() {
          final s = e.state.value;
          seen.add((s.playlistIndex, s.position));
        });
        try {
          await e.setRepeat(repeat);
          await e.open(files, start: const Duration(seconds: 2));
          await Future<void>.delayed(Duration(seconds: tracks * 3));
          const middle = Duration(milliseconds: 1500);
          final first = seen.indexWhere((x) => x.$2 > middle);
          expect(first, isNonNegative, reason: 'it started in the middle');
          // Back at the first track after the end: from its beginning.
          final again = seen
              .skip(first)
              .where(
                (x) =>
                    x.$1 == 0 &&
                    x.$2 > const Duration(milliseconds: 50) &&
                    x.$2 < middle,
              );
          expect(again, isNotEmpty);
        } finally {
          await e.dispose();
          await tmp.delete(recursive: true);
        }
      },
      skip: skip,
      timeout: const Timeout(Duration(minutes: 1)),
    );
  }
}

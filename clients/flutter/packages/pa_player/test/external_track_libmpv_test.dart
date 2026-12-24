// SPDX-License-Identifier: MPL-2.0
//
// BUG-289 on real libmpv: subtitles mpv finds beside the video are marked as
// a file of their own, as those the library adds are.
//
// Skipped unless PA_LIBMPV_TESTS=1 and PA_TEST_FFMPEG are set, see
// disc_libmpv_test.dart.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';

final _enabled = Platform.environment['PA_LIBMPV_TESTS'] == '1';
final _ffmpeg = Platform.environment['PA_TEST_FFMPEG'];

void main() {
  setUpAll(() {
    if (_enabled) ensurePaPlayerInitialized();
  });

  test(
    'a subtitle file beside the video is external, the one inside is not',
    () async {
      final tmp = Directory.systemTemp.createTempSync('pa_ext_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      const cue = '1\n00:00:00,000 --> 00:00:02,000\nHi\n';
      final inside = File('${tmp.path}/inside/x.srt')
        ..createSync(recursive: true)
        ..writeAsStringSync(cue);
      File('${tmp.path}/film.ru.srt').writeAsStringSync(cue);
      final film = '${tmp.path}/film.mkv';
      final r = await Process.run(_ffmpeg!, [
        '-v', 'error', '-y', //
        '-f', 'lavfi', '-i', 'color=c=red:s=160x120:r=10:d=3', //
        '-i', inside.path, '-map', '0:v', '-map', '1:s', //
        '-c:v', 'mpeg2video', '-c:s', 'srt', film,
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');

      final engine = MediaKitEngine(
        video: false,
        mpvOptions: const {'vid': 'auto', 'vo': 'null', 'ao': 'null'},
      );
      addTearDown(engine.dispose);
      await engine.open([film], play: false);
      List<bool> external() => [
        for (final t in engine.state.value.subtitleTracks) t.external,
      ];
      final deadline = DateTime.now().add(const Duration(seconds: 20));
      while (!external().contains(true) && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(external(), unorderedEquals([false, true]));
    },
    skip: _enabled && _ffmpeg != null
        ? null
        : 'needs PA_LIBMPV_TESTS=1 PA_TEST_FFMPEG=<ffmpeg>',
  );
}

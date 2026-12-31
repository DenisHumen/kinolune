// SPDX-License-Identifier: MPL-2.0
//
// BUG-633 on real libmpv: subtitles mpv switched on by itself stay on in the
// state of the player when media_kit is told to take another track.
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
    'the default subtitles are not «off» after the audio is chosen',
    () async {
      final tmp = Directory.systemTemp.createTempSync('pa_sub_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final text = File('${tmp.path}/x.srt')
        ..writeAsStringSync('1\n00:00:00,000 --> 00:00:09,000\nHi\n');
      final film = '${tmp.path}/film.mkv';
      final r = await Process.run(_ffmpeg!, [
        '-v', 'error', '-y', //
        '-f', 'lavfi', '-i', 'color=c=red:s=160x120:r=10:d=9', //
        '-f', 'lavfi', '-i', 'sine=440:d=9', //
        '-f', 'lavfi', '-i', 'sine=880:d=9', //
        '-i', text.path, '-map', '0', '-map', '1', '-map', '2', '-map', '3', //
        '-c:v', 'mpeg2video', '-c:a', 'pcm_s16le', '-c:s', 'srt', //
        '-disposition:s:0', 'default', film,
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');

      final engine = MediaKitEngine(
        video: false,
        mpvOptions: const {
          'vid': 'auto', 'vo': 'null', 'ao': 'null', 'sid': 'auto', //
        },
      );
      addTearDown(engine.dispose);
      bool on() => engine.state.value.subtitleTrack?.isOff == false;
      Future<void> until(bool Function() ready) async {
        final deadline = DateTime.now().add(const Duration(seconds: 20));
        while (!ready() && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(ready(), isTrue, reason: '${engine.state.value.subtitleTrack}');
      }

      await engine.open([film], play: false);
      await until(on);
      await engine.setAudioTrack(engine.state.value.audioTracks.last);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(on(), isTrue);
    },
    skip: _enabled && _ffmpeg != null
        ? null
        : 'needs PA_LIBMPV_TESTS=1 PA_TEST_FFMPEG=<ffmpeg>',
  );
}

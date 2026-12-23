// SPDX-License-Identifier: MPL-2.0
//
// PLAY-DSK-007 "done when" on real libmpv: the subtitle and deinterlacing
// settings reach mpv's properties on a test sample, an interlaced MPEG-2
// with an ASS and an SRT track. (Zoom modes are Flutter's BoxFit around
// the video texture, not mpv properties: osd_test.dart.)
//
// Needs libmpv and an ffmpeg to make the media, so it is skipped unless
// PA_LIBMPV_TESTS=1 and PA_TEST_FFMPEG are set:
//   PA_LIBMPV_TESTS=1 PA_TEST_FFMPEG=<ffmpeg> \
//     LIBMPV_LIBRARY_PATH=<dir>/libmpv.so.2 \
//     flutter test test/props_libmpv_test.dart
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:pa_player/pa_player.dart';

final _enabled = Platform.environment['PA_LIBMPV_TESTS'] == '1';
final _ffmpeg = Platform.environment['PA_TEST_FFMPEG'];

const _ass = '''[Script Info]
ScriptType: v4.00+
PlayResX: 720
PlayResY: 576

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Sign,Sans,40,&H0000FFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,2,0,8,10,10,10,1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:00.00,0:00:20.00,Sign,,0,0,0,,{\\pos(360,60)}Styled sign
''';

const _srt = '''1
00:00:00,000 --> 00:00:20,000
Plain line
''';

/// 20 s of interlaced MPEG-2 (720x576, 25 fps, top field first) with an
/// ASS track (Russian) and an SRT track (English).
Future<String> _sample(Directory dir, {required bool interlaced}) async {
  File('${dir.path}/signs.ass').writeAsStringSync(_ass);
  File('${dir.path}/plain.srt').writeAsStringSync(_srt);
  final path = '${dir.path}/Props.Test.${interlaced ? 'i' : 'p'}.mkv';
  final r = await Process.run(_ffmpeg!, [
    '-v',
    'error',
    '-y',
    '-f',
    'lavfi',
    '-i',
    'testsrc2=size=720x576:rate=50:duration=20',
    '-i',
    '${dir.path}/signs.ass',
    '-i',
    '${dir.path}/plain.srt',
    '-map',
    '0:v',
    '-map',
    '1:s',
    '-map',
    '2:s',
    if (interlaced) ...[
      '-vf',
      'tinterlace=interleave_top,fieldorder=tff',
      '-flags',
      '+ilme+ildct',
    ] else ...[
      '-r',
      '25',
    ],
    '-c:v',
    'mpeg2video',
    '-b:v',
    '4M',
    '-c:s:0',
    'ass',
    '-c:s:1',
    'srt',
    '-metadata:s:s:0',
    'language=rus',
    '-metadata:s:s:1',
    'language=eng',
    path,
  ]);
  if (r.exitCode != 0) fail('ffmpeg: ${r.stderr}');
  return path;
}

Future<void> _until(
  Future<bool> Function() done,
  String what, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!await done()) {
    if (DateTime.now().isAfter(deadline)) fail('timed out: $what');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

// The video path of the app (subtitle renderer, deinterlacing), without a
// Flutter texture: vo=null.
MediaKitEngine _engine() => MediaKitEngine(
  videoTexture: false,
  mpvOptions: const {'vid': 'auto', 'vo': 'null', 'ao': 'null'},
);

Future<String> _prop(MediaKitEngine e, String name) async =>
    (await (e.player.platform as mk.NativePlayer).getProperty(name)).trim();

Future<void> _open(MediaKitEngine e, String path) async {
  await e.open([path], autoLoadSubtitles: false);
  await _until(
    () async =>
        e.state.value.error != null ||
        e.state.value.position > const Duration(milliseconds: 500),
    'play $path',
  );
  expect(e.state.value.error, isNull);
}

MediaTrack _track(MediaKitEngine e, String codec) => e
    .state
    .value
    .subtitleTracks
    .firstWhere((t) => t.codec == codec, orElse: () => fail('no $codec track'));

void main() {
  final skip = _enabled && _ffmpeg != null
      ? false
      : 'set PA_LIBMPV_TESTS=1 and PA_TEST_FFMPEG';
  late Directory tmp;

  setUpAll(() {
    if (skip != false) return;
    mk.MediaKit.ensureInitialized(
      libmpv: Platform.environment['LIBMPV_LIBRARY_PATH'],
    );
  });
  setUp(() async {
    if (skip != false) return;
    tmp = await Directory.systemTemp.createTemp('pa_props_');
  });
  tearDown(() async {
    if (skip != false) return;
    await tmp.delete(recursive: true);
  });

  test('subtitles: who draws them, delay and HDR peak reach mpv', () async {
    final e = _engine();
    try {
      await _open(e, await _sample(tmp, interlaced: false));
      await _until(
        () async => e.state.value.subtitleTracks.length == 2,
        'two subtitle tracks',
      );

      // A plain SRT track: our overlay draws it in the user's style, from
      // the lines mpv hands over; mpv does not draw it.
      await e.setSubtitleTrack(_track(e, 'subrip'));
      await _until(
        () async => await _prop(e, 'sub-visibility') == 'no',
        'SRT: mpv hides it',
      );
      expect(await _prop(e, 'sub-ass'), 'no');
      expect(e.state.value.subtitleRenderer, SubtitleRenderer.overlay);
      await _until(
        () async => e.state.value.subtitleLines.join().contains('Plain line'),
        'SRT lines reach the overlay',
      );

      // A styled ASS track: libmpv draws it with its own styles.
      await e.setSubtitleTrack(_track(e, 'ass'));
      await _until(
        () async => await _prop(e, 'sub-visibility') == 'yes',
        'ASS: mpv draws it',
      );
      expect(await _prop(e, 'sub-ass'), 'yes');
      expect(e.state.value.subtitleRenderer, SubtitleRenderer.engine);

      // «Override ASS styles»: the same track goes to the overlay.
      await e.setSubtitleRendering(
        const SubtitleRenderOptions(overrideAssStyle: true, hdrPeakNits: 250),
      );
      await _until(
        () async => await _prop(e, 'sub-visibility') == 'no',
        'ASS with styles overridden: the overlay draws it',
      );
      expect(e.state.value.subtitleRenderer, SubtitleRenderer.overlay);
      expect(double.parse(await _prop(e, 'sub-hdr-peak')), 250);
      expect(double.parse(await _prop(e, 'image-subs-hdr-peak')), 250);

      await e.setSubtitleDelay(const Duration(milliseconds: 250));
      expect(double.parse(await _prop(e, 'sub-delay')), closeTo(0.25, 1e-6));
      expect(e.state.value.subtitleDelay, const Duration(milliseconds: 250));
      await e.setSubtitleDelay(const Duration(milliseconds: -1500));
      expect(double.parse(await _prop(e, 'sub-delay')), closeTo(-1.5, 1e-6));

      await e.setSubtitleTrack(MediaTrack.off);
      await _until(() async => await _prop(e, 'sid') == 'no', 'subtitles off');
    } finally {
      await e.dispose();
    }
  }, skip: skip);

  test('BUG-265: a Windows-1251 file, given or found by mpv', () async {
    final film = await _sample(tmp, interlaced: false);
    // «Ёлки-палки».
    final old = File('${tmp.path}/Props.Test.p.ru.srt')
      ..writeAsBytesSync([
        ...'1\n00:00:00,000 --> 00:00:20,000\n'.codeUnits,
        ...[0xA8, 0xEB, 0xEA, 0xE8, 0x2D, 0xEF, 0xE0, 0xEB, 0xEA, 0xE8, 0x0A],
      ]);
    for (final found in [false, true]) {
      final e = _engine();
      try {
        await e.open([film], autoLoadSubtitles: found);
        await _until(
          () async => e.state.value.position > Duration.zero,
          'play $film',
        );
        if (!found) await e.addExternalSubtitle(old.path);
        var copy = '';
        await _until(() async {
          final count = int.parse(await _prop(e, 'track-list/count'));
          final files = [
            for (var i = 0; i < count; i++)
              if (await _prop(e, 'track-list/$i/external') == 'yes')
                (
                  await _prop(e, 'track-list/$i/id'),
                  // A file given by the app is a URL there.
                  Uri.parse(
                    await _prop(e, 'track-list/$i/external-filename'),
                  ).toFilePath(),
                ),
          ];
          // Only the copy is left in the list.
          if (files.length != 1 || files.single.$2 == old.path) return false;
          await e.player.setSubtitleTrack(
            mk.SubtitleTrack(files.single.$1, null, null),
          );
          copy = files.single.$2;
          return true;
        }, 'the copy is loaded (found: $found)');
        await _until(
          () async => await _prop(e, 'sub-text') == 'Ёлки-палки',
          'readable text (found: $found)',
        );
        expect(File(copy).existsSync(), isTrue);
      } finally {
        await e.dispose();
      }
    }
  }, skip: skip);

  test('deinterlacing: bwdif only for interlaced frames', () async {
    for (final interlaced in [true, false]) {
      final e = _engine();
      try {
        await _open(e, await _sample(tmp, interlaced: interlaced));
        expect(await _prop(e, 'deinterlace'), 'auto');
        await _until(
          () async =>
              await _prop(e, 'deinterlace-active') ==
              (interlaced ? 'yes' : 'no'),
          'deinterlace-active for ${interlaced ? 'interlaced' : 'progressive'}',
        );
      } finally {
        await e.dispose();
      }
    }
  }, skip: skip);
}

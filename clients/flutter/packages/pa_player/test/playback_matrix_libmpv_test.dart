// SPDX-License-Identifier: MPL-2.0
//
// QA-003: the libmpv column of the playback matrix. Plays every sample of
// tools/qa/media the way a person would: open, 10 s (or the whole file),
// seek back, switch the audio and subtitle tracks. No window and no sound
// device: vo=null, ao=null.
//
// Started by tools/qa/playback/matrix.py, which writes the cases and turns
// the results into the table; a red cell is judged there, not here. This
// test fails only when the player itself breaks.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:pa_player/pa_player.dart';

final _env = Platform.environment;
const _target = Duration(seconds: 10);

class _Wrong implements Exception {
  _Wrong(this.what);
  final String what;
}

Future<void> _until(
  bool Function() done,
  String what, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!done()) {
    if (DateTime.now().isAfter(deadline)) throw _Wrong(what);
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
}

String _s(Duration d) => '${(d.inMilliseconds / 1000).toStringAsFixed(1)} s';

/// One sample; the steps that were reached.
Future<Map<String, String>> _play(Map<String, dynamic> c, String path) async {
  final steps = <String, String>{};
  final e = MediaKitEngine(
    videoTexture: false,
    mpvOptions: const {'vid': 'auto', 'vo': 'null', 'ao': 'null'},
  );
  EngineState s() => e.state.value;
  Future<String> prop(String name) async =>
      (await (e.player.platform as mk.NativePlayer).getProperty(name)).trim();
  void sameTracks() {
    for (final (key, tracks) in [
      ('audio', s().audioTracks),
      ('subtitles', s().subtitleTracks),
    ]) {
      final want = c[key] as int?;
      if (want != null && tracks.length != want) {
        throw _Wrong('$key tracks: ${tracks.length}, not $want');
      }
    }
  }

  Future<void> decoded(String property, String what) async {
    for (var i = 0; i < 100; i++) {
      if ((int.tryParse(await prop(property)) ?? 0) > 0) return;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    throw _Wrong('no decoded $what');
  }

  void noError() {
    final error = s().error;
    if (error != null) throw _Wrong('error: $error');
  }

  Future<void> movesOn(String after) async {
    final from = s().position;
    await _until(
      () =>
          s().error != null ||
          s().completed ||
          s().position >= from + const Duration(milliseconds: 300),
      'stands still after $after at ${_s(from)}',
    );
    noError();
  }

  // Far enough from the end for the next step, also when it was reached.
  Future<void> rewind() async {
    final to = s().duration * 0.2;
    await e.seek(to);
    if (!s().playing) await e.play();
    await _until(
      () =>
          s().error != null ||
          (!s().completed &&
              s().position < s().duration * 0.6 &&
              s().position >= to - const Duration(seconds: 1)),
      'seek to ${_s(to)} of ${_s(s().duration)} did not land',
    );
    noError();
  }

  Future<void> step(String name, Future<bool> Function() run) async {
    try {
      steps[name] = await run() ? 'ok' : '-';
    } on _Wrong catch (w) {
      steps[name] = w.what;
      rethrow;
    }
  }

  try {
    await step('open', () async {
      await e.open([path], autoLoadSubtitles: false);
      await _until(
        () =>
            s().error != null || s().completed || s().position > Duration.zero,
        c['fails'] == true ? 'no error for a broken file' : 'does not start',
      );
      if (c['fails'] == true) {
        if (s().error == null) throw _Wrong('no error for a broken file');
        return true;
      }
      noError();
      // Decoded, not only named by the container.
      if (c['video'] == true) await decoded('video-out-params/w', 'picture');
      if ((c['audio'] as int? ?? 0) > 0) {
        await decoded('audio-params/samplerate', 'sound');
      }
      sameTracks();
      return true;
    });
    if (c['fails'] == true) {
      return steps..addAll({'play': '-', 'seek': '-', 'tracks': '-'});
    }

    await step('play', () async {
      final clock = Stopwatch()..start();
      await _until(
        () => s().error != null || s().completed || s().position >= _target,
        'stopped at ${_s(s().position)}',
        timeout: _target * 3,
      );
      noError();
      final reached = s().position;
      final seconds = c['seconds'] as num?;
      if (seconds != null &&
          reached < _target &&
          reached.inMilliseconds < seconds * 1000 - 500) {
        throw _Wrong('ended at ${_s(reached)} of $seconds s');
      }
      if (clock.elapsed < reached * 0.5 - const Duration(seconds: 1)) {
        throw _Wrong('${_s(reached)} played in ${_s(clock.elapsed)}');
      }
      return true;
    });

    await step('seek', () async {
      if (s().duration <= Duration.zero) throw _Wrong('no duration');
      await rewind();
      await movesOn('the seek');
      return true;
    });

    await step('tracks', () async {
      sameTracks(); // still there after the end of the file
      final audio = s().audioTracks, subs = s().subtitleTracks;
      if (audio.length < 2 && subs.isEmpty) return false;
      if (audio.length > 1) {
        await rewind();
        final other = audio.firstWhere((t) => t.id != s().audioTrack?.id);
        await e.setAudioTrack(other);
        await _until(
          () => s().audioTrack?.id == other.id,
          'audio track ${other.id} is not selected',
        );
        await movesOn('audio track ${other.id}');
      }
      for (final t in subs) {
        await rewind();
        await e.setSubtitleTrack(t);
        await _until(
          () => s().subtitleTrack?.id == t.id,
          'subtitle track ${t.id} is not selected',
        );
        await movesOn('subtitle track ${t.id}');
      }
      return true;
    });
  } on _Wrong {
    // In [steps].
  } finally {
    await e.dispose();
  }
  return steps;
}

void main() {
  final caseFile = _env['PA_MATRIX_CASES'];
  final skip = _env['PA_LIBMPV_TESTS'] == '1' && caseFile != null
      ? false
      : 'started by tools/qa/playback/matrix.py';

  test(
    'every sample plays, seeks and switches tracks',
    () async {
      mk.MediaKit.ensureInitialized(libmpv: _env['LIBMPV_LIBRARY_PATH']);
      final only = _env['PA_MATRIX_ONLY']?.split(',').toSet();
      final cases = (jsonDecode(File(caseFile!).readAsStringSync()) as List)
          .cast<Map<String, dynamic>>()
          .where((c) => only == null || only.contains(c['id']))
          .toList();
      final results = <Map<String, Object>>[];
      for (final c in cases) {
        final steps = await _play(c, '${_env['PA_MATRIX_MEDIA']}/${c['path']}');
        // ignore: avoid_print
        print('MATRIX ${c['id']} ${jsonEncode(steps)}');
        results.add({'id': c['id'] as String, 'steps': steps});
      }
      expect(results, isNotEmpty);
      File(_env['PA_MATRIX_OUT']!).writeAsStringSync(
        jsonEncode({
          'platform': Platform.operatingSystem,
          'engine': 'libmpv',
          'results': results,
        }),
      );
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 40)),
  );
}

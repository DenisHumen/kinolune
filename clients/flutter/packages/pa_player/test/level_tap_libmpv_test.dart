// SPDX-License-Identifier: MPL-2.0
//
// PLAY-023: the measuring filter on real libmpv, against [PcmWindowMeter]
// on the same samples: times, levels, the subwoofer channel, a seek, the
// sound left as it was, and an end without a hang.
//
// Needs libmpv, so it is skipped unless PA_LIBMPV_TESTS=1:
//   PA_LIBMPV_TESTS=1 LIBMPV_LIBRARY_PATH=<path of libmpv> \
//     flutter test test/level_tap_libmpv_test.dart
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pa_haptics/pa_haptics.dart';
import 'package:pa_player/pa_player.dart';

final _enabled =
    Platform.environment['PA_LIBMPV_TESTS'] == '1' && !Platform.isWindows;
const _rate = 48000;

/// [seconds] of a 50 Hz tone, on for the second half of every second, in
/// channel [on] of [channels] (null: in all).
List<double> _pulses(int seconds, int channels, {int? on}) => [
  for (var i = 0; i < seconds * _rate; i++)
    for (var c = 0; c < channels; c++)
      (on == null || on == c) && i % _rate >= _rate ~/ 2
          ? 0.4 * sin(2 * pi * 50 * i / _rate)
          : 0.0,
];

/// 16-bit WAVE_FORMAT_EXTENSIBLE.
void _writeWav(String path, List<double> samples, int channels) {
  final out = ByteData(68 + samples.length * 2);
  void tag(int at, String s) {
    for (var i = 0; i < 4; i++) {
      out.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  void u16(int at, int v) => out.setUint16(at, v, Endian.little);
  void u32(int at, int v) => out.setUint32(at, v, Endian.little);
  tag(0, 'RIFF');
  u32(4, 60 + samples.length * 2);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  u32(16, 40);
  u16(20, 0xFFFE);
  u16(22, channels);
  u32(24, _rate);
  u32(28, _rate * channels * 2);
  u16(32, channels * 2);
  u16(34, 16);
  u16(36, 22);
  u16(38, 16);
  u32(40, channels == 6 ? 0x3F : 0x3);
  // KSDATAFORMAT_SUBTYPE_PCM.
  const guid = [1, 0, 0, 0, 0, 0, 16, 0, 128, 0, 0, 170, 0, 56, 155, 113];
  for (var i = 0; i < 16; i++) {
    out.setUint8(44 + i, guid[i]);
  }
  tag(60, 'data');
  u32(64, samples.length * 2);
  for (var i = 0; i < samples.length; i++) {
    out.setInt16(68 + i * 2, (samples[i] * 32767).round(), Endian.little);
  }
  File(path).writeAsBytesSync(out.buffer.asUint8List());
}

MediaKitEngine _engine([Map<String, String> options = const {}]) =>
    MediaKitEngine(
      videoTexture: false,
      mpvOptions: {'vo': 'null', 'ao': 'null', ...options},
    );

Future<void> _until(bool Function() done, String what) async {
  final deadline = DateTime.now().add(const Duration(seconds: 30));
  while (!done()) {
    if (DateTime.now().isAfter(deadline)) fail('too long: $what');
    await Future<void>.delayed(const Duration(milliseconds: 30));
  }
}

void main() {
  late Directory dir;

  setUpAll(() {
    if (!_enabled) return;
    ensurePaPlayerInitialized();
    dir = Directory.systemTemp.createTempSync('pa_play023_');
  });
  tearDownAll(() {
    if (_enabled) dir.deleteSync(recursive: true);
  });

  /// Plays [samples] to the end and compares every window with the
  /// reference by time.
  Future<void> compare(List<double> samples, int channels) async {
    final file = '${dir.path}/pulses$channels.wav';
    _writeWav(file, samples, channels);
    final want = PcmWindowMeter(
      sampleRate: _rate,
      channels: channels,
    ).add(samples);
    final engine = _engine();
    final got = <SoundWindow>[];
    try {
      final tap = engine.soundLevels!;
      expect(await tap.start(), isTrue);
      await engine.open([file]);
      await _until(() {
        got.addAll(tap.read());
        return engine.state.value.completed;
      }, 'the end of the file');
    } finally {
      await engine.dispose();
    }
    expect(got.length, greaterThan(want.length * 0.9));
    var compared = 0;
    for (final w in got) {
      final near = want
          .where((r) => (r.time - w.time).abs() < 0.0065)
          .firstOrNull;
      // The edges of a pulse depend on where the windows are cut.
      final phase = w.time % 0.5;
      if (near == null || phase < 0.06 || phase > 0.44) continue;
      compared++;
      if (near.full < -100) {
        expect(w.full, lessThan(-80), reason: '$w, not $near');
      } else {
        // 12 ms is a part of a period of 50 Hz: the cut matters a little.
        expect(w.full, closeTo(near.full, 4), reason: '$w, not $near');
        expect(w.low, closeTo(near.low, 4), reason: '$w, not $near');
      }
    }
    expect(compared, greaterThan(100));
    double mean(Iterable<SoundWindow> all) {
      final loud = [
        for (final w in all)
          if (w.full > -30) w.full,
      ];
      return loud.reduce((a, b) => a + b) / loud.length;
    }

    expect(mean(got), closeTo(mean(want), 0.7), reason: 'the mono weights');
  }

  test('stereo: the times and levels of the reference', () async {
    await compare(_pulses(3, 2), 2);
  }, skip: !_enabled);

  test('5.1 with sound in the subwoofer only', () async {
    await compare(_pulses(3, 6, on: 3), 6);
  }, skip: !_enabled);

  test('a seek: windows of the new place, and the clock is near', () async {
    final file = '${dir.path}/long.wav';
    _writeWav(file, _pulses(20, 2), 2);
    final engine = _engine();
    try {
      final tap = engine.soundLevels!;
      var jumps = 0;
      tap.jumps.addListener(() => jumps++);
      expect(await tap.start(), isTrue);
      await engine.open([file]);
      await _until(() => tap.read().isNotEmpty, 'the first windows');
      final before = jumps;
      await engine.seek(const Duration(seconds: 12));
      expect(jumps, before + 1);
      final got = <SoundWindow>[];
      await _until(() {
        got.addAll(tap.read());
        return got.any((w) => w.time > 12.3);
      }, 'windows after the seek');
      final heard = (await tap.heard())!;
      // Read again: while `heard` was asked for, the sound went on, on a
      // busy computer past the windows read before it.
      got.addAll(tap.read());
      expect(heard, inInclusiveRange(11.8, 13.5));
      expect(got.last.time, greaterThan(heard), reason: 'measured ahead');
      // Off and on again while it plays.
      await tap.stop();
      expect(await tap.start(), isTrue);
      await _until(() => tap.read().isNotEmpty, 'windows once more');
    } finally {
      await engine.dispose().timeout(const Duration(seconds: 10));
    }
  }, skip: !_enabled);

  test('the sound itself is not changed', () async {
    final file = '${dir.path}/same.wav';
    _writeWav(file, _pulses(2, 2), 2);
    Future<Uint8List> render(String name, {required bool measured}) async {
      final out = '${dir.path}/$name.wav';
      final engine = _engine({
        'ao': 'pcm',
        'ao-pcm-file': out,
        'audio-format': 'float',
        'audio-samplerate': '$_rate',
      });
      try {
        if (measured) expect(await engine.soundLevels!.start(), isTrue);
        await engine.open([file]);
        await _until(() => engine.state.value.completed, name);
      } finally {
        await engine.dispose();
      }
      // mpv closes the file a moment after the engine is gone, and only then
      // writes its length into the header.
      final wav = File(out);
      Uint8List bytes() => wav.readAsBytesSync();
      await _until(() {
        final b = bytes();
        return b.length > 8 &&
            ByteData.sublistView(b).getUint32(4, Endian.little) == b.length - 8;
      }, 'the end of $out');
      return bytes();
    }

    final plain = await render('plain', measured: false);
    final measured = await render('measured', measured: true);
    expect(measured, plain);
  }, skip: !_enabled);
}

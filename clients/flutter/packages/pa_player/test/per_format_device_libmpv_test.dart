// SPDX-License-Identifier: MPL-2.0
//
// MUS-009, Android: a USB DAC is taken anew for every format. Real libmpv
// plays files of several formats, the DAC is a fake one.
//
//   PA_LIBMPV_TESTS=1 LIBMPV_LIBRARY_PATH=<dir>/libmpv.so.2 \
//     flutter test test/per_format_device_libmpv_test.dart
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/src/engine/exclusive_device.dart';

final _enabled = Platform.environment['PA_LIBMPV_TESTS'] == '1';

/// Takes whole numbers at up to 48 kHz.
class _Dac implements ExclusiveDevice {
  final asked = <String>[];
  bool held = false;
  void Function()? unplug;

  @override
  bool get perFormat => true;

  @override
  Future<Map<String, String>?> take({
    required void Function() onLost,
    AudioShape? shape,
  }) async {
    asked.add('${shape!.sampleRate} ${shape.format}');
    unplug = onLost;
    held = shape.wholeBits != null && shape.sampleRate <= 48000;
    return held ? const {'audio-exclusive': 'yes'} : null;
  }

  @override
  Map<String, String> get shared => const {'audio-exclusive': 'no'};

  @override
  Future<void> give() async => held = false;

  @override
  List<int> takesRates(List<int> wanted) => const [];

  @override
  Duration get linger => Duration.zero;
}

/// Quiet stereo, long enough not to end during the test.
String _wav(Directory dir, int rate, {bool float = false}) {
  final width = float ? 4 : 2;
  final data = Uint8List(rate * 2 * width * 30);
  final h = ByteData(44);
  void tag(int at, String s) {
    for (var i = 0; i < 4; i++) {
      h.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  tag(0, 'RIFF');
  h.setUint32(4, 36 + data.length, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  h.setUint32(16, 16, Endian.little);
  h.setUint16(20, float ? 3 : 1, Endian.little);
  h.setUint16(22, 2, Endian.little);
  h.setUint32(24, rate, Endian.little);
  h.setUint32(28, rate * 2 * width, Endian.little);
  h.setUint16(32, 2 * width, Endian.little);
  h.setUint16(34, 8 * width, Endian.little);
  tag(36, 'data');
  h.setUint32(40, data.length, Endian.little);
  final file = File('${dir.path}/$rate-$float.wav')
    ..writeAsBytesSync([...h.buffer.asUint8List(), ...data]);
  return file.path;
}

Future<void> _until(bool Function() ok, String what) async {
  final end = DateTime.now().add(const Duration(seconds: 15));
  while (!ok()) {
    if (DateTime.now().isAfter(end)) fail('never: $what');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  setUpAll(() {
    if (_enabled) ensurePaPlayerInitialized();
  });

  test('every format is asked for, and only a match is bit-perfect', () async {
    final dir = Directory.systemTemp.createTempSync('dac');
    addTearDown(() => dir.deleteSync(recursive: true));
    final dac = _Dac();
    final engine = MediaKitEngine(
      video: false,
      mpvOptions: const {'ao': 'null'},
      device: dac,
    );
    addTearDown(engine.dispose);
    await engine.setAudioProfile(
      const AudioProfile(exclusive: true, replayGain: ReplayGainMode.off),
    );
    await engine.open([
      _wav(dir, 44100),
      _wav(dir, 48000),
      _wav(dir, 44100, float: true),
      _wav(dir, 96000),
      _wav(dir, 44100),
    ]);
    await _until(() => engine.bitPerfect, '44.1 kHz is bit-perfect');
    expect(dac.asked, ['44100 s16']);

    await engine.jump(1);
    await _until(
      () => dac.asked.length == 2 && engine.bitPerfect,
      '48 kHz is bit-perfect',
    );
    for (final (i, name) in [(2, 'float'), (3, '96 kHz')]) {
      await engine.jump(i);
      await _until(
        () => dac.asked.length == i + 1 && !engine.bitPerfect,
        '$name is shared',
      );
      expect(dac.held, isFalse);
    }
    await engine.jump(4);
    await _until(() => engine.bitPerfect, 'the next one fits again');
    expect(dac.asked, [
      '44100 s16',
      '48000 s16',
      '44100 float',
      '96000 s16',
      '44100 s16',
    ]);

    // The HDMI receiver is libmpv's own business here, as before.
    await engine.setAudioPassthrough('ac3');
    final mpv = engine.player.platform! as mk.NativePlayer;
    expect(await mpv.getProperty('audio-spdif'), 'ac3');
    expect(dac.asked, hasLength(5));

    // Paused, the DAC belongs to everyone; playing on, it is taken again.
    await engine.pause();
    await _until(() => !dac.held, 'given back on a pause');
    await engine.play();
    await _until(() => dac.held && engine.bitPerfect, 'taken again');

    // Unplugged: the music plays on, the shared way.
    dac.unplug!();
    await _until(() => !engine.bitPerfect, 'shared without the DAC');
    final at = engine.state.value.position;
    await _until(() => engine.state.value.position > at, 'it plays on');
  }, skip: _enabled ? false : 'PA_LIBMPV_TESTS=1 runs it');
}

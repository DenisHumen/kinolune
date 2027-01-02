// SPDX-License-Identifier: MPL-2.0
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/src/engine/exclusive_output.dart';

void main() {
  const failure = (
    prefix: 'ao',
    text: "Failed to initialize audio driver 'wasapi'",
  );

  test('the device is owned only while music plays', () {
    final e = ExclusiveOutput();
    expect(e.active, isFalse);
    e.wanted = true;
    expect(e.active, isTrue);
    e.playing = false;
    expect(e.active, isFalse);
  });

  test('ALSA: an unplugged DAC is given up, in any language', () {
    final e = ExclusiveOutput()..wanted = true;
    expect(e.refusedBy(prefix: 'ao/alsa', text: 'pcm recover'), isFalse);
    expect(
      e.refusedBy(
        prefix: 'ao/alsa',
        text: 'snd_pcm_status: Geräte nicht gefunden',
      ),
      isTrue,
    );
    expect(e.active, isFalse);
  });

  test('a busy device: shared output until the next start', () {
    final e = ExclusiveOutput()..wanted = true;
    expect(
      e.refusedBy(prefix: 'ao/wasapi', text: 'Bad device retry failed'),
      isFalse,
    );
    expect(e.refusedBy(prefix: failure.prefix, text: failure.text), isTrue);
    expect(e.active, isFalse);
    // The shared output fails too: an ordinary failure.
    expect(e.refusedBy(prefix: failure.prefix, text: failure.text), isFalse);
    e.retry();
    expect(e.active, isTrue);
  });

  test('a player that shares the device ignores its failures', () {
    final e = ExclusiveOutput();
    expect(e.refusedBy(prefix: failure.prefix, text: failure.text), isFalse);
  });

  group('unchanged samples', () {
    Map<String, String> p({
      String rate = '44100',
      String outRate = '44100',
      String format = 's16',
      String outFormat = 's16',
      String channels = 'stereo',
      String af = '',
      String ao = 'wasapi',
    }) => {
      'current-ao': ao,
      'af': af,
      'audio-params/samplerate': rate,
      'audio-out-params/samplerate': outRate,
      'audio-params/channels': channels,
      'audio-out-params/channels': 'stereo',
      'audio-params/format': format,
      'audio-out-params/format': outFormat,
    };

    test('the same format, planar or not, or a wider one', () {
      expect(ExclusiveOutput.unchanged(p()), isTrue);
      expect(ExclusiveOutput.unchanged(p(format: 's16p')), isTrue);
      expect(ExclusiveOutput.unchanged(p(outFormat: 's32')), isTrue);
      expect(
        ExclusiveOutput.unchanged(p(format: 's32', outFormat: 's32')),
        isTrue,
      );
    });

    test('CoreAudio takes floats, which keep 24 bits', () {
      expect(ExclusiveOutput.unchanged(p(outFormat: 'float')), isTrue);
      expect(
        ExclusiveOutput.unchanged(p(format: 's32', outFormat: 'float')),
        isTrue,
      );
      expect(
        ExclusiveOutput.unchanged(p(format: 'doublep', outFormat: 'float')),
        isFalse,
      );
      expect(ExclusiveOutput.exactBits('float'), 24);
      expect(ExclusiveOutput.exactBits('s32'), 32);
    });

    test('anything that changes them', () {
      for (final changed in [
        p(outRate: '48000'), // resampled
        p(channels: 'mono'),
        p(format: 's32'), // 24 bits into 16
        p(format: 'floatp'), // MP3
        p(af: 'equalizer'),
        p(ao: ''),
        <String, String>{},
      ]) {
        expect(ExclusiveOutput.unchanged(changed), isFalse, reason: '$changed');
      }
    });
  });
}

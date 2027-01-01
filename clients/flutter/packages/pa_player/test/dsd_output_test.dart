// SPDX-License-Identifier: MPL-2.0
//
// MUS-010: which files are DSD, which devices take it as it is, and what the
// player says about it. The playback itself: dsd_libmpv_test.dart.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/src/engine/exclusive_device.dart';
import 'package:pa_player/src/engine/exclusive_output.dart';
import 'package:pa_player/src/engine/mac_exclusive_device.dart';
import 'package:pa_player/testing.dart';

/// `/proc/asound/card1/stream0` of a DAC that is known for DSD.
const _usbDac = '''
Some DAC at usb-0000:00:14.0-2, high speed : USB Audio

Playback:
  Status: Stop
  Interface 1
    Altset 1
    Format: S32_LE
    Channels: 2
    Endpoint: 0x05 (5 OUT) (ASYNC)
    Rates: 44100, 48000, 88200, 96000, 176400, 192000
    Bits: 32
  Interface 1
    Altset 2
    Format: S16_LE
    Channels: 2
    Rates: 44100, 352800
  Interface 1
    Altset 3
    Format: SPECIAL DSD_U32_BE
    Channels: 2
    Rates: 384000

Capture:
  Status: Stop
  Interface 2
    Altset 1
    Format: S24_3LE
    Channels: 2
    Rates: 705600
''';

class _DsdEngine extends FakePlayerEngine
    implements DsdEngine, BitPerfectEngine {
  @override
  DsdStream? dsdStream;

  @override
  bool bitPerfect = true;

  @override
  int get exactBits => 24;
}

void main() {
  test('a DSD file by its name', () {
    for (final yes in [
      '/music/a.dsf',
      r'C:\Music\B.DFF',
      'file:///music/a%20b.dsf',
      'http://127.0.0.1:1/token/3/Album/a.dsf',
      'https://nas.example/a.dff?token=1#t',
      '/music/what?.dsf',
    ]) {
      expect(isDsdUri(yes), isTrue, reason: yes);
    }
    for (final no in [
      '/music/a.flac',
      '/music/dsf',
      'https://nas.example/stream?file=a.dsf',
    ]) {
      expect(isDsdUri(no), isFalse, reason: no);
    }
  });

  test('DoP only with the exclusive output and an untouched sound', () {
    const on = AudioProfile(exclusive: true, dsdToDac: true);
    expect(const AudioProfile().dopCapable, isFalse);
    expect(const AudioProfile(dsdToDac: true).dopCapable, isFalse);
    expect(on.dopCapable, isTrue);
    expect(on.copyWith(fallbackDb: -3).dopCapable, isFalse);
    expect(
      on.copyWith(equalizer: const Equalizer(enabled: true)).dopCapable,
      !const Equalizer(enabled: true).active,
    );
    expect(
      on
          .copyWith(
            equalizer: const Equalizer(
              enabled: true,
              preset: EqualizerPreset.rock,
            ),
          )
          .dopCapable,
      isFalse,
    );
    expect(on, isNot(on.copyWith(dsdToDac: false)));
  });

  group('the rates of a device', () {
    test('Linux: the stereo settings of a USB DAC with 24 bits', () {
      List<int> taken(String stream) => [
        for (final r in dopCarrierRates)
          if (LinuxExclusiveDevice.usbStreamTakes(stream, r)) r,
      ];
      expect(taken(_usbDac), [176400, 192000]);
      expect(
        taken(
          'Playback:\n Altset 1\n Format: S24_3LE\n Channels: 2\n'
          ' Rates: 8000 - 384000 (continuous)\n',
        ),
        [176400, 192000, 352800, 384000],
      );
      expect(taken(''), isEmpty);
    });

    test('Linux: read from /proc, nothing for other cards', () {
      final proc = Directory.systemTemp.createTempSync('proc');
      addTearDown(() => proc.deleteSync(recursive: true));
      File('${proc.path}/asound/card1/stream0')
        ..createSync(recursive: true)
        ..writeAsStringSync(_usbDac);
      Directory('${proc.path}/asound/card0/pcm0p').createSync(recursive: true);
      List<int> of(int card) =>
          LinuxExclusiveDevice.usbRates(card, dopCarrierRates, proc: proc.path);
      expect(of(1), [176400, 192000]);
      expect(of(0), isEmpty);
      expect(of(7), isEmpty);
      // Nothing is taken: nothing to ask.
      expect(LinuxExclusiveDevice().takesRates(dopCarrierRates), isEmpty);
    });

    test('macOS: PCM formats with 24 bits and two channels', () {
      ByteData formats(List<(double, double, String, int, int)> all) {
        final data = ByteData(CoreAudio.formatSize * all.length);
        for (final (i, (low, high, id, channels, bits)) in all.indexed) {
          final at = i * CoreAudio.formatSize;
          data
            ..setFloat64(at, high, Endian.host)
            ..setUint32(at + 8, CoreAudio.code(id), Endian.host)
            ..setUint32(at + 28, channels, Endian.host)
            ..setUint32(at + 32, bits, Endian.host)
            ..setFloat64(at + 40, low, Endian.host)
            ..setFloat64(at + 48, high, Endian.host);
        }
        return data;
      }

      expect(
        CoreAudio.pcmRatesIn(
          formats([
            (176400, 176400, 'lpcm', 2, 24),
            (192000, 192000, 'lpcm', 2, 16),
            (352800, 352800, 'lpcm', 8, 32),
            (384000, 384000, 'cac3', 2, 32),
            (700000, 800000, 'lpcm', 2, 32),
          ]),
          dopCarrierRates,
        ),
        {176400, 705600, 768000},
      );
    });

    test('macOS: of the device that is taken', () async {
      final device = MacExclusiveDevice(
        findOutput: () => const MacOutput(uid: 'dac', transport: 'usb '),
        connected: (_) => true,
        rates: (uid, wanted) => uid == 'dac' ? [wanted.first] : const [],
      );
      expect(device.takesRates(dopCarrierRates), isEmpty);
      await device.take(onLost: () {});
      expect(device.takesRates(dopCarrierRates), [176400]);
      await device.give();
      expect(device.takesRates(dopCarrierRates), isEmpty);
    });
  });

  test('an output that alters the samples, and one that is not open', () {
    final exact = {
      'current-ao': 'wasapi',
      'af': '',
      'audio-params/samplerate': '176400',
      'audio-out-params/samplerate': '176400',
      'audio-params/channels': 'stereo',
      'audio-out-params/channels': 'stereo',
      'audio-params/format': 's32',
      'audio-out-params/format': 's32',
    };
    expect(ExclusiveOutput.changed(exact), isFalse);
    expect(
      ExclusiveOutput.changed({
        ...exact,
        'audio-out-params/samplerate': '192000',
      }),
      isTrue,
    );
    expect(ExclusiveOutput.changed({...exact, 'af': 'equalizer'}), isTrue);
    expect(ExclusiveOutput.changed({...exact, 'current-ao': ''}), isFalse);
  });

  test('Now Playing tells how the DSD goes out', () async {
    final engine = _DsdEngine();
    final c = MusicPlayerController(
      engineFactory: ({bool video = true}) => engine,
    );
    addTearDown(c.dispose);
    await c.play([
      const PlayRequest(
        uri: '/a.dsf',
        title: 'A',
        audioFormat: AudioFormat(
          codec: 'dsd',
          sampleRateHz: 2822400,
          bitDepth: 1,
          lossless: true,
        ),
      ),
    ]);
    engine.dsdStream = const DsdStream(
      dsdRateHz: 2822400,
      pcmRateHz: 176400,
      dop: false,
    );
    // The PCM is exact, but it is not the file any more.
    expect(c.formatLine, 'DSD64 → PCM 176.4 kHz');
    engine.dsdStream = const DsdStream(
      dsdRateHz: 2822400,
      pcmRateHz: 176400,
      dop: true,
    );
    expect(c.formatLine, 'DSD64 · DoP · bit-perfect');
    engine.bitPerfect = false;
    expect(c.formatLine, 'DSD64 · DoP');
  });
}

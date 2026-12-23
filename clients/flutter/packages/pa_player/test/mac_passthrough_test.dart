// SPDX-License-Identifier: MPL-2.0
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/src/engine/mac_exclusive_device.dart';
import 'package:pa_player/src/system/mac_passthrough.dart';

/// `AudioStreamRangedDescription`s as CoreAudio lays them out.
ByteData _formats(List<(double, String)> formats) {
  final data = ByteData(formats.length * CoreAudio.formatSize);
  for (final (i, (rate, id)) in formats.indexed) {
    final at = i * CoreAudio.formatSize;
    data
      ..setFloat64(at, rate, Endian.host)
      ..setUint32(at + 8, CoreAudio.code(id), Endian.host);
  }
  return data;
}

void main() {
  test('a receiver: its AC-3 formats among the PCM ones', () {
    final rates = CoreAudio.ac3RatesIn(
      _formats([
        (44100, 'lpcm'),
        (48000, 'lpcm'),
        (44100, 'cac3'),
        (48000, 'cac3'),
      ]),
    );
    expect(rates, {44100.0, 48000.0});
    expect(MacPassthrough.codecs(rates), 'ac3');
  });

  test('speakers, or a receiver without 48 kHz: everything is decoded', () {
    final pcm = _formats([(48000, 'lpcm'), (96000, 'lpcm')]);
    expect(MacPassthrough.codecs(CoreAudio.ac3RatesIn(pcm)), '');
    expect(MacPassthrough.codecs({44100}), '');
    expect(MacPassthrough.codecs({}), '');
    expect(CoreAudio.ac3RatesIn(ByteData(10)), isEmpty);
  });

  test('this Mac answers about its output', () {
    // PCM of the same output: the formats are really read.
    if (CoreAudio.defaultOutput() == null) return;
    expect(CoreAudio.outputFormats(), contains('lpcm'));
    expect(CoreAudio.ac3Rates, returnsNormally);
  }, skip: Platform.isMacOS ? false : 'CoreAudio');
}

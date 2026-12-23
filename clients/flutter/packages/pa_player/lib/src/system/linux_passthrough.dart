// SPDX-License-Identifier: MPL-2.0
import 'dart:io';

import '../engine/exclusive_device.dart';

/// What the receiver behind the default output of a Linux desktop takes
/// untouched (PLAY-DSK-004), as mpv's `audio-spdif`.
class LinuxPassthrough {
  const LinuxPassthrough._();

  /// Asked before a film opens.
  static Future<String> ask() async {
    final output = await LinuxExclusiveDevice.defaultOutput();
    return output == null ? '' : codecs(output);
  }

  /// HDMI: what the receiver itself says (ELD). S/PDIF cannot ask, so only
  /// what the user ticked for the device in the desktop's sound settings;
  /// anything else would be noise in a plain DAC. Other outputs: nothing.
  static String codecs(AlsaOutput output, {String proc = '/proc'}) {
    final formats = switch (output.pcm.split(':').first) {
      'hdmi' => _receiver(output.card, proc),
      'iec958' => {
        for (final c in output.declared)
          // No room for the lossless ones in S/PDIF.
          if (const {'AC3', 'EAC3', 'DTS'}.contains(c)) c,
      },
      _ => const <String>{},
    };
    return [
      for (final (name, codec) in const [
        ('AC3', 'ac3'),
        ('EAC3', 'eac3'),
        ('DTS', 'dts'),
        ('DTS-HD', 'dts-hd'),
        ('TrueHD', 'truehd'),
      ])
        if (formats.contains(name)) codec,
    ].join(',');
  }

  /// The formats of the HDMI devices of [card]. Which of its sockets is the
  /// default output is not said, so with several devices: what all take.
  static Set<String> _receiver(int card, String proc) {
    Set<String>? common;
    try {
      for (final f in Directory('$proc/asound/card$card').listSync()) {
        // Not `split('/')`: the tests run on Windows too.
        if (!f.uri.pathSegments.last.startsWith('eld#')) continue;
        final one = eldFormats(File(f.path).readAsStringSync());
        if (one == null) continue;
        common = common == null ? one : common.intersection(one);
      }
    } on FileSystemException {
      return const {};
    }
    return common ?? const {};
  }

  /// The formats in one `/proc/asound/card*/eld#*`; null when nothing is
  /// connected to the socket. The codes are those of CTA-861.
  static Set<String>? eldFormats(String text) {
    if (!RegExp(r'^eld_valid\s+1$', multiLine: true).hasMatch(text)) {
      return null;
    }
    const names = {
      0x2: 'AC3',
      0x7: 'DTS',
      0xa: 'EAC3',
      0xb: 'DTS-HD',
      0xc: 'TrueHD',
    };
    return {
      for (final m in RegExp(
        r'^sad\d+_coding_type\s+\[0x([0-9a-f]+)\]',
        multiLine: true,
      ).allMatches(text))
        ?names[int.parse(m[1]!, radix: 16)],
    };
  }

  /// Whether an audio track of [codec] (mpv's name) goes out untouched when
  /// the receiver takes [codecs].
  static bool passes(String? codec, String codecs) => codecs
      .split(',')
      .any(
        (c) => c.isNotEmpty && (c == codec || c == 'dts-hd' && codec == 'dts'),
      );
}

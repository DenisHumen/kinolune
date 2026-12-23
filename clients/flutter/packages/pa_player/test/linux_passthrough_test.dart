// SPDX-License-Identifier: MPL-2.0
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/src/engine/exclusive_device.dart';
import 'package:pa_player/src/engine/exclusive_output.dart';
import 'package:pa_player/src/system/linux_passthrough.dart';

String _eld(List<int> codes, {bool connected = true}) =>
    'monitor_present\t\t${connected ? 1 : 0}\n'
    'eld_valid\t\t${connected ? 1 : 0}\n'
    'monitor_name\t\tAVR\n'
    'sad_count\t\t${codes.length}\n'
    '${[for (final (i, c) in codes.indexed) 'sad${i}_coding_type\t[0x${c.toRadixString(16)}] x\nsad${i}_channels\t\t8\n'].join()}';

void main() {
  late Directory proc;
  setUp(() => proc = Directory.systemTemp.createTempSync('proc'));
  tearDown(() => proc.deleteSync(recursive: true));

  void socket(String name, String text) =>
      File('${proc.path}/asound/card1/eld#$name')
        ..createSync(recursive: true)
        ..writeAsStringSync(text);
  String codecs(String pcm, {List<String> declared = const []}) =>
      LinuxPassthrough.codecs(
        AlsaOutput(card: 1, pcm: pcm, declared: declared),
        proc: proc.path,
      );

  test('HDMI: what the receiver says', () {
    socket('0.0', _eld(const [], connected: false));
    socket('0.1', _eld([1, 2, 7, 10, 11, 12]));
    expect(codecs('hdmi:1,1'), 'ac3,eac3,dts,dts-hd,truehd');
  });

  test('HDMI: a TV with PCM only, or nothing connected', () {
    socket('0.0', _eld(const [1]));
    expect(codecs('hdmi:1,0'), '');
    socket('0.0', _eld(const [2], connected: false));
    expect(codecs('hdmi:1,0'), '');
  });

  test('HDMI: two devices, the socket is not known: what both take', () {
    socket('0.0', _eld([1, 2]));
    socket('0.1', _eld([1, 2, 7, 12]));
    expect(codecs('hdmi:1,1'), 'ac3');
  });

  test('S/PDIF: only what the user ticked, never the lossless ones', () {
    expect(codecs('iec958:1', declared: const ['PCM']), '');
    expect(
      codecs('iec958:1', declared: const ['PCM', 'AC3', 'DTS', 'TrueHD']),
      'ac3,dts',
    );
  });

  test('an analog output, a card without files', () {
    expect(codecs('hw:1,0', declared: const ['AC3']), '');
    expect(codecs('hdmi:1,0'), '');
  });

  test('PipeWire tells what is ticked', () {
    final out = AlsaOutput.fromPipeWire(
      jsonEncode([
        {
          'metadata': [
            {
              'key': 'default.audio.sink',
              'value': {'name': 'x'},
            },
          ],
        },
        {
          'info': {
            'props': {
              'node.name': 'x',
              'media.class': 'Audio/Sink',
              'alsa.card': 0,
              'api.alsa.path': 'iec958:0',
            },
            'params': {
              'Props': [
                <String, Object?>{},
                {
                  'iec958Codecs': ['PCM', 'AC3'],
                },
              ],
            },
          },
        },
      ]),
    );
    expect(out!.pcm, 'iec958:0');
    expect(out.declared, ['PCM', 'AC3']);
  });

  test('which tracks go out untouched', () {
    expect(LinuxPassthrough.passes('ac3', 'ac3,dts-hd'), isTrue);
    expect(LinuxPassthrough.passes('dts', 'ac3,dts-hd'), isTrue);
    expect(LinuxPassthrough.passes('dts', 'dts'), isTrue);
    expect(LinuxPassthrough.passes('aac', 'ac3,dts-hd'), isFalse);
    expect(LinuxPassthrough.passes('ac3', ''), isFalse);
  });

  test('a paused film keeps the receiver, until it is refused', () {
    final e = ExclusiveOutput()
      ..passthrough = true
      ..playing = false;
    expect(e.active, isTrue);
    e.refuse();
    expect(e.active, isFalse);
  });

  test('Linux decodes until the user chooses, then asks by itself', () async {
    final p = AudioPassthrough(
      mode: AudioOutputMode.auto,
      enabled: true,
      ask: () async => 'ac3',
    );
    expect(await p.prepare(), 'ac3');
    final broken = AudioPassthrough(
      mode: AudioOutputMode.auto,
      enabled: true,
      ask: () async => throw const FormatException('pw-dump'),
    );
    expect(await broken.prepare(), '');
  });
}

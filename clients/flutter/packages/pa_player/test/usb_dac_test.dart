// SPDX-License-Identifier: MPL-2.0
//
// MUS-010, MUS-009: DSD to a USB DAC on Linux, through PipeWire's reservation,
// ALSA and snd-usb-audio. The DAC is tools/qa/linux/usb_dac.py, which writes down
// what arrives; tools/qa/linux/usb-dac-vm.sh runs this in a virtual machine.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';

import 'dsd_libmpv_test.dart' show dopWav;

final _dac = Platform.environment['PA_USB_DAC'];

class _Streams implements DsdStreams {
  _Streams(this.dir);

  final Directory dir;

  static int seed(String uri) => uri.codeUnits.reduce((a, b) => a * 31 + b);

  @override
  String? url(String uri, {required List<int> dopRates}) {
    final dop = dopRates.contains(176400);
    final file = File('${dir.path}/${seed(uri)}-${dop ? 'dop' : 'pcm'}.wav');
    if (!file.existsSync()) file.writeAsBytesSync(dopWav(seed(uri), dop));
    return file.uri.toString();
  }

  @override
  DsdStream? stream(String url) => DsdStream(
    dsdRateHz: 2822400,
    pcmRateHz: 176400,
    dop: url.endsWith('-dop.wav'),
  );

  @override
  Future<({String device, List<int> rates})> systemRates(
    List<int> wanted,
  ) async => (device: '', rates: const <int>[]);
}

/// What the DAC got since the last look: one list of bytes per opening. An
/// opening without a byte is PipeWire asking what the DAC can do.
class _Heard {
  final _before = <String>{};

  List<(String, Uint8List)> take() {
    final files = [
      for (final f in Directory(_dac!).listSync().whereType<File>())
        if (_before.add(f.path) && f.lengthSync() > 0) f,
    ]..sort((a, b) => a.path.compareTo(b.path));
    return [
      for (final f in files) (f.uri.pathSegments.last, f.readAsBytesSync()),
    ];
  }
}

/// The first frame that breaks the DoP markers, or null. Either marker may begin.
/// The driver itself sends zeros while there is nothing to play: silence for a DAC
/// whether it takes them for PCM or not.
int? _broken(Uint8List b) {
  var fresh = true;
  for (var i = 0; i + 6 <= b.length; i += 6) {
    if (b[i] | b[i + 1] | b[i + 2] | b[i + 3] | b[i + 4] | b[i + 5] == 0) {
      fresh = true;
      continue;
    }
    final m = b[i + 2];
    if ((m != 0x05 && m != 0xFA) ||
        b[i + 5] != m ||
        (!fresh && b[i - 4] == m)) {
      return i ~/ 6;
    }
    fresh = false;
  }
  return null;
}

int _silent(Uint8List b) => [
  for (var i = 0; i + 6 <= b.length; i += 6)
    if (b.sublist(i, i + 6).every((v) => v == 0)) i,
].length;

/// Where [part] begins in [all], in bytes.
int _find(Uint8List all, Uint8List part) {
  search:
  for (var i = 0; i + part.length <= all.length; i += 6) {
    for (var j = 0; j < part.length; j++) {
      if (all[i + j] != part[j]) continue search;
    }
    return i;
  }
  return -1;
}

Future<void> _until(
  bool Function() ok,
  String what, [
  Object Function()? now,
]) async {
  final end = DateTime.now().add(const Duration(seconds: 20));
  while (!ok()) {
    if (DateTime.now().isAfter(end)) fail('never: $what ${now?.call() ?? ''}');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  const profile = AudioProfile(exclusive: true, dsdToDac: true);
  final skip = _dac == null ? 'usb-dac-vm.sh runs it' : false;

  test(
    'DSD reaches a USB DAC as it is, and never as noise',
    () async {
      ensurePaPlayerInitialized();
      final heard = _Heard()..take();
      final dir = Directory.systemTemp.createTempSync('dac');
      final engine = MediaKitEngine(
        video: false,
        device: LinuxExclusiveDevice(),
        dsd: _Streams(dir),
        mpvOptions: {'log-file': '/tmp/mpv.log'},
      );
      bool dop() => engine.dsdStream?.dop ?? false;
      bool plays() =>
          engine.state.value.playing &&
          engine.state.value.duration > const Duration(seconds: 3);
      void onlyDop(String when) {
        final got = heard.take();
        expect(got, isNotEmpty, reason: when);
        for (final (name, bytes) in got) {
          expect(name, endsWith('-176400.raw'), reason: when);
          // ignore: avoid_print
          print(
            '$when: $name, ${bytes.length ~/ 6} frames, silent from the driver: ${_silent(bytes)}',
          );
          expect(bytes.length, greaterThan(6 * 1000), reason: when);
          expect(_broken(bytes), isNull, reason: '$when: a click in $name');
        }
      }

      final out = await LinuxExclusiveDevice.defaultOutput();
      expect(out, isNotNull, reason: 'the DAC is the default output');

      // A whole track, bit for bit.
      await engine.setAudioProfile(profile);
      await engine.open(['/a.dsf']);
      await _until(() => plays() && engine.bitPerfect, 'bit-perfect DoP');
      expect(dop(), isTrue);
      await _until(() => engine.state.value.completed, 'the end of the track');
      await engine.pause();
      await Future<void>.delayed(const Duration(seconds: 3));
      final whole = heard.take();
      final wav = dopWav(_Streams.seed('/a.dsf'), true);
      final sound = Uint8List.sublistView(wav, 44);
      expect(whole.map((w) => w.$1), hasLength(1));
      expect(_broken(whole.single.$2), isNull, reason: 'markers of a track');
      final at = _find(
        whole.single.$2,
        Uint8List.sublistView(sound, 0, 6 * 100),
      );
      expect(at, isNonNegative, reason: 'the track begins');
      expect(
        whole.single.$2.length,
        greaterThanOrEqualTo(at + sound.length),
        reason: 'and is there to its end',
      );
      for (var i = 0; i < sound.length; i++) {
        if (whole.single.$2[at + i] != sound[i]) fail('byte $i differs');
      }

      // Pauses, seeks, the next track.
      await engine.open(['/a.dsf', '/b.dsf', '/c.dsf']);
      await _until(() => plays() && dop(), 'DoP');
      for (final ms in [2500, 200, 3000, 1000]) {
        await engine.seek(Duration(milliseconds: ms));
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
      await engine.pause();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await engine.play();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await engine.jump(1);
      await _until(
        () => plays() && engine.state.value.playlistIndex == 1,
        'next',
      );
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await engine.pause();
      await Future<void>.delayed(const Duration(seconds: 3));
      onlyDop('pauses, seeks and the next track');

      // Given back and taken again.
      await engine.play();
      await _until(() => plays() && dop(), 'DoP after a long pause');
      await Future<void>.delayed(const Duration(milliseconds: 600));
      await engine.pause();
      await Future<void>.delayed(const Duration(seconds: 3));
      onlyDop('after a long pause');

      // Quieter: PCM from here, and none of the DSD goes through the volume.
      await engine.play();
      await _until(() => plays() && dop(), 'DoP');
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await engine.setVolume(40);
      expect(dop(), isFalse);
      await _until(plays, 'PCM goes on');
      await Future<void>.delayed(const Duration(milliseconds: 800));
      await engine.pause();
      await Future<void>.delayed(const Duration(seconds: 3));
      var low = 0, high = 0;
      for (final (_, bytes) in heard.take()) {
        final cut = _broken(bytes) ?? bytes.length ~/ 6;
        for (var i = cut * 6; i + 3 <= bytes.length; i += 3) {
          final v = (bytes[i + 2] << 16 | bytes[i + 1] << 8 | bytes[i])
              .toSigned(24);
          if (v < low) low = v;
          if (v > high) high = v;
        }
      }
      // The PCM of this test is 0 to 2^16. Every other DoP marker is negative, as
      // loud as the volume leaves it.
      expect(high, inInclusiveRange(1 << 10, 1 << 17), reason: 'PCM sounds');
      expect(low, greaterThan(-(1 << 10)), reason: 'DSD through the volume');
      await engine.setVolume(100);

      // The plug is pulled.
      await engine.jump(0);
      await _until(() => plays() && dop(), 'DoP again');
      await Future<void>.delayed(const Duration(milliseconds: 500));
      File('$_dac/unplug').writeAsStringSync('');
      await _until(
        () => !dop() && engine.state.value.playing,
        'PCM without the DAC',
        () => '${engine.state.value} dop ${dop()}',
      );
      final from = engine.state.value.position;
      await _until(() => engine.state.value.position > from, 'it goes on');
      await engine.dispose();
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}

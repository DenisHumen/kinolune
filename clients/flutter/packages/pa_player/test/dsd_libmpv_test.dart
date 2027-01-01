// SPDX-License-Identifier: MPL-2.0
//
// MUS-010: DSD through real libmpv. The files the core would make are made
// here, the device is a fake one and nothing sounds.
//
//   PA_LIBMPV_TESTS=1 LIBMPV_LIBRARY_PATH=<dir>/libmpv.so.2 \
//     flutter test test/dsd_libmpv_test.dart
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/src/engine/exclusive_device.dart';

final _enabled = Platform.environment['PA_LIBMPV_TESTS'] == '1';

class _Dac implements ExclusiveDevice {
  bool free = true;
  bool held = false;
  int taken = 0;
  List<int>? rates = [176400];
  void Function()? lose;

  @override
  bool get perFormat => false;

  @override
  Future<Map<String, String>?> take({
    required void Function() onLost,
    AudioShape? shape,
  }) async {
    if (!free) return null;
    lose = onLost;
    taken++;
    held = true;
    return const {'audio-exclusive': 'yes'};
  }

  @override
  Map<String, String> get shared => const {'audio-exclusive': 'no'};

  @override
  Future<void> give() async => held = false;

  @override
  List<int>? takesRates(List<int> wanted) => rates;

  @override
  Duration get linger => const Duration(milliseconds: 50);
}

/// What the core does: an address per file and answer, here a real file.
class _Streams implements DsdStreams {
  _Streams(this.dir);

  final Directory dir;
  final asked = <List<int>>[];

  String _path(String uri, bool dop) =>
      '${dir.path}/${uri.hashCode}-${dop ? 'dop' : 'pcm'}.wav';

  @override
  String? url(String uri, {required List<int> dopRates}) {
    asked.add(dopRates);
    final dop = dopRates.contains(176400);
    final file = File(_path(uri, dop));
    if (!file.existsSync()) file.writeAsBytesSync(dopWav(uri.hashCode, dop));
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
  ) async {
    await beforeAnswer?.call();
    return (device: 'null/asked', rates: system);
  }

  /// What Windows says, and what happens before it does.
  List<int> system = const [];
  Future<void> Function()? beforeAnswer;
}

/// Seconds of a track.
const _length = 4;

/// Noise, with the DoP markers or without.
Uint8List dopWav(int seed, bool dop) {
  const frames = 176400 * _length;
  final out = Uint8List(44 + frames * 6);
  final h = ByteData.sublistView(out);
  void tag(int at, String s) => out.setAll(at, s.codeUnits);
  tag(0, 'RIFF');
  h.setUint32(4, out.length - 8, Endian.little);
  tag(8, 'WAVEfmt ');
  h.setUint32(16, 16, Endian.little);
  h.setUint16(20, 1, Endian.little);
  h.setUint16(22, 2, Endian.little);
  h.setUint32(24, 176400, Endian.little);
  h.setUint32(28, 176400 * 6, Endian.little);
  h.setUint16(32, 6, Endian.little);
  h.setUint16(34, 24, Endian.little);
  tag(36, 'data');
  h.setUint32(40, frames * 6, Endian.little);
  var x = seed & 0xFFFFFF;
  for (var i = 0; i < frames; i++) {
    for (var c = 0; c < 2; c++) {
      x = (x * 1103515245 + 12345) & 0x7FFFFFFF;
      final at = 44 + i * 6 + c * 3;
      out[at] = x >> 8;
      out[at + 1] = x >> 16;
      out[at + 2] = dop ? (i.isEven ? 0x05 : 0xFA) : 0;
    }
  }
  return out;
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

  const profile = AudioProfile(exclusive: true, dsdToDac: true);

  late Directory dir;
  late _Dac dac;
  late _Streams streams;
  late MediaKitEngine engine;

  MediaKitEngine start([Map<String, String> options = const {'ao': 'null'}]) =>
      engine = MediaKitEngine(
        video: false,
        mpvOptions: options,
        device: dac,
        dsd: streams,
      );

  setUp(() {
    dir = Directory.systemTemp.createTempSync('dsd');
    dac = _Dac();
    streams = _Streams(dir);
  });
  tearDown(() async {
    if (!_enabled) return;
    await engine.dispose();
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // libmpv lets go of its files a moment later.
    }
  });

  bool dop() => engine.dsdStream?.dop ?? false;
  bool plays() =>
      engine.state.value.playing &&
      engine.state.value.duration > const Duration(seconds: _length - 1);

  final skip = _enabled ? false : 'PA_LIBMPV_TESTS=1 runs it';

  test('PCM unless asked for, and where the device takes no DoP', () async {
    start();
    await engine.setAudioProfile(const AudioProfile(exclusive: true));
    await engine.open(['/a.dsf', '/b.dff']);
    await _until(plays, 'it plays');
    expect(engine.dsdStream?.dop, isFalse);
    expect(engine.bitPerfect, isFalse, reason: 'PCM is not the file');

    // Turned on while it plays; this DAC stops at 96 kHz.
    dac.rates = const [];
    await engine.setAudioProfile(profile);
    expect(dop(), isFalse);

    // The system answers where the device cannot.
    dac.rates = null;
    await engine.open(['/a.dsf']);
    expect(dop(), isFalse);
    expect(streams.asked.every((r) => r.isEmpty), isTrue);
  }, skip: skip);

  test('DoP, until something would touch it', () async {
    start();
    await engine.setAudioProfile(profile);
    await engine.open(
      ['/a.dsf', '/b.dsf'],
      index: 1,
      start: const Duration(seconds: 1),
    );
    await _until(() => plays() && engine.bitPerfect, 'bit-perfect DoP');
    expect(dop(), isTrue);
    expect(dac.held, isTrue);

    // The volume: the same place, as PCM, and only then quieter.
    final before = engine.state.value.position;
    await engine.setVolume(40);
    expect(dop(), isFalse);
    await _until(
      () => plays() && engine.state.value.position >= before,
      'it goes on in PCM',
    );
    expect(engine.state.value.playlistIndex, 1);
    expect(engine.state.value.volume, 40);

    // Loud again: with the next start.
    await engine.setVolume(100);
    expect(dop(), isFalse);
    await engine.jump(0);
    await _until(() => plays() && dop(), 'DoP again');
    expect(engine.state.value.playlistIndex, 0);

    // The equalizer.
    await engine.setAudioProfile(
      profile.copyWith(
        equalizer: const Equalizer(
          enabled: true,
        ).withPreset(EqualizerPreset.rock),
      ),
    );
    expect(dop(), isFalse);
    await engine.setAudioProfile(profile);
    await _until(() => plays() && dop(), 'DoP without the equalizer');
  }, skip: skip);

  test('the device is there before DoP sounds', () async {
    start();
    await engine.setAudioProfile(profile);
    await engine.open(['/a.dsf']);
    await _until(() => plays() && dop(), 'DoP');
    await engine.pause();
    await _until(() => !dac.held, 'given back on a pause');

    // Somebody else has it now.
    dac.free = false;
    await engine.play();
    await _until(() => plays() && !dop(), 'PCM in the mix');

    await engine.pause();
    dac.free = true;
    await engine.play();
    await _until(() => plays() && dop() && dac.held, 'DoP again');

    // Unplugged.
    dac.free = false;
    dac.lose!();
    await _until(() => plays() && !dop(), 'PCM without the DAC');
    final mpv = engine.player.platform! as mk.NativePlayer;
    await _until(() => !dac.held, 'shared');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(await mpv.getProperty('mute'), 'no');
  }, skip: skip);

  test('Windows: DoP stays with the device that was asked', () async {
    dac.rates = null;
    streams.system = const [176400];
    start();
    await engine.setAudioProfile(profile);
    await engine.open(['/a.dsf']);
    await _until(() => plays() && dop(), 'DoP');
    final mpv = engine.player.platform! as mk.NativePlayer;
    expect(await mpv.getProperty('audio-device'), 'null/asked');
    await engine.pause();
    await _until(() => !dac.held, 'given back on a pause');
    expect(await mpv.getProperty('audio-device'), 'auto');

    // Another device is the default one now, and it takes less.
    streams.system = const [];
    await engine.play();
    await _until(() => plays() && !dop(), 'PCM there');
  }, skip: skip);

  test('the volume moves while the device is asked', () async {
    dac.rates = null;
    streams.system = const [176400];
    start();
    await engine.setAudioProfile(profile);
    streams.beforeAnswer = () => engine.setVolume(50);
    await engine.open(['/a.dsf']);
    await _until(plays, 'it plays');
    expect(dop(), isFalse);
    expect(engine.state.value.volume, 50);

    // And while the queue is handed over: the new one plays, as PCM.
    streams.beforeAnswer = null;
    await engine.setVolume(100);
    final opened = engine.open(['/b.dsf', '/c.dsf'], index: 1);
    while (engine.player.state.playlist.medias.length != 2) {
      await Future<void>.delayed(Duration.zero);
    }
    await Future.wait([opened, engine.setVolume(30)]);
    await _until(plays, 'the new queue');
    expect(dop(), isFalse);
    expect(engine.player.state.playlist.medias, hasLength(2));
    expect(engine.state.value.playlistIndex, 1);

    // And right after it.
    await engine.setVolume(100);
    await engine.open(['/d.dsf', '/e.dsf'], index: 1);
    await engine.setVolume(30);
    await _until(plays, 'the third queue');
    expect(dop(), isFalse);
    expect(engine.state.value.playlistIndex, 1);
  }, skip: skip);

  test('DoP without the device is silent', () async {
    start();
    await engine.setAudioProfile(profile);
    await engine.open(['/a.dsf']);
    await _until(() => plays() && dop(), 'DoP');
    final mpv = engine.player.platform! as mk.NativePlayer;
    await engine.pause();
    await _until(() => !dac.held, 'given back on a pause');
    expect(await mpv.getProperty('mute'), 'yes');

    // Something starts libmpv past the engine, as its next track does.
    await mpv.play();
    await _until(() => dac.held, 'taken again');
    await _until(() => plays() && dop(), 'DoP goes on');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(await mpv.getProperty('mute'), 'no');

    // The same, but somebody else has the device.
    await engine.pause();
    await _until(() => !dac.held, 'given back again');
    dac.free = false;
    await mpv.play();
    await _until(() => plays() && !dop(), 'PCM in the mix');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(await mpv.getProperty('mute'), 'no');
  }, skip: skip);

  test('DoP leaves libmpv bit for bit', () async {
    final out = File('${dir.path}/out.wav');
    start({'ao': 'pcm', 'ao-pcm-file': out.path, 'ao-pcm-waveheader': 'no'});
    await engine.setAudioProfile(profile);
    await engine.open(['/a.dsf']);
    await _until(() => engine.state.value.completed, 'written');
    await engine.dispose();
    final wav = dopWav('/a.dsf'.hashCode, true);
    final wrote = out.readAsBytesSync();
    expect(wrote.length, (wav.length - 44) ~/ 3 * 4);
    for (var i = 0; i < wrote.length ~/ 4; i++) {
      // 32 bits with 24 in them.
      if (wrote[i * 4] != 0 ||
          wrote[i * 4 + 1] != wav[44 + i * 3] ||
          wrote[i * 4 + 2] != wav[45 + i * 3] ||
          wrote[i * 4 + 3] != wav[46 + i * 3]) {
        fail('sample $i differs');
      }
    }
  }, skip: skip);
}

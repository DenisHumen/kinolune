// SPDX-License-Identifier: MPL-2.0
//
// MUS-011: the own music engine behind the music player, on a fake core and
// a fake output; the real ones are tested in Rust, Swift and pa_core.

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

class FakeCore implements MusicCore {
  final commands = <Map<String, Object?>>[];
  bool disposed = false;

  /// The decoding thread is gone: what it would carry out is refused.
  bool stopped = false;
  Map<String, Object?> now = {
    'pending': false,
    'index': null,
    'position_ms': 0,
    'duration_ms': null,
    'buffering': false,
    'ended': false,
    'failed': null,
  };

  void set(Map<String, Object?> part) => now = {...now, ...part};

  Iterable<Object?> get names => commands.map((c) => c['cmd']);

  Map<String, Object?> last(String cmd) =>
      commands.lastWhere((c) => c['cmd'] == cmd);

  @override
  void command(Map<String, Object?> command) {
    if (stopped && command['cmd'] != 'pause') throw StateError('refused');
    commands.add(command);
  }

  @override
  Map<String, Object?> status() => now;

  @override
  PcmSource retainOutput() => (output: 1, pull: 2, release: 3);

  @override
  void dispose() => disposed = true;
}

class FakeOutput implements PcmOutput {
  final calls = <String>[];
  bool broken = false;
  Equalizer? equalizer;

  @override
  void Function(String message)? onLost;

  @override
  Future<int> sampleRate() async => 44100;

  @override
  Future<void> attach(
    PcmSource source, {
    required int sampleRate,
    required int channels,
  }) async => calls.add('attach:$sampleRate:$channels');

  @override
  Future<void> start() async {
    calls.add('start');
    if (broken) throw PlatformException(code: 'audio');
  }

  @override
  Future<void> stop() async => calls.add('stop');

  @override
  Future<void> setEqualizer(Equalizer equalizer) async =>
      this.equalizer = equalizer;

  @override
  Future<void> detach() async => calls.add('detach');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(PlaybackActivity.reset);

  group('PaAudioEngine', () {
    late FakeCore core;
    late FakeOutput output;
    late PaAudioEngine engine;

    setUp(() {
      core = FakeCore();
      output = FakeOutput();
      engine = PaAudioEngine(
        core: ({required sampleRate, required channels}) => core,
        output: output,
      );
    });

    void poll(FakeAsync async) => async
      ..elapse(PaAudioEngine.pollInterval)
      ..flushMicrotasks();

    test('opens, follows the core and reports playing', () {
      fakeAsync((async) {
        engine.open(
          ['/a.flac', '/b.flac'],
          index: 1,
          start: const Duration(seconds: 3),
        );
        async.flushMicrotasks();
        expect(output.calls, ['attach:44100:2', 'start']);
        expect(core.last('open'), {
          'cmd': 'open',
          'uris': ['/a.flac', '/b.flac'],
          'index': 1,
          'position_ms': 3000,
        });
        expect(core.last('pause')['paused'], isFalse);
        expect(engine.state.value.playlistIndex, 1);
        expect(PlaybackActivity.busy.value, isTrue);

        // What was before the command is not shown.
        core.set({'pending': true, 'index': 0, 'position_ms': 99000});
        poll(async);
        expect(engine.state.value.position, const Duration(seconds: 3));
        expect(engine.state.value.buffering, isTrue);

        core.set({
          'pending': false,
          'index': 1,
          'position_ms': 4000,
          'duration_ms': 60000,
        });
        poll(async);
        final s = engine.state.value;
        expect(s.position, const Duration(seconds: 4));
        expect(s.duration, const Duration(minutes: 1));
        expect(s.buffering, isFalse);

        // The next track, gapless in the core.
        core.set({'index': 0, 'position_ms': 0});
        poll(async);
        expect(engine.state.value.playlistIndex, 0);
        engine.dispose();
        async.flushMicrotasks();
        expect(core.disposed, isTrue);
        expect(output.calls.last, 'detach');
        expect(PlaybackActivity.busy.value, isFalse);
      });
    });

    test('pause stops the output and the reading; play starts both', () {
      fakeAsync((async) {
        engine.open(['/a.flac']);
        async.flushMicrotasks();
        engine.pause();
        async.flushMicrotasks();
        expect(output.calls.last, 'stop');
        expect(core.last('pause')['paused'], isTrue);
        poll(async);
        expect(async.periodicTimerCount, 0);
        engine.play();
        async.flushMicrotasks();
        expect(output.calls.last, 'start');
        expect(core.last('pause')['paused'], isFalse);
        expect(async.periodicTimerCount, 1);
        // A seek while paused is read once.
        engine.pause();
        async.flushMicrotasks();
        poll(async);
        engine.seek(const Duration(seconds: 9));
        core.set({'index': 0, 'position_ms': 9000, 'duration_ms': 60000});
        poll(async);
        expect(engine.state.value.position, const Duration(seconds: 9));
        expect(async.periodicTimerCount, 0);
        engine.dispose();
      });
    });

    test('the end completes; play starts the last track again', () {
      fakeAsync((async) {
        engine.open(['/a.flac']);
        async.flushMicrotasks();
        core.set({'index': 0, 'position_ms': 60000, 'duration_ms': 60000});
        poll(async);
        core.set({'ended': true});
        poll(async);
        expect(engine.state.value.completed, isTrue);
        expect(engine.state.value.playing, isFalse);
        expect(engine.state.value.nearEnd, isTrue);
        expect(output.calls.last, 'stop');
        engine.play();
        async.flushMicrotasks();
        expect(core.last('jump')['index'], 0);
        engine.dispose();
      });
    });

    test('settings and the equalizer reach the core and the output', () async {
      const equalizer = Equalizer(
        enabled: true,
        gainsDb: [3, 0, 0, 0, 0, 0, 0, 0, 0, 0],
      );
      await engine.setRepeat(QueueRepeat.all);
      await engine.setVolume(20);
      await engine.setAudioProfile(
        const AudioProfile(
          replayGain: ReplayGainMode.album,
          preampDb: 2,
          equalizer: equalizer,
        ),
      );
      await engine.open(['/a.flac'], play: false);
      expect(core.last('repeat')['mode'], 'all');
      // Cubic, as in mpv.
      expect(core.last('volume')['volume'], closeTo(0.008, 1e-9));
      expect(core.last('settings')['replay_gain'], 'album');
      expect(core.last('settings')['preamp_db'], 2);
      expect(output.equalizer, equalizer);
      expect(output.calls, isNot(contains('start')));
      await engine.dispose();
    });

    test('edits keep the index on the playing track', () async {
      await engine.open(['/a', '/b', '/c'], index: 1, play: false);
      int at() => engine.state.value.playlistIndex;
      await engine.insertAt(0, '/x');
      expect(at(), 2);
      await engine.removeAt(0);
      expect(at(), 1);
      await engine.move(0, 2);
      expect(at(), 0);
      await engine.move(2, 0);
      expect(at(), 1);
      await engine.move(1, 2);
      expect(at(), 2);
      expect(core.last('move'), {'cmd': 'move', 'from': 1, 'to': 2});
      await engine.dispose();
    });

    test('a broken track is a failure with its place', () {
      fakeAsync((async) {
        var failures = 0;
        engine
          ..onFailure = (() => failures++)
          ..open(['/a', '/b']);
        async.flushMicrotasks();
        core.set({
          'index': 0,
          'ended': true,
          'position_ms': 5000,
          'failed': {'index': 1, 'message': 'damaged'},
        });
        poll(async);
        poll(async);
        expect(failures, 1);
        expect(engine.failure!.index, 1);
        expect(engine.failure!.position, Duration.zero);
        expect(engine.failure!.error.detail, 'damaged');
        engine.dispose();
      });
    });

    test('a core that stopped by itself is a failure', () {
      fakeAsync((async) {
        engine.open(['/a'], start: const Duration(seconds: 4));
        async.flushMicrotasks();
        core.set({'pending': true, 'stopped': true});
        poll(async);
        expect(engine.failure!.position, const Duration(seconds: 4));
        engine.dispose();
      });
    });

    test('a first track that does not open keeps its start', () {
      fakeAsync((async) {
        engine.open(['/a', '/b'], index: 1, start: const Duration(seconds: 90));
        async.flushMicrotasks();
        core.set({
          'ended': true,
          'failed': {'index': 1, 'message': 'no length'},
        });
        poll(async);
        expect(engine.failure!.index, 1);
        expect(engine.failure!.position, const Duration(seconds: 90));
        engine.dispose();
      });
    });
  });

  group('MusicEngineSwitch', () {
    late ValueNotifier<bool> own;
    late List<FakeCore> cores;
    late FakeOutput output;
    late List<FakePlayerEngine> mpvs;
    late MusicEngineSwitch engine;

    setUp(() {
      own = ValueNotifier(true);
      cores = [];
      output = FakeOutput();
      mpvs = [];
      engine = MusicEngineSwitch(
        own: own,
        ownEngine: () => PaAudioEngine(
          core: ({required sampleRate, required channels}) {
            cores.add(FakeCore());
            return cores.last;
          },
          output: output,
        ),
        fallback: () {
          mpvs.add(FakePlayerEngine());
          return mpvs.last;
        },
      );
    });

    test('off: libmpv alone, as before', () async {
      own.value = false;
      await engine.open(['/a'], start: const Duration(seconds: 2));
      expect(engine.playsOwn, isFalse);
      expect(cores, isEmpty);
      expect(mpvs.single.calls, contains('open:1:0:2000:true'));
      await engine.dispose();
      expect(mpvs.single.disposed, isTrue);
    });

    test('on: the own engine; libmpv is not even made', () async {
      await engine.open(['/a', '/b'], index: 1);
      expect(engine.playsOwn, isTrue);
      expect(mpvs, isEmpty);
      expect(engine.state.value.playlistIndex, 1);
      expect(engine.state.value.playing, isTrue);
      expect(engine.bitPerfect, isFalse);
      await engine.dispose();
      expect(cores.single.disposed, isTrue);
    });

    test('an output that does not start: libmpv plays', () async {
      output.broken = true;
      await engine.setRepeat(QueueRepeat.one);
      await engine.open(['/a', '/b'], index: 1);
      expect(engine.playsOwn, isFalse);
      expect(cores.single.disposed, isTrue);
      expect(mpvs.single.calls, containsAll(['repeat:one', 'open:2:1:0:true']));
      expect(engine.state.value.playlistIndex, 1);
      await engine.dispose();
    });

    test('a broken track: libmpv goes on there, the next queue is '
        'the own engine\'s again', () {
      fakeAsync((async) {
        engine.open(['/a', '/b', '/c']);
        async.flushMicrotasks();
        cores.single.set({
          'index': 1,
          'position_ms': 7000,
          'ended': true,
          'failed': {'index': 1, 'message': 'damaged'},
        });
        async
          ..elapse(PaAudioEngine.pollInterval)
          ..flushMicrotasks();
        expect(engine.playsOwn, isFalse);
        expect(mpvs.single.calls, contains('open:3:1:7000:true'));
        expect(cores.single.disposed, isTrue);

        engine.open(['/d']);
        async.flushMicrotasks();
        expect(engine.playsOwn, isTrue);
        expect(mpvs.single.disposed, isTrue);
        engine.dispose();
        async.flushMicrotasks();
      });
    });

    test('a stopped core: libmpv does what was asked', () async {
      await engine.open(['/a', '/b'], index: 1);
      cores.single.stopped = true;
      await engine.seek(const Duration(seconds: 5));
      await pumpEventQueue();
      expect(engine.playsOwn, isFalse);
      expect(cores.single.disposed, isTrue);
      expect(mpvs.single.calls, contains('open:2:1:5000:true'));
      await engine.dispose();
    });

    test('the setting changed after the end: the last track from its '
        'start, not playing', () async {
      own.value = false;
      await engine.open(['/a', '/b'], index: 1);
      mpvs.single.finish();
      own.value = true;
      await pumpEventQueue();
      expect(engine.playsOwn, isTrue);
      expect(cores.single.last('open')['position_ms'], 0);
      expect(cores.single.last('pause')['paused'], isTrue);
      await engine.dispose();
    });

    test('the exclusive output is libmpv\'s, at the same place', () {
      fakeAsync((async) {
        engine.open(['/a', '/b'], index: 1);
        async.flushMicrotasks();
        cores.single.set({
          'index': 1,
          'position_ms': 7000,
          'duration_ms': 60000,
        });
        async.elapse(PaAudioEngine.pollInterval);
        engine.setAudioProfile(const AudioProfile(exclusive: true));
        async.flushMicrotasks();
        expect(engine.playsOwn, isFalse);
        expect(mpvs.single.calls, contains('open:2:1:7000:true'));
        expect(mpvs.single.audioProfile!.exclusive, isTrue);
        engine.setAudioProfile(const AudioProfile());
        async.flushMicrotasks();
        expect(engine.playsOwn, isTrue);
        expect(cores.last.last('open')['position_ms'], 7000);
        engine.dispose();
        async.flushMicrotasks();
      });
    });

    test('the setting moves what plays; edits go along', () async {
      await engine.open(['/a', '/b']);
      await engine.insertAt(1, '/x');
      await engine.move(1, 2);
      await engine.removeAt(1);
      own.value = false;
      await engine.pause(); // after the move
      expect(engine.playsOwn, isFalse);
      expect(mpvs.single.uris, ['/a', '/x']);
      expect(mpvs.single.calls.last, 'pause');
      await engine.dispose();
    });

    test('the music player works on it', () async {
      final music = MusicPlayerController(
        engineFactory: ({bool video = true}) => engine,
      );
      PlayRequest t(String id) => PlayRequest(uri: '/$id.flac', title: id);
      await music.play([t('a'), t('b')]);
      expect(music.playing, isTrue);
      await music.playNext([t('c')]);
      expect(cores.single.last('insert')['index'], 1);
      music.next();
      await pumpEventQueue();
      expect(music.current!.title, 'c');
      expect(cores.single.last('jump')['index'], 1);
      music.pause();
      await pumpEventQueue();
      expect(music.playing, isFalse);
      music.dispose();
      await pumpEventQueue();
    });
  });

  test('ApplePcmOutput speaks the channel of pa_media_session', () async {
    const channel = MethodChannel('app.kinolune/audio_output');
    final calls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'sampleRate' ? 96000 : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final output = ApplePcmOutput();
    expect(await output.sampleRate(), 96000);
    await output.attach(
      (output: 1, pull: 2, release: 3),
      sampleRate: 96000,
      channels: 2,
    );
    expect(calls.last.arguments, {
      'output': 1,
      'pull': 2,
      'release': 3,
      'sampleRate': 96000,
      'channels': 2,
    });
    await output.setEqualizer(const Equalizer());
    expect(calls.last.arguments, isEmpty);
    await output.setEqualizer(
      const Equalizer(enabled: true, preampDb: -3).withBand(0, 6),
    );
    final args = calls.last.arguments as Map;
    expect(args['frequencies'], hasLength(10));
    expect((args['gains'] as List).first, 6.0);
    expect(args['preamp'], -3.0);
    expect(args['limited'], isTrue);

    String? lost;
    output.onLost = (m) => lost = m;
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(const MethodCall('lost', 'gone')),
      (_) {},
    );
    expect(lost, 'gone');
  });
}

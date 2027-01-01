// SPDX-License-Identifier: MPL-2.0
//
// PLAY-APL-014: the player on our own Apple engine, with a fake native side.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/src/engine/media_kit_engine.dart' show EngineShutdown;
import 'package:pa_player/src/system/hdr_window.dart' show VideoHole;
import 'package:pa_player/testing.dart';

const _channel = MethodChannel(AppleEngine.channelName);

/// The Swift side: answers the commands and sends events.
class _Native {
  _Native(this.messenger) {
    messenger.setMockMethodCallHandler(_channel, (call) async {
      final args = (call.arguments as Map?)?.cast<String, Object?>() ?? {};
      if (call.method == 'create') {
        id++;
        calls.add(('create', {}));
        return id;
      }
      calls.add((call.method, {...args}..remove('id')));
      ids[call.method] = args['id'] as int?;
      if (refuse[call.method] case final code?) {
        throw PlatformException(code: code, message: 'no');
      }
      if (call.method == 'open') film = args['film']! as int;
      if (call.method == 'probe') return true;
      if (call.method == 'stats') return stats;
      return null;
    });
  }

  final TestDefaultBinaryMessenger messenger;
  final calls = <(String, Map<String, Object?>)>[];
  final ids = <String, int?>{};

  /// Method → error code.
  final refuse = <String, String>{};
  int id = 0;

  /// Of the last `open`: every message names it.
  int film = 0;

  Map<String, Object?> stats = {
    'engine': 'Kinolune',
    'video_codec': 'hevc',
    'audio_codec': 'eac3',
    'video_width': 3840,
    'video_height': 2160,
    'video_fps': 24.0,
    'audio_channels': 6,
    'audio_sample_rate': 48000,
  };

  Map<String, Object?> state = {
    'loaded': true,
    'playing': true,
    'buffering': false,
    'completed': false,
    'position_ms': 0,
    'buffered_ms': 0,
    'duration_ms': 600000,
    'rate': 1.0,
    'volume': 100.0,
    'audio_tracks': [
      {'id': '1', 'codec': 'eac3', 'language': 'eng', 'channels': 6},
      {'id': '2', 'codec': 'aac', 'language': 'rus', 'title': 'Commentary'},
    ],
    'subtitle_tracks': [
      {'id': '3', 'codec': 'subrip', 'language': 'eng', 'forced': true},
      {'id': '4', 'codec': 'ass', 'language': 'rus'},
    ],
    'audio_track': '1',
    'subtitle_track': null,
    'error': null,
  };

  List<String> get methods => [for (final (m, _) in calls) m];
  Map<String, Object?> last(String method) =>
      calls.lastWhere((c) => c.$1 == method).$2;

  Future<void> send(Map<String, Object?> event, {int? to}) =>
      messenger.handlePlatformMessage(
        _channel.name,
        _channel.codec.encodeMethodCall(
          MethodCall('event', {'id': to ?? id, 'film': film, ...event}),
        ),
        (_) {},
      );

  Future<void> change(Map<String, Object?> parts) {
    state = {...state, ...parts};
    return send({'type': 'state', 'state': jsonEncode(state)});
  }

  /// As the engine does it: the place comes after the first states, which
  /// say zero.
  Future<void> loaded({int at = 0, List<Object?> chapters = const []}) async {
    await send({'type': 'opened', 'stats': stats, 'chapters': chapters});
    await change({'position_ms': 0});
    state = {...state, 'position_ms': at};
    await send({'type': 'position', 'position_ms': at, 'buffered_ms': at});
  }
}

Future<void> _settle() => Future<void>.delayed(Duration.zero);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late _Native native;
  late List<FakePlayerEngine> usual;

  setUp(() {
    native = _Native(binding.defaultBinaryMessenger);
    usual = [];
  });
  tearDown(
    () =>
        binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, null),
  );

  PlayerEngine base({bool video = true}) {
    final engine = FakePlayerEngine()
      ..openAudioTracks = const [MediaTrack(id: 'a1'), MediaTrack(id: 'a2')]
      ..embeddedSubtitles = const [MediaTrack(id: 's1'), MediaTrack(id: 's2')];
    usual.add(engine);
    return engine;
  }

  AppleEngine make() => AppleEngine(fallback: base);

  test('probe: only where the native side answers', () async {
    expect(await AppleEngine.probe(supported: false), isFalse);
    expect(await AppleEngine.probe(supported: true), isTrue);
    expect(AppleEngine.available.value, isTrue);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, null);
    expect(await AppleEngine.probe(supported: true), isFalse);
    expect(AppleEngine.available.value, isFalse);
  });

  test('music stays with the usual engine', () {
    final factory = AppleEngine.wrap(base);
    expect(factory(video: false), isA<FakePlayerEngine>());
    expect(factory(), isA<AppleEngine>());
  });

  test('a film: open, tracks, chapters, position and commands', () async {
    final e = make();
    await e.open(
      ['http://127.0.0.1:9/x/film.mkv'],
      start: const Duration(minutes: 2),
      autoLoadSubtitles: false,
    );
    expect(native.last('open'), {
      'film': 1,
      'uri': 'http://127.0.0.1:9/x/film.mkv',
      'start_ms': 120000,
      'play': true,
    });
    // The place it starts from is known before the file is.
    expect(e.state.value.position, const Duration(minutes: 2));
    expect(e.state.value.buffering, isTrue);

    await native.loaded(
      at: 120000,
      chapters: [
        {'start_ms': 0, 'end_ms': 60000, 'title': 'Intro'},
        {'start_ms': 60000},
      ],
    );
    var s = e.state.value;
    expect(s.duration, const Duration(minutes: 10));
    expect(s.playing, isTrue);
    expect(s.buffering, isFalse);
    expect(s.chapters.map((c) => c.title), ['Intro', null]);
    expect(s.audioTracks.map((t) => t.commentary), [false, true]);
    expect(s.audioTrack!.id, '1');
    expect(s.subtitleTracks.first.forced, isTrue);
    expect(s.subtitleTrack!.isOff, isTrue);
    expect(s.info['Resolution'], '3840×2160');
    expect(e.systemPip.value, isTrue);

    await native.send({
      'type': 'position',
      'position_ms': 121000,
      'buffered_ms': 130000,
    });
    expect(e.state.value.position, const Duration(seconds: 121));
    expect(e.state.value.buffer, const Duration(seconds: 130));

    await e.pause();
    await e.play();
    await e.setRate(1.5);
    await e.setVolume(40);
    await e.setAudioTrack(s.audioTracks[1]);
    await e.setSubtitleTrack(s.subtitleTracks[0]);
    expect(native.last('setSubtitleTrack'), {'track': '3'});
    await e.setSubtitleTrack(MediaTrack.off);
    await e.setSubtitleDelay(const Duration(milliseconds: 250));
    expect(native.last('setRate'), {'rate': 1.5});
    expect(native.last('setVolume'), {'volume': 40.0});
    expect(native.last('setAudioTrack'), {'track': '2'});
    expect(native.last('setSubtitleTrack'), {'track': null});
    expect(native.last('setSubtitleDelay'), {'delay_ms': 250});
    expect(e.state.value.subtitleDelay, const Duration(milliseconds: 250));

    await native.send({'type': 'subtitle', 'text': 'One\n Two \n'});
    expect(e.state.value.subtitleLines, ['One', 'Two']);
    await native.send({'type': 'subtitle', 'text': null});
    expect(e.state.value.subtitleLines, isEmpty);

    await native.change({'playing': false, 'completed': true});
    s = e.state.value;
    expect((s.playing, s.completed), (false, true));
    expect(usual, isEmpty);
    await e.dispose();
    expect(native.last('close'), {'release_audio': true});
  });

  test('what the library knows goes along, for this film only', () async {
    final e = make()..setFileFacts({'video_codec': 'hevc', 'bit_depth': 10});
    await e.open(['/f/film.mkv'], autoLoadSubtitles: false);
    expect(native.last('open')['facts'], {
      'video_codec': 'hevc',
      'bit_depth': 10,
    });
    e.setFileFacts(const {});
    await e.open(['/f/other.mkv'], autoLoadSubtitles: false);
    expect(native.last('open').containsKey('facts'), isFalse);
    await e.dispose();
  });

  test('a film the rules give to libmpv goes there at once', () async {
    native.refuse['open'] = 'unsupported';
    final e = make();
    await e.open(
      ['http://127.0.0.1:9/x/live'],
      start: const Duration(minutes: 1),
      autoLoadSubtitles: false,
    );
    await _settle();
    expect(usual.single.calls.last, 'open:1:0:60000:true');
    expect(native.last('close'), {'release_audio': false});
    await e.dispose();
  });

  test('a seek is shown at once and old positions do not undo it', () async {
    final e = make();
    await e.open(['/f/film.mkv'], autoLoadSubtitles: false);
    await native.loaded();
    final seek = e.seek(const Duration(minutes: 5));
    expect(e.state.value.position, const Duration(minutes: 5));
    await native.send({
      'type': 'position',
      'position_ms': 1000,
      'buffered_ms': 1000,
    });
    expect(e.state.value.position, const Duration(minutes: 5));
    await seek;
    await native.send({
      'type': 'position',
      'position_ms': 300500,
      'buffered_ms': 301000,
    });
    expect(e.state.value.position, const Duration(milliseconds: 300500));
    await e.dispose();
  });

  test('a film that goes on is never at zero', () async {
    final e = make();
    final positions = <Duration>[];
    e.state.addListener(() => positions.add(e.state.value.position));
    await e.open(
      ['/f/film.mkv'],
      start: const Duration(minutes: 2),
      autoLoadSubtitles: false,
    );
    await native.loaded(at: 120000);
    expect(positions, everyElement(const Duration(minutes: 2)));
    await e.dispose();
  });

  test('the film before has no say in the next one', () async {
    final e = make();
    await e.open(['/f/1.mkv'], autoLoadSubtitles: false);
    await native.loaded(at: 200000);
    await e.open(['/f/2.mkv'], autoLoadSubtitles: false);
    expect(e.state.value.position, Duration.zero);
    expect(e.state.value.duration, Duration.zero);
    // A pause just before was on its way.
    await native.send({
      'type': 'state',
      'film': 1,
      'state': jsonEncode({...native.state, 'position_ms': 200000}),
    });
    expect(e.state.value.position, Duration.zero);
    expect(e.state.value.duration, Duration.zero);
    await e.dispose();
  });

  test('a subtitle file with a percent sign in its name', () async {
    final e = make();
    await e.open(['/f/film.mkv'], autoLoadSubtitles: false);
    await native.loaded();
    await e.addExternalSubtitle('/f/100%.srt');
    expect(native.last('addSubtitle')['title'], '100%.srt');
    await e.dispose();
  });

  test('settings from before the film reach it', () async {
    final e = make();
    await e.setRate(1.25);
    await e.setVolume(70);
    await e.setSubtitleDelay(const Duration(seconds: 1));
    expect(native.calls, isEmpty);
    await e.open(['/f/film.mkv'], autoLoadSubtitles: false);
    expect(native.methods, [
      'create',
      'setRate',
      'setVolume',
      'setSubtitleDelay',
      'open',
    ]);
    await e.dispose();
  });

  group('the usual engine takes over', () {
    test('a file that does not open: from the same place', () async {
      final e = make();
      await e.setRate(1.5);
      await e.open(
        ['/f/film.mkv'],
        start: const Duration(minutes: 3),
        play: false,
        autoLoadSubtitles: false,
      );
      await native.send({
        'type': 'state',
        'state': jsonEncode({
          'loaded': false,
          'error': {'kind': 'unsupported', 'details': 'vc1'},
        }),
      });
      await _settle();
      expect(usual.single.calls, contains('rate:1.5'));
      expect(usual.single.calls.last, 'open:1:0:180000:false');
      expect(usual.single.uris, ['/f/film.mkv']);
      expect(native.last('close'), {'release_audio': false});
      expect(e.state.value.error, isNull);
      expect(e.systemPip.value, isFalse);
      // From here on it is asked.
      await e.seek(const Duration(minutes: 4));
      expect(usual.single.calls.last, 'seek:240000');
      expect(e.state.value.position, const Duration(minutes: 4));
      await e.dispose();
      expect(usual.single.disposed, isTrue);
    });

    test('in the middle: the same tracks, no jump to zero', () async {
      final positions = <Duration>[];
      final e = make();
      e.state.addListener(() => positions.add(e.state.value.position));
      await e.open(['/f/film.mkv'], autoLoadSubtitles: false);
      await e.addSubtitle(
        const ExternalSubtitle(uri: '/f/film.srt', title: 'film.srt'),
      );
      await native.loaded(at: 200000);
      await native.change({'audio_track': '2', 'subtitle_track': '3'});
      positions.clear();
      await native.change({
        'error': {'kind': 'decoder', 'details': 'broken'},
      });
      await _settle();
      await _settle();
      final calls = usual.single.calls;
      expect(calls, contains('open:1:0:200000:true'));
      expect(usual.single.addedSubtitles.single.title, 'film.srt');
      expect(usual.single.state.value.audioTrack!.id, 'a2');
      expect(usual.single.state.value.subtitleTrack!.id, 's1');
      expect(positions, everyElement(const Duration(milliseconds: 200000)));
      await e.dispose();
    });

    test('an event of the closed film changes nothing', () async {
      final e = make();
      await e.open(['/f/film.mkv'], autoLoadSubtitles: false);
      await native.loaded(at: 5000);
      await native.change({
        'error': {'kind': 'decoder', 'details': 'x'},
      });
      await _settle();
      await native.change({'error': null, 'position_ms': 9000});
      expect(usual, hasLength(1));
      expect(e.state.value.position, const Duration(seconds: 5));
      await e.dispose();
    });

    test('a delay set right after open: the new film, once', () async {
      // The player screen does so for a series with a remembered delay.
      for (final uri in ['/f/2.mkv', 'https://host/2.m3u8']) {
        usual.clear();
        final e = make();
        await e.open(['/f/1.mkv'], autoLoadSubtitles: false);
        await native.loaded(at: 200000);
        final opened = e.open(
          [uri],
          start: const Duration(minutes: 1),
          autoLoadSubtitles: false,
        );
        final delayed = e.setAudioDelay(const Duration(milliseconds: 100));
        await opened;
        await delayed;
        await _settle();
        expect(usual.single.uris, [uri]);
        expect(usual.single.calls.where((c) => c.startsWith('open')), [
          'open:1:0:60000:true',
        ]);
        expect(native.last('open')['uri'], '/f/1.mkv');
        await e.dispose();
      }
    });

    test('a pause in the window of the system stays one', () async {
      final e = make();
      await e.open(['/f/film.mkv'], autoLoadSubtitles: false);
      await native.loaded(at: 1000);
      await native.change({'playing': false});
      await native.change({
        'error': {'kind': 'decoder', 'details': 'x'},
      });
      await _settle();
      expect(usual.single.calls, contains('open:1:0:1000:false'));
      await e.dispose();
    });

    test('what only it plays goes there at once', () async {
      for (final uris in [
        ['edl://%3%a.b;%3%c.d'],
        ['https://host/live/index.m3u8'],
        ['/f/a.mkv', '/f/b.mkv'],
      ]) {
        native.calls.clear();
        usual.clear();
        final e = make();
        await e.open(uris);
        expect(usual.single.uris, uris);
        expect(native.calls, isEmpty);
        await e.dispose();
      }
    });

    test('sound settings, a refused speed and foreign subtitles', () async {
      Future<AppleEngine> playing() async {
        usual.clear();
        final e = make();
        await e.open(['/f/film.mkv'], autoLoadSubtitles: false);
        await native.loaded(at: 1000);
        return e;
      }

      var e = await playing();
      await e.setAudioDelay(Duration.zero);
      expect(usual, isEmpty);
      await e.setAudioDelay(const Duration(milliseconds: 100));
      expect(usual.single.calls, contains('open:1:0:1000:true'));
      await e.dispose();

      e = await playing();
      native.refuse['setRate'] = 'unsupported';
      await e.setRate(4);
      expect(usual.single.state.value.rate, 4);
      native.refuse.clear();
      await e.dispose();

      e = await playing();
      await e.addSubtitle(
        const ExternalSubtitle(uri: '/f/film.sub', title: 'film.sub'),
        select: true,
      );
      expect(usual.single.addedSubtitles.single.title, 'film.sub');
      expect(usual.single.state.value.subtitleTrack!.title, 'film.sub');
      await e.dispose();

      // A missing file is only a missing file.
      e = await playing();
      native.refuse['addSubtitle'] = 'source';
      await e.addSubtitle(
        const ExternalSubtitle(uri: '/f/gone.srt', title: 'gone.srt'),
      );
      expect(usual, isEmpty);
      await e.dispose();
    });

    test('PLAY-DSK-004: Dolby Digital for a receiver', () async {
      native.stats = {...native.stats, 'audio_codec': 'ac3'};
      final e = make();
      await e.setAudioPassthrough('ac3');
      await e.open(['/f/film.mkv'], start: const Duration(minutes: 3));
      expect(usual, isEmpty);
      await native.loaded(at: 180000);
      await _settle();
      expect(usual.single.audioPassthrough, 'ac3');
      // As if it were opened there at once: the screen chooses the tracks.
      expect(usual.single.calls.last, 'open:1:0:180000:true');
      expect(usual.single.autoLoadSubtitles, isTrue);
      await e.dispose();
    });

    test('PLAY-DSK-004: only a track the receiver takes', () async {
      final e = make();
      await e.setAudioPassthrough('ac3');
      await e.open(['/f/film.mkv'], autoLoadSubtitles: false);
      await native.loaded(at: 1000);
      await native.change({
        'audio_tracks': [
          {'id': '1', 'codec': 'eac3'},
          {'id': '2', 'codec': 'ac3'},
          {'id': '3', 'codec': 'aac'},
        ],
      });
      await e.setAudioTrack(e.state.value.audioTracks.last);
      expect(usual, isEmpty);
      expect(native.last('setAudioTrack'), {'track': '3'});
      await e.setAudioTrack(e.state.value.audioTracks[1]);
      expect(usual.single.calls, contains('open:1:0:1000:true'));
      expect(usual.single.state.value.audioTrack!.id, 'a2');
      await e.dispose();
    });

    test('ASS in the style of the user', () async {
      final e = make();
      await e.open(['/f/film.mkv'], autoLoadSubtitles: false);
      await native.loaded(at: 1000);
      await e.setSubtitleRendering(
        const SubtitleRenderOptions(overrideAssStyle: true),
      );
      expect(usual, isEmpty);
      await native.change({'subtitle_track': '4'});
      await _settle();
      await _settle();
      expect(usual.single.state.value.subtitleTrack!.id, 's2');
      await e.dispose();
    });

    test('no native side at all', () async {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, null);
      final e = make();
      await e.open(['/f/film.mkv']);
      expect(usual.single.calls.last, 'open:1:0:0:true');
      await e.dispose();
    });

    test('the next film starts with our engine again', () async {
      final e = make();
      await e.open(['https://host/a.m3u8']);
      await e.open(['/f/film.mkv'], autoLoadSubtitles: false);
      expect(usual.single.disposed, isTrue);
      expect(native.methods, ['create', 'open']);
      await native.loaded();
      expect(e.state.value.duration, const Duration(minutes: 10));
      await e.dispose();
    });

    test('libmpv is missing too: an error, not a crash', () async {
      final e = AppleEngine(
        fallback: ({bool video = true}) =>
            throw const PlayerEngineUnavailable('no libmpv'),
      );
      await e.open(['/f/film.mkv'], autoLoadSubtitles: false);
      await native.change({
        'error': {'kind': 'source', 'details': 'x'},
      });
      await _settle();
      expect(e.state.value.error, isNotNull);
      await e.dispose();
    });
  });

  test('subtitle files next to a local film are added', () async {
    final dir = Directory.systemTemp.createTempSync('apple_engine');
    addTearDown(() => dir.deleteSync(recursive: true));
    for (final f in ['Film.mkv', 'film.en.srt', 'Film.ass', 'other.srt']) {
      File('${dir.path}/$f').createSync();
    }
    final e = make();
    await e.open(['${dir.path}/Film.mkv']);
    await native.loaded();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(
      [
        for (final (m, a) in native.calls)
          if (m == 'addSubtitle') a['title'],
      ],
      ['Film.ass', 'film.en.srt'],
    );
    // The usual engine gets the same ones, not a second set of its own.
    await native.change({
      'error': {'kind': 'decoder', 'details': 'x'},
    });
    await _settle();
    await _settle();
    expect(usual.single.autoLoadSubtitles, isFalse);
    expect(usual.single.addedSubtitles.map((s) => s.title), [
      'Film.ass',
      'film.en.srt',
    ]);
    await e.dispose();
    // The engine of Apple devices: a path with «\\» never comes to it.
  }, skip: Platform.isWindows);

  test('statistics are read only while somebody looks', () async {
    final e = make();
    await e.open(['http://127.0.0.1:9/f.mkv'], autoLoadSubtitles: false);
    await native.loaded();
    expect(native.methods, isNot(contains('stats')));
    e.setExtraStats({'Source': 'NAS'});
    await e.setStatsActive(true);
    expect(e.state.value.playbackStats!.videoCodec, 'hevc');
    expect(e.state.value.playbackStats!.source, PlaybackSource.network);
    expect(e.state.value.stats, {'Source': 'NAS'});
    await e.setStatsActive(false);
    await e.dispose();
  });

  test('closed: nothing is sent and nothing is heard', () async {
    final e = make();
    await e.open(['/f/film.mkv'], autoLoadSubtitles: false);
    await native.loaded();
    final before = e.state.value;
    await e.dispose();
    native.calls.clear();
    await native.change({'position_ms': 77});
    await e.play();
    await e.seek(const Duration(seconds: 1));
    expect(native.calls, isEmpty);
    expect(e.state.value, same(before));
  });

  test('BUG-253: the app quits: every film ends, none moves on', () async {
    final films = [make(), make()];
    for (final e in films) {
      await e.open(['/f/film.mkv'], autoLoadSubtitles: false);
    }
    final handed = make();
    await handed.open(['https://host/a.m3u8']);
    await EngineShutdown.disposeAll();
    expect(native.methods.where((m) => m == 'close'), hasLength(2));
    expect(usual.single.disposed, isTrue);
    // libmpv started now would outlive Dart and crash.
    for (final id in [1, 2]) {
      await native.send({
        'type': 'state',
        'state': jsonEncode({
          'loaded': false,
          'error': {'kind': 'source', 'details': 'x'},
        }),
      }, to: id);
    }
    await films.first.setAudioDelay(const Duration(milliseconds: 100));
    await _settle();
    expect(usual, hasLength(1));
    // The screen is still there and closes later.
    await films.first.dispose();
    expect(native.methods.where((m) => m == 'close'), hasLength(2));
  });

  testWidgets('a Mac: the film stays in the mini window', (t) async {
    addTearDown(t.view.reset);
    addTearDown(() => noteWindowFullscreen(false));
    final pip = SystemPip(
      channel: const MethodChannel('test/mini'),
      enabled: true,
      window: true,
      leavesFullscreen: true,
    );
    final pipCalls = <String>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('test/mini'),
      (call) async {
        pipCalls.add(call.method);
        return call.method == 'isSupported' || call.method == 'enter'
            ? true
            : null;
      },
    );
    await t.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          request: const PlayRequest(uri: '/f/film.mkv', title: 'Film'),
          onProgress: (_, _) {},
          engineFactory: AppleEngine.wrap(base),
          pip: pip,
        ),
      ),
    );
    await t.pump();
    await native.loaded();
    await t.pump();
    await t.pump();
    final mini = find.byKey(const ValueKey('mini-window'));
    await t.tap(find.byKey(const ValueKey('osd-pip')));
    await t.pump();
    await t.pump();
    expect(mini, findsOneWidget);
    // The same film, where the small window has it.
    final large = t.view.physicalSize;
    t.view.physicalSize = const Size(1260, 708);
    await t.pump();
    await t.pump();
    expect(find.byType(VideoHole), findsOneWidget);
    final placed = native.last('place');
    expect((placed['width'], placed['height']), (1260.0, 708.0));
    expect(native.methods, isNot(contains('close')));

    // The usual engine goes on in the same window.
    await native.change({
      'error': {'kind': 'decoder', 'details': 'x'},
    });
    await t.pump();
    await t.pump();
    expect(find.byType(VideoHole), findsNothing);
    expect(mini, findsOneWidget);
    expect(pipCalls, isNot(contains('leave')));

    t.view.physicalSize = large;
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump();
    await t.pump();
    expect(pipCalls, contains('leave'));
    expect(mini, findsNothing);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 31));
  });

  testWidgets('the player screen: black, then a hole over the film', (t) async {
    final pip = SystemPip(
      channel: const MethodChannel('test/pip'),
      enabled: true,
      window: false,
      overApp: true,
    );
    final pipCalls = <String>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('test/pip'),
      (call) async {
        pipCalls.add(call.method);
        return true;
      },
    );
    await t.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          request: const PlayRequest(uri: '/f/film.mkv', title: 'Film'),
          onProgress: (_, _) {},
          engineFactory: AppleEngine.wrap(base),
          pip: pip,
        ),
      ),
    );
    await t.pump();
    expect(find.byType(VideoHole), findsNothing);
    expect(find.byKey(const ValueKey('osd-pip')), findsNothing);
    await native.loaded();
    await t.pump();
    await t.pump();
    expect(find.byType(VideoHole), findsOneWidget);
    final placed = native.last('place');
    expect((placed['width'], placed['height']), (2400.0, 1800.0));
    expect(placed['fit'], 'contain');

    // The system's window is above the app, which keeps its controls.
    await t.tap(find.byKey(const ValueKey('osd-pip')));
    await t.pump();
    expect(pipCalls, contains('enter'));
    pip.onChanged(inPip: true);
    t.state<PlayerScreenState>(find.byType(PlayerScreen)).osd.show();
    await t.pump();
    await t.tap(find.byKey(const ValueKey('osd-pip')));
    await t.pump();
    expect(pipCalls, contains('leave'));
    pip.onChanged(inPip: false);

    // The usual engine takes over: its own picture, no system PiP.
    await native.change({
      'error': {'kind': 'decoder', 'details': 'x'},
    });
    await t.pump();
    await t.pump();
    expect(find.byType(VideoHole), findsNothing);
    expect(find.byKey(const ValueKey('osd-pip')), findsNothing);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 31));
  });
}

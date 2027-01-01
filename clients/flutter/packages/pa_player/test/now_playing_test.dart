// SPDX-License-Identifier: MPL-2.0
//
// MUS-005: the Now Playing format line («FLAC · 24/96 · bit-perfect»), its
// transport and output picker, and the mini player on a phone, the desktop
// and TV (focus with the remote).

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

const _hiRes = AudioFormat(codec: 'flac', sampleRateHz: 96000, bitDepth: 24);

List<PlayRequest> _tracks(int n, {AudioFormat? format = _hiRes}) => [
  for (var i = 0; i < n; i++)
    PlayRequest(
      uri: '/music/$i.flac',
      title: 'Track $i',
      artist: 'Artist',
      album: 'Album',
      audioFormat: format,
    ),
];

/// An engine whose output is bit-perfect (what MUS-009 brings).
class _BitPerfectEngine extends FakePlayerEngine implements BitPerfectEngine {
  @override
  bool bitPerfect = true;

  @override
  int exactBits = 32;
}

void _surface(WidgetTester t, Size size) {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
}

void main() {
  group('format line', () {
    test('lossless: codec and bit depth / sample rate', () {
      expect(audioFormatLine(_hiRes), 'FLAC · 24/96');
      expect(
        audioFormatLine(
          const AudioFormat(codec: 'alac', sampleRateHz: 44100, bitDepth: 16),
        ),
        'ALAC · 16/44.1',
      );
      expect(
        audioFormatLine(const AudioFormat(codec: 'flac', sampleRateHz: 88200)),
        'FLAC · 88.2 kHz',
      );
      expect(
        audioFormatLine(_hiRes, bitPerfect: true),
        'FLAC · 24/96 · bit-perfect',
      );
    });

    test('lossy, DSD and unknown', () {
      expect(
        audioFormatLine(
          const AudioFormat(
            codec: 'mp3',
            sampleRateHz: 44100,
            bitrateKbps: 320,
          ),
        ),
        'MP3 · 320 kbps',
      );
      expect(
        audioFormatLine(const AudioFormat(codec: 'dsd', sampleRateHz: 2822400)),
        'DSD64',
      );
      const dsd128 = AudioFormat(codec: 'dsd', sampleRateHz: 5644800);
      expect(
        audioFormatLine(
          dsd128,
          dsd: const DsdStream(
            dsdRateHz: 5644800,
            pcmRateHz: 176400,
            dop: false,
          ),
        ),
        'DSD128 → PCM 176.4 kHz',
      );
      expect(
        audioFormatLine(
          dsd128,
          bitPerfect: true,
          dsd: const DsdStream(
            dsdRateHz: 5644800,
            pcmRateHz: 352800,
            dop: true,
          ),
        ),
        'DSD128 · DoP · bit-perfect',
      );
      expect(audioFormatLine(const AudioFormat(codec: 'opus')), 'OPUS');
      expect(audioFormatLine(const AudioFormat(sampleRateHz: 48000)), isNull);
      expect(audioFormatLine(null), isNull);
    });

    test('libmpv codec names map to the library ones', () {
      expect(engineCodec('pcm_s24le'), 'pcm');
      expect(engineCodec('dsd_lsbf_planar'), 'dsd');
      expect(engineCodec('FLAC'), 'flac');
      expect(engineCodec(''), isNull);
    });

    test('survives the saved queue', () {
      final json = musicRequestToJson(_tracks(1).single);
      expect(musicRequestFromJson(json)!.audioFormat, _hiRes);
    });
  });

  group('controller', () {
    test('the library format, else the codec the engine decodes', () async {
      final engine = FakePlayerEngine()
        ..openAudioTracks = const [MediaTrack(id: '1', codec: 'flac')];
      final c = MusicPlayerController(
        engineFactory: ({bool video = true}) => engine,
      );
      addTearDown(c.dispose);
      await c.play(_tracks(1));
      expect(c.formatLine, 'FLAC · 24/96');
      expect(c.bitPerfect, isFalse, reason: 'shared libmpv output');

      await c.play(_tracks(1, format: null));
      expect(c.formatLine, 'FLAC');
    });

    test(
      'bit-perfect only when the engine says so and no gain applies',
      () async {
        final engine = _BitPerfectEngine();
        final c = MusicPlayerController(
          engineFactory: ({bool video = true}) => engine,
        );
        addTearDown(c.dispose);
        await c.play(_tracks(2));
        expect(c.bitPerfect, isFalse, reason: 'ReplayGain changes the samples');

        await c.setAudioProfile(
          const AudioProfile(replayGain: ReplayGainMode.off),
        );
        expect(c.bitPerfect, isTrue);
        expect(c.formatLine, 'FLAC · 24/96 · bit-perfect');

        await c.setDucked(true);
        expect(c.bitPerfect, isFalse, reason: 'ducked for another app');
        await c.setDucked(false);
        engine.exactBits = 16;
        expect(c.bitPerfect, isFalse, reason: 'the file holds more bits');
        engine.exactBits = 24;
        expect(c.bitPerfect, isTrue);
        engine.bitPerfect = false;
        expect(c.formatLine, 'FLAC · 24/96');

        engine.bitPerfect = true;
        await c.play(_tracks(1, format: const AudioFormat(codec: 'mp3')));
        expect(c.bitPerfect, isFalse, reason: 'nothing lossless to keep');
      },
    );
  });

  group('Now Playing', () {
    late FakePlayerEngine engine;
    late MusicPlayerController c;
    late List<MethodCall> pickerCalls;
    const channel = MethodChannel('test/audio_output');

    setUp(() {
      engine = FakePlayerEngine(loadedDuration: const Duration(minutes: 4));
      c = MusicPlayerController(engineFactory: ({bool video = true}) => engine);
      pickerCalls = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            pickerCalls.add(call);
            return true;
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    for (final size in [const Size(400, 900), const Size(1600, 900)]) {
      testWidgets('${size.width}px: transport, times, format, output', (
        t,
      ) async {
        _surface(t, size);
        await c.play(_tracks(3));
        engine.advance(const Duration(seconds: 65));
        await t.pumpWidget(
          MaterialApp(
            home: NowPlayingScreen(
              controller: c,
              audioOutput: SystemAudioOutput(
                channel: channel,
                platform: TargetPlatform.android,
              ),
            ),
          ),
        );
        await t.pump(const Duration(milliseconds: 500));

        expect(find.text('FLAC · 24/96'), findsOneWidget);
        expect(find.byKey(const ValueKey('np-format')), findsOneWidget);
        // The seek bar shows the elapsed time.
        expect(find.text('1:05'), findsOneWidget);

        await t.tap(find.byKey(const ValueKey('np-play')));
        await t.pump();
        expect(engine.calls.last, 'pause');
        await t.tap(find.byKey(const ValueKey('np-play')));
        await t.pump();
        expect(engine.calls.last, 'play');

        await t.tap(find.byKey(const ValueKey('np-next')));
        await t.pump();
        expect(engine.calls.last, 'jump:1');
        expect(find.byKey(const ValueKey('np-title')), findsOneWidget);
        expect(
          t.widget<Text>(find.byKey(const ValueKey('np-title'))).data,
          'Track 1',
        );
        // Past the restart threshold «previous» restarts the track.
        engine.advance(const Duration(seconds: 10));
        await t.tap(find.byKey(const ValueKey('np-prev')));
        await t.pump();
        expect(engine.calls.last, 'seek:0');

        await t.tap(find.byKey(const ValueKey('np-shuffle')));
        await t.pump();
        expect(c.shuffle, isTrue);
        await t.tap(find.byKey(const ValueKey('np-repeat')));
        await t.pump();
        expect(c.repeat, QueueRepeat.all);

        await t.tap(find.byKey(const ValueKey('np-output')));
        await t.pump();
        expect(pickerCalls.single.method, 'showPicker');

        // The cover stands alone; the queue opens beside it (on a phone the
        // cover steps up into the corner) and closes again.
        expect(find.byType(NowPlayingQueue), findsNothing);
        await t.tap(find.byKey(const ValueKey('np-show-queue')));
        await t.pumpAndSettle();
        expect(find.byType(NowPlayingQueue), findsOneWidget);
        await t.tap(find.byKey(const ValueKey('np-show-queue')));
        await t.pumpAndSettle();
        expect(find.byType(NowPlayingQueue), findsNothing);
      });
    }

    for (final key in [
      LogicalKeyboardKey.escape,
      LogicalKeyboardKey.gameButtonB,
    ]) {
      testWidgets('${key.keyLabel} closes it, the music plays (BUG-295)', (
        t,
      ) async {
        _surface(t, const Size(1600, 900));
        await c.play(_tracks(3));
        await t.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => NowPlayingScreen(controller: c),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        );
        await t.tap(find.text('open'));
        await t.pump();
        await t.pump(const Duration(milliseconds: 500));
        expect(find.byType(NowPlayingScreen), findsOneWidget);
        await t.sendKeyEvent(key);
        await t.pump();
        await t.pump(const Duration(milliseconds: 500));
        expect(find.byType(NowPlayingScreen), findsNothing);
        expect(c.current?.title, 'Track 0');
        expect(engine.calls, isNot(contains('pause')));
      });
    }

    testWidgets('a track of the queue is a button for a screen reader', (
      t,
    ) async {
      final semantics = t.ensureSemantics();
      _surface(t, const Size(1600, 900));
      await c.play(_tracks(3));
      await t.pumpWidget(MaterialApp(home: NowPlayingScreen(controller: c)));
      await t.pump(const Duration(milliseconds: 500));
      await t.tap(find.byKey(const ValueKey('np-show-queue')));
      await t.pumpAndSettle();
      expect(
        t.getSemantics(find.byKey(const ValueKey('queue-1'))),
        isSemantics(
          label: 'Track 1\nArtist',
          isButton: true,
          hasTapAction: true,
        ),
      );
      semantics.dispose();
    });

    testWidgets('«Back» closes the queue first, then the page', (t) async {
      _surface(t, const Size(400, 900));
      await c.play(_tracks(3));
      await t.pumpWidget(const MaterialApp(home: Text('under')));
      final nav = t.state<NavigatorState>(find.byType(Navigator));
      nav.push(
        MaterialPageRoute<void>(
          builder: (_) => NowPlayingScreen(controller: c),
        ),
      );
      await t.pumpAndSettle();
      final cover = find.byType(CoverSwap);
      final large = t.getSize(cover).width;
      await t.tap(find.byKey(const ValueKey('np-show-queue')));
      await t.pumpAndSettle();
      expect(t.getSize(cover).width, lessThan(large / 3));
      await nav.maybePop();
      await t.pumpAndSettle();
      expect(find.byType(NowPlayingQueue), findsNothing);
      expect(t.getSize(cover).width, large);
      await nav.maybePop();
      await t.pumpAndSettle();
      expect(find.byType(NowPlayingScreen), findsNothing);
    });

    testWidgets('a second touch turns the opening round where it is', (
      t,
    ) async {
      _surface(t, const Size(400, 900));
      await c.play(_tracks(3));
      await t.pumpWidget(MaterialApp(home: NowPlayingScreen(controller: c)));
      await t.pump(const Duration(milliseconds: 500));
      final button = find.byKey(const ValueKey('np-show-queue'));
      final cover = find.byType(CoverSwap);
      await t.tap(button);
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
      final half = t.getSize(cover).width;
      await t.tap(button);
      await t.pump();
      await t.pump(const Duration(milliseconds: 16));
      expect(
        (t.getSize(cover).width - half).abs(),
        lessThan(40),
        reason: 'it does not jump to either end',
      );
      await t.pumpAndSettle();
      expect(find.byType(NowPlayingQueue), findsNothing);
    });

    testWidgets('the arrows of a remote on the line seek by 10 s', (t) async {
      _surface(t, const Size(960, 540));
      await c.play(_tracks(1));
      engine.advance(const Duration(seconds: 60));
      await t.pumpWidget(
        MaterialApp(home: NowPlayingScreen(controller: c, tv: true)),
      );
      await t.pump(const Duration(milliseconds: 500));
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pump();
      expect(engine.calls.last, 'seek:70000');
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await t.pump();
      expect(engine.calls.last, 'seek:60000');
      expect(t.takeException(), isNull);
    });

    testWidgets('no output button where the platform has no picker', (t) async {
      _surface(t, const Size(400, 900));
      await c.play(_tracks(1, format: null));
      await t.pumpWidget(
        MaterialApp(
          home: NowPlayingScreen(
            controller: c,
            audioOutput: SystemAudioOutput(
              channel: channel,
              platform: TargetPlatform.linux,
            ),
          ),
        ),
      );
      await t.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const ValueKey('np-output')), findsNothing);
      expect(
        find.byKey(const ValueKey('np-format')),
        findsNothing,
        reason: 'nothing known about the stream',
      );
      await t.pump(const Duration(milliseconds: 500));
    });
  });

  group('mini player', () {
    late FakePlayerEngine engine;
    late MusicPlayerController c;

    setUp(() {
      engine = FakePlayerEngine();
      c = MusicPlayerController(engineFactory: ({bool video = true}) => engine);
    });

    Widget host(MiniPlayerStyle style) => MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: NowPlayingBar(controller: c, style: style),
        ),
      ),
    );

    // BUG-134: with Reduce Motion the artwork does not pulse on pause.
    for (final reduce in [true, false]) {
      testWidgets('the artwork on pause, Reduce Motion: $reduce', (t) async {
        _surface(t, const Size(400, 800));
        await t.pumpWidget(
          MediaQuery(
            data: MediaQueryData(
              size: const Size(400, 800),
              disableAnimations: reduce,
            ),
            child: MaterialApp(home: NowPlayingScreen(controller: c)),
          ),
        );
        await c.play(_tracks(2));
        await t.pumpAndSettle();
        c.pause();
        await t.pumpAndSettle();
        final scales = t
            .widgetList<AnimatedScale>(find.byType(AnimatedScale))
            .map((w) => w.scale);
        expect(scales.contains(0.86), !reduce);
      });
    }

    testWidgets('phone: a capsule that opens Now Playing', (t) async {
      _surface(t, const Size(400, 800));
      await t.pumpWidget(host(MiniPlayerStyle.capsule));
      expect(find.byKey(const ValueKey('now-playing-bar')), findsNothing);
      await c.play(_tracks(2));
      await t.pump();
      expect(find.byKey(const ValueKey('mini-player-capsule')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('bar-title')));
      await t.pumpAndSettle();
      expect(find.byType(NowPlayingScreen), findsOneWidget);
    });

    testWidgets('desktop: a bar with transport, seek and format', (t) async {
      _surface(t, const Size(1280, 800));
      await t.pumpWidget(host(MiniPlayerStyle.bar));
      await c.play(_tracks(3));
      await t.pump();
      expect(find.byKey(const ValueKey('mini-player-bar')), findsOneWidget);
      expect(find.byKey(const ValueKey('bar-seek')), findsOneWidget);
      expect(find.text('FLAC · 24/96'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('bar-next')));
      await t.pump();
      expect(engine.calls.last, 'jump:1');
      await t.tap(find.byKey(const ValueKey('bar-prev')));
      await t.pump();
      expect(engine.calls.last, 'jump:0');
      await t.tap(find.byKey(const ValueKey('bar-play')));
      await t.pump();
      expect(engine.calls.last, 'pause');
      await t.tap(find.byKey(const ValueKey('bar-open')));
      await t.pumpAndSettle();
      expect(find.byType(NowPlayingScreen), findsOneWidget);
    });

    testWidgets('phone: a swipe down or aside closes the capsule (BUG-071)', (
      t,
    ) async {
      _surface(t, const Size(400, 800));
      await t.pumpWidget(host(MiniPlayerStyle.capsule));
      await c.play(_tracks(2));
      await t.pump();
      await t.fling(
        find.byKey(const ValueKey('mini-player-capsule')),
        const Offset(0, 120),
        800,
      );
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('mini-player-capsule')), findsNothing);
      expect(c.current, isNull, reason: 'closing empties the queue');
      expect(engine.calls, contains('pause'));

      await c.play(_tracks(2));
      await t.pump();
      await t.fling(
        find.byKey(const ValueKey('mini-player-capsule')),
        const Offset(-150, 0),
        800,
      );
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('mini-player-capsule')), findsNothing);
    });

    testWidgets('desktop: «×» closes the bar (BUG-071)', (t) async {
      _surface(t, const Size(1280, 800));
      await t.pumpWidget(host(MiniPlayerStyle.bar));
      await c.play(_tracks(3));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('bar-close')));
      await t.pump();
      expect(find.byKey(const ValueKey('mini-player-bar')), findsNothing);
      expect(c.current, isNull);
    });

    testWidgets('paused a long time, the bar hides; playing shows it', (
      t,
    ) async {
      _surface(t, const Size(1280, 800));
      await t.pumpWidget(host(MiniPlayerStyle.bar));
      await c.play(_tracks(3));
      await t.pump();
      await t.pump(const Duration(hours: 1));
      expect(
        find.byKey(const ValueKey('mini-player-bar')),
        findsOneWidget,
        reason: 'it stays while the music plays',
      );
      await t.tap(find.byKey(const ValueKey('bar-play')));
      await t.pump();
      await t.pump(const Duration(minutes: 29));
      expect(find.byKey(const ValueKey('mini-player-bar')), findsOneWidget);
      await t.pump(const Duration(minutes: 2));
      expect(find.byKey(const ValueKey('mini-player-bar')), findsNothing);
      expect(c.current, isNotNull, reason: 'the queue stays');
      c.resume();
      await t.pump();
      expect(find.byKey(const ValueKey('mini-player-bar')), findsOneWidget);
    });

    testWidgets('TV: the remote focuses the plate; OK opens Now Playing', (
      t,
    ) async {
      _surface(t, const Size(1920, 1080));
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                const Focus(autofocus: true, child: Text('content')),
                const Spacer(),
                Align(
                  alignment: Alignment.bottomRight,
                  child: NowPlayingBar(
                    controller: c,
                    style: MiniPlayerStyle.tv,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await c.play(_tracks(2));
      await t.pump();
      expect(find.byKey(const ValueKey('mini-player-tv')), findsOneWidget);

      // D-pad down from the content lands on the plate.
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pump(const Duration(milliseconds: 200));
      final plate = find.byKey(const ValueKey('now-playing-bar'));
      final focused = FocusManager.instance.primaryFocus!.context!;
      expect(
        find.descendant(of: plate, matching: find.byWidget(focused.widget)),
        findsOneWidget,
      );
      final box = t.widget<AnimatedContainer>(
        find.byKey(const ValueKey('mini-player-tv')),
      );
      expect(
        (box.decoration! as BoxDecoration).color,
        PaTokens.focusRing,
        reason: 'the focused plate is drawn white',
      );

      // Play/pause on the remote.
      await t.sendKeyEvent(LogicalKeyboardKey.mediaPlayPause);
      await t.pump();
      expect(engine.calls.last, 'pause');

      // OK opens Now Playing.
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(find.byType(NowPlayingScreen), findsOneWidget);
    });

    testWidgets('TV: D-pad right from the plate reaches «×» (BUG-071)', (
      t,
    ) async {
      _surface(t, const Size(1920, 1080));
      await t.pumpWidget(host(MiniPlayerStyle.tv));
      await c.play(_tracks(2));
      await t.pump();
      Focus.of(
        t.element(find.byKey(const ValueKey('mini-player-tv'))),
      ).requestFocus();
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pump();
      final close = find.byKey(const ValueKey('bar-close'));
      final focused = FocusManager.instance.primaryFocus!.context!;
      expect(
        find.descendant(of: close, matching: find.byWidget(focused.widget)),
        findsOneWidget,
      );
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pump();
      expect(find.byKey(const ValueKey('mini-player-tv')), findsNothing);
      expect(c.current, isNull);
    });
  });
}

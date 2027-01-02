// SPDX-License-Identifier: MPL-2.0
//
// BUG-233: a lost connection is not the end of the film, the mini window
// says why the video stopped, and the player knows whose full screen it is.
// BUG-263: a Mac's closed window stops the film, and its full screen follows
// the last key.
import 'dart:io' show Platform;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/src/engine/source_check.dart';
import 'package:pa_player/testing.dart';

const _pip = MethodChannel('test/pip');
const _video = MethodChannel('com.alexmercerind/media_kit_video');

class _Harness {
  final engine = FakePlayerEngine(loadedDuration: const Duration(hours: 2));
  final progress = <(int, int)>[];
  int finished = 0;
  SleepTimerController? sleep;
  bool next = false;

  UpNextItem _item(int n) => UpNextItem(
    request: PlayRequest(uri: '/m/e$n.mkv', title: 'Episode $n'),
    onProgress: (_, _) {},
    loadNext: () async => _item(n + 1),
  );

  Future<void> open(
    WidgetTester t, {
    int startMs = 0,
    String uri = '/m/e1.mkv',
    bool? pauseInBackground,
  }) async {
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => PlayerScreen(
                  request: PlayRequest(
                    uri: uri,
                    title: 'Episode 1',
                    startPositionMs: startMs,
                  ),
                  onProgress: (p, d) => progress.add((p, d)),
                  onFinished: () => finished++,
                  loadNext: next ? () async => _item(2) : null,
                  sleepTimer: sleep,
                  pauseInBackground: pauseInBackground,
                  engineFactory: ({bool video = true}) => engine,
                  pip: SystemPip(channel: _pip, enabled: true, window: true),
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
  }

  /// The source is gone: libmpv says the file is over where it stands.
  Future<void> cut(WidgetTester t, Duration at) async {
    engine.emit((s) => s.copyWith(position: at));
    engine.emit((s) => s.copyWith(playing: false));
    engine.emit((s) => s.copyWith(completed: true));
    await t.pump();
  }

  String get lastOpen => engine.calls.lastWhere((c) => c.startsWith('open:'));
}

Finder _key(String k) => find.byKey(ValueKey(k));

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 1));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<String> window;

  setUp(() {
    window = [];
    debugRunnerFullscreen = false;
    messenger.setMockMethodCallHandler(_pip, (call) async => true);
    messenger.setMockMethodCallHandler(_video, (call) async {
      window.add(call.method);
      return null;
    });
  });
  tearDown(() async {
    debugRunnerFullscreen = false;
    await setWindowFullscreen(false);
    messenger.setMockMethodCallHandler(_pip, null);
    messenger.setMockMethodCallHandler(_video, null);
    debugRunnerFullscreen = null;
  });

  /// What the Mac's runner says on the channel of the mini window.
  Future<void> tell(String method, [Object? args]) =>
      messenger.handlePlatformMessage(
        _pip.name,
        _pip.codec.encodeMethodCall(MethodCall(method, args)),
        (_) {},
      );

  group('BUG-317: seeking forward after the end', () {
    testWidgets('keeps Up Next, and the next episode starts', (t) async {
      final h = _Harness()..next = true;
      await h.open(t);
      h.engine.emit((s) => s.copyWith(position: const Duration(hours: 2)));
      h.engine.finish();
      await t.pump();
      expect(_key('up-next-countdown'), findsOneWidget);
      final seeks = h.engine.calls.where((c) => c.startsWith('seek:')).length;
      for (var i = 0; i < 3; i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await t.pump();
      }
      expect(h.engine.calls.where((c) => c.startsWith('seek:')).length, seeks);
      expect(_key('up-next-countdown'), findsOneWidget);
      for (var i = 0; i < 11; i++) {
        await t.pump(const Duration(seconds: 1));
      }
      expect(h.engine.uris, ['/m/e2.mkv']);
      await _close(t);
    });

    testWidgets('seeking back still plays on from there', (t) async {
      final h = _Harness()..next = true;
      await h.open(t);
      h.engine.emit((s) => s.copyWith(position: const Duration(hours: 2)));
      h.engine.finish();
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await t.pump();
      final calls = h.engine.calls;
      expect(calls.where((c) => c.startsWith('seek:')).last, 'seek:7190000');
      expect(h.engine.state.value.playing, isTrue);
      expect(_key('up-next'), findsNothing);
      await _close(t);
    });
  });

  group('BUG-353: the track keys and the Up Next card', () {
    const next = LogicalKeyboardKey.mediaTrackNext;
    const chapters = [
      PlaybackChapter(start: Duration.zero),
      PlaybackChapter(start: Duration(minutes: 30)),
      PlaybackChapter(start: Duration(minutes: 110)),
    ];

    testWidgets('«next» on the card starts the next episode, once', (t) async {
      final h = _Harness()..next = true;
      h.engine.openChapters = chapters;
      await h.open(t);
      h.engine.finish();
      await t.pump();
      expect(_key('up-next'), findsOneWidget);
      await t.sendKeyDownEvent(next);
      await t.sendKeyRepeatEvent(next);
      await t.sendKeyUpEvent(next);
      await t.pump();
      expect(h.engine.uris, ['/m/e2.mkv']);
      expect(_key('up-next'), findsNothing);
      await _close(t);
    });

    testWidgets('the media panel echoes the key: the next episode plays', (
      t,
    ) async {
      final h = _Harness()..next = true;
      for (final (key, echo) in [
        (LogicalKeyboardKey.mediaPlayPause, MediaSessionCommand.pause),
        (next, MediaSessionCommand.next),
      ]) {
        await h.open(t);
        h.engine.finish();
        await t.pump();
        await t.sendKeyEvent(key);
        await t.pump();
        SystemMediaSession.instance.send(echo);
        await t.pump();
        expect(h.engine.uris, ['/m/e2.mkv'], reason: '$echo');
        expect(h.engine.state.value.playing, isTrue, reason: '$echo');
        await _close(t);
      }
    });

    testWidgets('«next» without the card goes through the chapters', (t) async {
      final h = _Harness()..next = true;
      h.engine.openChapters = chapters;
      await h.open(t);
      await t.sendKeyEvent(next);
      await t.sendKeyEvent(next);
      expect(h.engine.state.value.position, const Duration(minutes: 110));
      expect(h.engine.uris, ['/m/e1.mkv']);
      await _close(t);
    });

    testWidgets('«next» at the end of a film with nothing after it', (t) async {
      final h = _Harness();
      await h.open(t);
      h.engine.finish();
      await t.pump();
      await t.sendKeyEvent(next);
      await t.pump();
      expect(h.engine.uris, ['/m/e1.mkv']);
      expect(h.engine.state.value.completed, isTrue);
      expect(t.takeException(), isNull);
      await _close(t);
    });

    testWidgets('«previous» on the card goes back in this episode', (t) async {
      final h = _Harness()..next = true;
      await h.open(t);
      h.engine.finish();
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.mediaTrackPrevious);
      await t.pump();
      expect(h.engine.calls.sublist(h.engine.calls.length - 2), [
        'seek:0',
        'play',
      ]);
      expect(h.engine.uris, ['/m/e1.mkv']);
      await _close(t);
    });
  });

  group('BUG-263: a Mac', () {
    testWidgets('a closed window stops the film, a hidden one does not', (
      t,
    ) async {
      final h = _Harness();
      await h.open(t);
      h.engine.emit(
        (s) => s.copyWith(position: const Duration(minutes: 5), playing: true),
      );
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      expect(h.engine.state.value.playing, isTrue);
      // Saved when the window was hidden; the film went on after that.
      h.engine.emit((s) => s.copyWith(position: const Duration(minutes: 6)));
      h.progress.clear();
      await tell('closed');
      expect(h.engine.state.value.playing, isFalse);
      expect(h.progress.toSet(), {(360000, 7200000)});
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump();
      expect(h.engine.state.value.playing, isFalse);
      await _close(t);
    });

    testWidgets('no next episode starts behind a closed window', (t) async {
      final h = _Harness()..next = true;
      await h.open(t);
      h.engine.finish();
      await t.pump();
      expect(_key('up-next-countdown'), findsOneWidget);
      await tell('closed');
      for (var i = 0; i < 12; i++) {
        await t.pump(const Duration(seconds: 1));
      }
      expect(h.engine.uris, ['/m/e1.mkv']);
      expect(_key('up-next'), findsOneWidget);
      await _close(t);
    });

    testWidgets('the runner makes the window full screen', (t) async {
      debugRunnerFullscreen = true;
      const runner = MethodChannel(SystemPip.channelName);
      final asked = <Object?>[];
      messenger.setMockMethodCallHandler(runner, (call) async {
        if (call.method == 'setFullscreen') {
          asked.add((call.arguments as Map)['on']);
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(runner, null));
      // TV mode.
      await setWindowFullscreen(true);
      await tell('fullscreen', {'on': true, 'asked': true});
      final h = _Harness();
      await h.open(t);
      await t.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tell('fullscreen', {'on': false, 'asked': true});
      await t.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tell('fullscreen', {'on': true, 'asked': true});
      await t.pump();
      expect(asked, [true, false, true]);
      expect(window, isEmpty, reason: 'not media_kit, which cannot wait');
      // It is still the app's: Esc closes the film only.
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(find.byType(PlayerScreen), findsNothing);
      expect(windowFullscreen.value, isTrue);
      expect(asked, [true, false, true]);
    }, skip: !(Platform.isWindows || Platform.isLinux || Platform.isMacOS));
  });

  group('the source is lost in the middle', () {
    const at = Duration(minutes: 40);

    testWidgets('the position is kept, no Up Next, an error with Retry', (
      t,
    ) async {
      final h = _Harness()..next = true;
      await h.open(t);
      await h.cut(t, at);
      expect(h.progress.last, (at.inMilliseconds, 7200000));
      expect(h.finished, 0);
      expect(_key('up-next'), findsNothing);
      expect(find.text('Playback was interrupted'), findsOneWidget);
      for (var i = 0; i < 12; i++) {
        await t.pump(const Duration(seconds: 1));
      }
      expect(h.engine.uris, ['/m/e1.mkv']);

      await t.tap(_key('player-error-retry'));
      await t.pump();
      expect(h.lastOpen, 'open:1:0:2400000:true');
      expect(_key('player-error'), findsNothing);
      await _close(t);
      expect(h.progress.map((p) => p.$1), everyElement(lessThan(7200000)));
      expect(h.progress.last.$1, at.inMilliseconds);
    });

    testWidgets('BUG-802: from a server it goes on when the server is back', (
      t,
    ) async {
      addTearDown(() => PlayerScreenState.ask = askSource);
      var answer = SourceAnswer.away;
      var asked = 0;
      PlayerScreenState.ask = (_) async {
        asked++;
        return answer;
      };
      final h = _Harness();
      await h.open(t, uri: 'http://127.0.0.1:1/t/3/Dune.mkv');
      int opened() => h.engine.calls.where((c) => c.startsWith('open:')).length;
      await h.cut(t, at);
      for (var i = 0; i < 4; i++) {
        await t.pump(const Duration(seconds: 5));
      }
      expect(asked, 4);
      expect(opened(), 1);
      expect(_key('player-error'), findsOneWidget);

      answer = SourceAnswer.gives;
      await t.pump(const Duration(seconds: 5));
      await t.pump();
      expect(h.lastOpen, 'open:1:0:2400000:true');
      expect(_key('player-error'), findsNothing);

      // It stops there again although the server is there: a broken file.
      for (var i = 0; i < 8; i++) {
        await h.cut(t, at);
        await t.pump(const Duration(seconds: 90));
        await t.pump();
      }
      expect(opened(), 5);
      expect(_key('player-error'), findsOneWidget);

      // «Try again» gives it all its tries back.
      await t.tap(_key('player-error-retry'));
      await h.cut(t, at);
      await t.pump(const Duration(seconds: 5));
      await t.pump();
      expect(opened(), 7);
      await _close(t);
    });

    testWidgets('BUG-804: a file that does not open gets two more tries', (
      t,
    ) async {
      addTearDown(() => PlayerScreenState.ask = askSource);
      var answer = SourceAnswer.gives;
      PlayerScreenState.ask = (_) async => answer;
      final h = _Harness();
      await h.open(t, uri: 'http://127.0.0.1:1/t/3/Dune.mkv');
      int opened() => h.engine.calls.where((c) => c.startsWith('open:')).length;
      Future<void> refuses() async {
        h.engine.emit(
          (s) => s.copyWith(
            playing: false,
            error: const PlaybackError(PlaybackErrorCode.unsupportedFormat),
          ),
        );
        await t.pump();
        await t.pump(const Duration(seconds: 30));
        await t.pump();
      }

      for (var i = 0; i < 4; i++) {
        await refuses();
      }
      expect(opened(), 3);
      expect(_key('player-error'), findsOneWidget);

      // Its server says no: not asked again.
      await t.tap(_key('player-error-retry'));
      answer = SourceAnswer.refuses;
      await refuses();
      expect(opened(), 4);
      await _close(t);
    });

    testWidgets('BUG-804: a paused film comes back paused', (t) async {
      addTearDown(() => PlayerScreenState.ask = askSource);
      var answer = SourceAnswer.away;
      PlayerScreenState.ask = (_) async => answer;
      final h = _Harness();
      await h.open(t, uri: 'http://127.0.0.1:1/t/3/Dune.mkv');
      List<String> opened() => [
        ...h.engine.calls.where((c) => c.startsWith('open:')),
      ];
      final screen = t.state<PlayerScreenState>(find.byType(PlayerScreen));
      screen.togglePlay();
      await t.pump();
      await h.cut(t, at);
      await t.pump(const Duration(seconds: 30));
      expect(opened(), hasLength(1));
      answer = SourceAnswer.gives;
      await t.pump(const Duration(seconds: 30));
      await t.pump();
      expect(opened(), hasLength(2));
      expect(h.engine.state.value.playing, isFalse);
      // «Try again» is a wish to watch.
      answer = SourceAnswer.away;
      await h.cut(t, at);
      await t.tap(_key('player-error-retry'));
      await t.pump();
      expect(opened(), hasLength(3));
      expect(h.engine.state.value.playing, isTrue);
      await _close(t);
    });

    testWidgets('BUG-804: a film keeps its chosen subtitles', (t) async {
      addTearDown(() => PlayerScreenState.ask = askSource);
      PlayerScreenState.ask = (_) async => SourceAnswer.gives;
      const tracks = [
        MediaTrack(id: '1', language: 'en'),
        MediaTrack(id: '2', language: 'uk'),
      ];
      final h = _Harness()..engine.embeddedSubtitles = tracks;
      await h.open(t, uri: 'http://127.0.0.1:1/t/3/Dune.mkv');
      await t.pump(const Duration(seconds: 3));
      final screen = t.state<PlayerScreenState>(find.byType(PlayerScreen));
      await screen.selectSubtitle(tracks[1]);
      await h.cut(t, at);
      await t.pump(const Duration(seconds: 30));
      await t.pump(const Duration(seconds: 3));
      expect(h.engine.calls.where((c) => c.startsWith('open:')), hasLength(2));
      expect(h.engine.state.value.subtitleTrack, tracks[1]);
      await _close(t);
    });

    testWidgets('BUG-804: it does not start behind another app', (t) async {
      addTearDown(() => PlayerScreenState.ask = askSource);
      PlayerScreenState.ask = (_) async => SourceAnswer.gives;
      final h = _Harness();
      await h.open(
        t,
        uri: 'http://127.0.0.1:1/t/3/Dune.mkv',
        pauseInBackground: true,
      );
      int opened() => h.engine.calls.where((c) => c.startsWith('open:')).length;
      await h.cut(t, at);
      for (final s in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        t.binding.handleAppLifecycleStateChanged(s);
      }
      await t.pump(const Duration(seconds: 30));
      expect(opened(), 1);
      for (final s in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        t.binding.handleAppLifecycleStateChanged(s);
      }
      await t.pump(const Duration(seconds: 5));
      await t.pump();
      expect(opened(), 2);
      await _close(t);
    });

    testWidgets('a retry that fails too keeps the place for the next one', (
      t,
    ) async {
      final h = _Harness();
      await h.open(t, startMs: 60000);
      await h.cut(t, at);
      await t.tap(_key('player-error-retry'));
      h.engine.emit(
        (s) => s.copyWith(
          position: Duration.zero,
          duration: Duration.zero,
          playing: false,
          error: const PlaybackError(PlaybackErrorCode.openFailed),
        ),
      );
      await t.pump();
      await t.tap(_key('player-error-retry'));
      await t.pump();
      expect(h.lastOpen, 'open:1:0:2400000:true');
      await _close(t);
    });

    testWidgets('Play opens it again at that place, not at the start', (
      t,
    ) async {
      final h = _Harness();
      await h.open(t);
      await h.cut(t, at);
      SystemMediaSession.instance.send(MediaSessionCommand.play);
      await t.pump();
      expect(h.lastOpen, 'open:1:0:2400000:true');
      expect(h.engine.calls, isNot(contains('seek:0')));
      await _close(t);
    });

    testWidgets('a file a little shorter than it says has ended', (t) async {
      final h = _Harness();
      await h.open(t);
      await h.cut(t, const Duration(hours: 1, minutes: 58));
      expect(h.finished, 1);
      expect(h.progress.last, (7200000, 7200000));
      expect(_key('player-error'), findsNothing);
      await _close(t);
    });
  });

  group('the mini window', () {
    testWidgets('asks «Still watching?»', (t) async {
      final h = _Harness()
        ..next = true
        ..sleep = SleepTimerController(stillWatchingAfter: 1);
      await h.open(t);
      await t.sendKeyEvent(LogicalKeyboardKey.keyP);
      await t.pump();
      expect(_key('mini-window'), findsOneWidget);
      h.engine.finish();
      for (var i = 0; i < 11; i++) {
        await t.pump(const Duration(seconds: 1));
      }
      expect(h.engine.uris, ['/m/e2.mkv']);
      expect(h.sleep!.asking, isTrue);
      expect(
        find.text('Are you still watching?').hitTestable(),
        findsOneWidget,
      );
      await t.tap(_key('still-watching-yes'));
      await t.pump();
      expect(h.sleep!.asking, isFalse);
      expect(_key('still-watching-yes'), findsNothing);
      expect(h.engine.state.value.playing, isTrue);
      await _close(t);
      h.sleep!.dispose();
    });

    // BUG-356: without a mouse over it nothing was there for VoiceOver.
    testWidgets('has its buttons for a screen reader', (t) async {
      final semantics = t.ensureSemantics();
      final h = _Harness();
      await h.open(t);
      expect(find.bySemanticsLabel('Pause'), findsOneWidget);
      final toggle = find.bySemanticsLabel(RegExp('^Video'));
      expect(toggle, findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.keyP);
      await t.pumpAndSettle();
      expect(_key('mini-window'), findsOneWidget);
      expect(toggle, findsNothing);
      for (final name in ['Close', 'Pause', 'Back to the window']) {
        expect(find.bySemanticsLabel(name), findsOneWidget, reason: name);
      }
      t.semantics.tap(find.semantics.byLabel('Pause'));
      await t.pump();
      expect(h.engine.state.value.playing, isFalse);
      t.semantics.tap(find.semantics.byLabel('Back to the window'));
      await t.pumpAndSettle();
      expect(_key('mini-window'), findsNothing);
      await _close(t);
      semantics.dispose();
    });

    testWidgets('shows an error with Retry, however small it is', (t) async {
      final h = _Harness();
      await h.open(t);
      await t.sendKeyEvent(LogicalKeyboardKey.keyP);
      await t.pump();
      t.view.physicalSize = const Size(240, 135);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      h.engine.emit(
        (s) => s.copyWith(
          playing: false,
          error: const PlaybackError(PlaybackErrorCode.openFailed),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text("Couldn't open the file"), findsOneWidget);
      expect(_key('mini-window-close').hitTestable(), findsOneWidget);
      final opens = h.engine.calls.length;
      await t.tap(_key('player-error-retry'));
      // The window waits for a double click first.
      await t.pump(const Duration(milliseconds: 400));
      expect(h.engine.calls.length, greaterThan(opens));
      expect(_key('player-error-retry'), findsNothing);
      await _close(t);
    });
  });

  group('full screen', () {
    const enter = 'Utils.EnterNativeFullscreen';
    const leave = 'Utils.ExitNativeFullscreen';
    final skip = !(Platform.isWindows || Platform.isLinux || Platform.isMacOS);

    testWidgets('the app\'s own (F11, TV mode): F leaves it at once', (
      t,
    ) async {
      await setWindowFullscreen(true);
      final h = _Harness();
      await h.open(t);
      await t.sendKeyEvent(LogicalKeyboardKey.keyF);
      await t.pump();
      expect(window, [enter, leave]);
      await _close(t);
    }, skip: skip);

    testWidgets('the app\'s own: Esc leaves the film, not the full screen', (
      t,
    ) async {
      await setWindowFullscreen(true);
      final h = _Harness();
      await h.open(t);
      // There and back: it is still the app's.
      await t.sendKeyEvent(LogicalKeyboardKey.keyF);
      await t.sendKeyEvent(LogicalKeyboardKey.keyF);
      await t.pump();
      window.clear();
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(find.byType(PlayerScreen), findsNothing);
      expect(window, isEmpty);
    }, skip: skip);

    Future<void> press(WidgetTester t, LogicalKeyboardKey key) async {
      await t.sendKeyEvent(key);
      await t.pumpAndSettle();
    }

    testWidgets('BUG-290: a double click switches it anywhere on the picture, '
        'a double tap on a side seeks', (t) async {
      final h = _Harness();
      await h.open(t);
      final r = t.getRect(find.byKey(const ValueKey('osd-video')));
      final left = Offset(r.left + r.width * 0.1, r.center.dy);
      Future<void> twice(PointerDeviceKind kind) async {
        await t.tapAt(left, kind: kind);
        await t.pump(const Duration(milliseconds: 80));
        await t.tapAt(left, kind: kind);
        await t.pumpAndSettle();
      }

      h.engine.calls.clear();
      await twice(PointerDeviceKind.mouse);
      expect(window, [enter]);
      await twice(PointerDeviceKind.mouse);
      expect(window, [enter, leave]);
      expect(h.engine.calls.where((c) => c.startsWith('seek')), isEmpty);

      await twice(PointerDeviceKind.touch);
      expect(window, [enter, leave]);
      expect(h.engine.calls.where((c) => c.startsWith('seek')), isNotEmpty);
      await _close(t);
    }, skip: skip);

    testWidgets('the app takes over the player\'s own (TV mode turned on '
        'during the film)', (t) async {
      final h = _Harness();
      await h.open(t);
      await press(t, LogicalKeyboardKey.keyF);
      await setWindowFullscreen(true);
      window.clear();
      await press(t, LogicalKeyboardKey.escape);
      expect(find.byType(PlayerScreen), findsNothing);
      expect(window, isEmpty);
      expect(windowFullscreen.value, isTrue);
    }, skip: skip);

    testWidgets('the app left its own during the film: the next F is the '
        'player\'s', (t) async {
      await setWindowFullscreen(true);
      final h = _Harness();
      await h.open(t);
      await setWindowFullscreen(false);
      await press(t, LogicalKeyboardKey.keyF);
      await press(t, LogicalKeyboardKey.escape);
      expect(find.byType(PlayerScreen), findsOneWidget);
      expect(window, [enter, leave, enter, leave]);
      await _close(t);
      expect(windowFullscreen.value, isFalse);
    }, skip: skip);

    testWidgets('left with F and the film closed: the next film starts '
        'anew', (t) async {
      await setWindowFullscreen(true);
      await _Harness().open(t);
      await press(t, LogicalKeyboardKey.keyF);
      await _close(t);
      await _Harness().open(t);
      await press(t, LogicalKeyboardKey.keyF);
      await _close(t);
      expect(windowFullscreen.value, isFalse);
    }, skip: skip);

    group('the app\'s own and the mini window:', () {
      // The window calls of both channels, in order.
      setUp(() {
        messenger.setMockMethodCallHandler(_pip, (call) async {
          if (call.method == 'enter' || call.method == 'leave') {
            window.add('mini ${call.method}');
          }
          return true;
        });
      });

      for (final (name, key) in [
        ('P', LogicalKeyboardKey.keyP),
        ('F', LogicalKeyboardKey.keyF),
      ]) {
        testWidgets('P, $name brings it back', (t) async {
          await setWindowFullscreen(true);
          await _Harness().open(t);
          await press(t, LogicalKeyboardKey.keyP);
          expect(window, [enter, leave, 'mini enter']);
          expect(windowFullscreen.value, isFalse);
          await press(t, key);
          expect(window.skip(3), ['mini leave', enter]);
          expect(windowFullscreen.value, isTrue);
          // Still the app's.
          await press(t, LogicalKeyboardKey.escape);
          expect(find.byType(PlayerScreen), findsNothing);
          expect(windowFullscreen.value, isTrue);
        }, skip: skip);
      }

      testWidgets('closing the mini window brings it back', (t) async {
        await setWindowFullscreen(true);
        await _Harness().open(t);
        await press(t, LogicalKeyboardKey.keyP);
        await _close(t);
        expect(window.skip(3), ['mini leave', enter]);
        expect(windowFullscreen.value, isTrue);
      }, skip: skip);

      testWidgets('not when the app left it meanwhile', (t) async {
        await setWindowFullscreen(true);
        await _Harness().open(t);
        await press(t, LogicalKeyboardKey.keyP);
        await setWindowFullscreen(false);
        await press(t, LogicalKeyboardKey.keyP);
        expect(windowFullscreen.value, isFalse);
        await _close(t);
      }, skip: skip);
    });

    testWidgets('the player\'s own ends with Esc or with the player', (
      t,
    ) async {
      final h = _Harness();
      await h.open(t);
      await t.sendKeyEvent(LogicalKeyboardKey.keyF);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump();
      expect(window, [enter, leave]);
      expect(find.byType(PlayerScreen), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.keyF);
      await t.pump();
      await _close(t);
      expect(window, [enter, leave, enter, leave]);
    }, skip: skip);
  });
}

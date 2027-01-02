// SPDX-License-Identifier: MPL-2.0
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

/// A [SystemMediaSession] / [SystemPip] pair on mocked channels.
class _System {
  _System({
    bool window = false,
    bool edges = false,
    bool leavesFullscreen = false,
  }) : _window = window,
       _edges = edges,
       _leavesFullscreen = leavesFullscreen {
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('test/session'), (c) async {
      session.add(c);
      return null;
    });
    m.setMockMethodCallHandler(const MethodChannel('test/pip'), (c) async {
      pipCalls.add(c);
      return switch (c.method) {
        'isSupported' => true,
        'enter' => await onEnter(),
        'leave' => await onLeave(),
        _ => null,
      };
    });
  }

  final bool _window;
  final bool _edges;
  final bool _leavesFullscreen;

  /// What the native side answers to `enter`.
  FutureOr<bool?> Function() onEnter = () => true;

  /// When the native side answers to `leave`.
  FutureOr<void> Function() onLeave = () {};

  /// The native side of a Mac: the window went in or out of full screen.
  Future<void> windowFullscreen(bool on) => TestDefaultBinaryMessengerBinding
      .instance
      .defaultBinaryMessenger
      .handlePlatformMessage(
        'test/pip',
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('fullscreen', {'on': on}),
        ),
        (_) {},
      );
  final session = <MethodCall>[];
  final pipCalls = <MethodCall>[];
  Duration now = Duration.zero;

  late final media = SystemMediaSession(
    channel: const MethodChannel('test/session'),
    enabled: true,
    clock: () => now,
  );
  late final pip = SystemPip(
    channel: const MethodChannel('test/pip'),
    enabled: true,
    window: _window,
    edges: _edges,
    leavesFullscreen: _leavesFullscreen,
  );

  List<Map<Object?, Object?>> get updates => [
    for (final c in session)
      if (c.method == 'update') c.arguments as Map<Object?, Object?>,
  ];

  Map<Object?, Object?> get lastUpdate => updates.last;
}

MediaSessionInfo _info(
  String title, {
  bool playing = true,
  Duration position = Duration.zero,
}) => MediaSessionInfo(
  kind: MediaSessionKind.music,
  title: title,
  duration: const Duration(minutes: 3),
  position: position,
  playing: playing,
);

List<PlayRequest> _tracks(int n) => [
  for (var i = 0; i < n; i++)
    PlayRequest(
      uri: '/music/$i.flac',
      title: 'Track $i',
      artist: 'Artist',
      album: 'Album',
      artworkUri: '/music/cover.jpg',
      itemId: 't$i',
    ),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // The same calls on every computer the tests run on.
  setUp(() => debugRunnerFullscreen = false);
  tearDown(() => debugRunnerFullscreen = null);

  group('SystemMediaSession', () {
    test('the newest claim is shown; releasing it brings the older back', () {
      final s = _System();
      final music = s.media.claim((_, _) {});
      music.update(_info('Song'));
      expect(s.lastUpdate['title'], 'Song');
      final video = s.media.claim((_, _) {});
      video.update(_info('Movie'));
      expect(s.lastUpdate['title'], 'Movie');
      // Updates of a covered claim are kept, not shown.
      music.update(_info('Song 2'));
      expect(s.lastUpdate['title'], 'Movie');
      video.release();
      expect(s.lastUpdate['title'], 'Song 2');
      music.release();
      expect(s.session.last.method, 'clear');
    });

    test('BUG-663: the claim that plays again is shown and commanded', () {
      final s = _System();
      final got = <String>[];
      final book = s.media.claim((c, _) => got.add('book ${c.name}'));
      book.update(_info('Book'));
      book.update(_info('Book', playing: false));
      final song = s.media.claim((c, _) => got.add('song ${c.name}'));
      song.update(_info('Song'));
      // Its playhead or a pause does not take the place of what plays.
      book.update(
        _info('Book', playing: false, position: const Duration(minutes: 1)),
      );
      expect(s.lastUpdate['title'], 'Song');

      book.update(_info('Book'));
      song.update(_info('Song', playing: false));
      expect(s.lastUpdate['title'], 'Book');
      expect(s.lastUpdate['playing'], isTrue);
      s.media.togglePlay();
      expect(got, ['book pause']);

      // The last one that played stays, and a release gives way as before.
      book.update(_info('Book', playing: false));
      expect(s.lastUpdate['title'], 'Book');
      book.release();
      expect(s.lastUpdate['title'], 'Song');
    });

    test('DSN-078: the picture is a file, once it is there', () async {
      final s = _System();
      final asked = <String>[];
      final ready = <String, Completer<String?>>{};
      s.media.artworkFile = (uri) {
        asked.add(uri);
        return (ready[uri] = Completer()).future;
      };
      final film = s.media.claim((_, _) {});
      MediaSessionInfo info(String art, {bool playing = true}) =>
          MediaSessionInfo(
            kind: MediaSessionKind.video,
            title: 'Harbor Lights',
            artworkUri: art,
            playing: playing,
          );
      film.update(info('https://img.example/a.jpg'));
      expect(s.lastUpdate['artworkUri'], isNull);
      film.update(info('https://img.example/a.jpg', playing: false));
      expect(asked, hasLength(1));
      ready['https://img.example/a.jpg']!.complete('/cache/a.jpg');
      await pumpEventQueue();
      expect(s.lastUpdate['artworkUri'], '/cache/a.jpg');
      expect(s.lastUpdate['playing'], isFalse);

      // One that comes late does not stand under the next film.
      film.update(info('https://img.example/b.jpg'));
      film.update(info('/films/c.jpg'));
      expect(s.lastUpdate['artworkUri'], '/films/c.jpg');
      film.update(info('https://img.example/d.jpg'));
      ready['https://img.example/b.jpg']!.complete('/cache/b.jpg');
      await pumpEventQueue();
      expect(s.lastUpdate['artworkUri'], isNull);
      ready['https://img.example/d.jpg']!.completeError('offline');
      await pumpEventQueue();
      expect(s.lastUpdate['artworkUri'], isNull);
    });

    test('BUG-267: a covered film has no name, picture or id outside', () {
      final s = _System();
      String? name = 'App';
      s.media.coverVideo = () => name;
      final commands = <MediaSessionCommand>[];
      final film = s.media.claim((c, _) => commands.add(c));
      const info = MediaSessionInfo(
        kind: MediaSessionKind.video,
        id: '/films/Harbor Lights.mkv',
        title: 'Harbor Lights',
        subtitle: 'A show',
        album: 'Season 1',
        artworkUri: 'https://img.example/p.jpg',
        duration: Duration(minutes: 90),
        position: Duration(minutes: 5),
        playing: true,
        hasNext: true,
      );
      film.update(info);
      expect(s.lastUpdate, {
        ...info.toMap(),
        'id': 'App',
        'title': 'App',
        'subtitle': null,
        'album': null,
        'artworkUri': null,
      });
      // The app's own menu knows what plays, and the keys work.
      expect(s.media.active!.info!.title, 'Harbor Lights');
      s.media.dispatch(MediaSessionCommand.pause);
      expect(commands, [MediaSessionCommand.pause]);

      // The lock is taken off while it is paused: no tick comes then.
      name = null;
      s.media.coverChanged();
      expect(s.lastUpdate, info.toMap());
      name = 'App';
      s.media.coverChanged();
      expect(s.lastUpdate['title'], 'App');
      final sent = s.updates.length;
      s.media.coverChanged();
      expect(s.updates, hasLength(sent), reason: 'nothing changed');

      // Music keeps its names.
      s.media.claim((_, _) {}).update(_info('Song'));
      expect(s.lastUpdate['title'], 'Song');
    });

    test('BUG-267: an item may keep its name inside without a cover', () {
      final s = _System();
      final video = s.media.claim((_, _) {});
      video.update(
        const MediaSessionInfo(
          kind: MediaSessionKind.video,
          id: '/private/First steps.mp4',
          title: 'First steps',
          artworkUri: '/private/first.jpg',
          outsideName: 'App',
        ),
      );
      expect(s.lastUpdate['title'], 'App');
      expect(s.lastUpdate['id'], 'App');
      expect(s.lastUpdate['artworkUri'], isNull);
      expect(video.info!.title, 'First steps', reason: 'the app knows');
    });

    test('UI-081: changes tell of the state, not of the playhead', () async {
      final s = _System();
      var told = 0;
      s.media.changes.addListener(() => told++);
      final c = s.media.claim((_, _) {})..update(_info('Song'));
      await Future<void>.delayed(Duration.zero);
      expect(told, 1);
      c.update(_info('Song', position: const Duration(seconds: 1)));
      await Future<void>.delayed(Duration.zero);
      expect(told, 1);
      c.update(_info('Song', playing: false));
      await Future<void>.delayed(Duration.zero);
      expect(told, 2);
      c.release();
      await Future<void>.delayed(Duration.zero);
      expect(told, 3);
    });

    test('UI-081: a jump stays inside the song', () {
      final s = _System();
      expect(s.media.canSeek, isFalse);
      s.media.seekBy(forward: true); // nothing plays
      final to = <Duration?>[];
      final c = s.media.claim((_, position) => to.add(position));
      c.update(_info('Song', position: const Duration(seconds: 4)));
      s.media.seekBy(forward: true);
      s.media.seekBy(forward: false);
      c.update(_info('Song', position: const Duration(seconds: 175)));
      s.media.seekBy(forward: true);
      expect(to, const [
        Duration(seconds: 14),
        Duration.zero,
        Duration(minutes: 3),
      ]);
    });

    test('position ticks are sent only when the system would drift', () {
      final s = _System();
      final c = s.media.claim((_, _) {});
      c.update(_info('Song'));
      s.now = const Duration(seconds: 1);
      c.update(_info('Song', position: const Duration(seconds: 1)));
      expect(s.updates, hasLength(1), reason: 'extrapolated by the system');
      s.now = const Duration(seconds: 2);
      c.update(_info('Song', position: const Duration(seconds: 30))); // seek
      expect(s.updates, hasLength(2));
      expect(s.lastUpdate['positionMs'], 30000);
      c.update(
        _info('Song', playing: false, position: const Duration(seconds: 30)),
      );
      expect(s.updates, hasLength(3));
      expect(s.lastUpdate['playing'], false);
    });

    test('live streams are never seekable', () {
      const info = MediaSessionInfo(
        kind: MediaSessionKind.live,
        title: 'Stream',
        duration: Duration(hours: 1),
      );
      expect(info.toMap()['seekable'], false);
    });

    test('commands from the platform go to the shown claim', () async {
      final s = _System();
      final got = <String>[];
      s.media.claim((c, p) => got.add('a:${c.name}')).update(_info('A'));
      s.media
          .claim((c, p) => got.add('b:${c.name}:${p?.inSeconds}'))
          .update(_info('B'));
      final codec = const StandardMethodCodec();
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            'test/session',
            codec.encodeMethodCall(
              const MethodCall('command', {
                'action': 'seek',
                'positionMs': 42000,
              }),
            ),
            (_) {},
          );
      expect(got, ['b:seek:42']);
    });
  });

  group('music in the session', () {
    test('appears once it plays, follows the queue, goes on stop', () async {
      final s = _System();
      final engine = FakePlayerEngine(
        loadedDuration: const Duration(minutes: 3),
      );
      final music = MusicPlayerController(
        engineFactory: ({bool video = true}) => engine,
        mediaSession: s.media,
      );
      await music.play(_tracks(3), index: 1);
      final u = s.lastUpdate;
      expect(u['title'], 'Track 1');
      expect(u['subtitle'], 'Artist');
      expect(u['artworkUri'], '/music/cover.jpg');
      expect(u['hasNext'], true);
      expect(u['hasPrevious'], true);
      expect(u['playing'], true);

      s.media.dispatch(MediaSessionCommand.pause);
      expect(engine.calls.last, 'pause');
      s.media.dispatch(MediaSessionCommand.next);
      await Future<void>.delayed(Duration.zero);
      expect(engine.calls, contains('jump:2'));
      s.media.dispatch(MediaSessionCommand.duck);
      await Future<void>.delayed(Duration.zero);
      expect(engine.calls.last, 'volume:20.0');
      s.media.dispatch(MediaSessionCommand.unduck);
      await Future<void>.delayed(Duration.zero);
      expect(engine.calls.last, 'volume:100.0');

      await music.stop();
      expect(s.session.last.method, 'clear');
      music.dispose();
    });

    test('BUG-663: a book started again takes the session back', () async {
      final s = _System();
      final book = BookPlayerController(
        engineFactory: ({bool video = false}) =>
            FakePlayerEngine(loadedDuration: const Duration(minutes: 40)),
        mediaSession: s.media,
      );
      final music = MusicPlayerController(
        engineFactory: ({bool video = true}) =>
            FakePlayerEngine(loadedDuration: const Duration(minutes: 3)),
        mediaSession: s.media,
      );
      addTearDown(book.dispose);
      addTearDown(music.dispose);
      await book.open(
        const AudiobookRequest(
          key: 'b',
          title: 'Book',
          parts: [BookPart(uri: '/b.m4b', durationMs: 40 * 60 * 1000)],
        ),
      );
      book.pause();
      await music.play(_tracks(1));
      expect(s.lastUpdate['title'], 'Track 0');

      music.pause();
      book.play();
      expect(s.lastUpdate['title'], 'Book');
      // The button of the headphones pauses the book, not starts the song.
      s.media.togglePlay();
      expect(book.playing, isFalse);
      expect(music.playing, isFalse);

      music.resume();
      expect(s.lastUpdate['title'], 'Track 0');
    });

    test('stop leaves the session but keeps the queue', () async {
      final s = _System();
      final engine = FakePlayerEngine(
        loadedDuration: const Duration(minutes: 3),
      );
      final music = MusicPlayerController(
        engineFactory: ({bool video = true}) => engine,
        mediaSession: s.media,
      );
      await music.play(_tracks(3), index: 1);
      expect(s.session.last.method, 'update');

      // The notification dismissed (Media3 sends stop).
      s.media.dispatch(MediaSessionCommand.stop);
      await Future<void>.delayed(Duration.zero);
      expect(engine.calls.last, 'pause');
      expect(s.session.last.method, 'clear');
      expect(s.media.active, isNull);
      expect(music.hasQueue, true);
      expect(music.current?.title, 'Track 1');

      final sent = s.session.length;
      music.resume();
      await Future<void>.delayed(Duration.zero);
      expect(s.session.length, greaterThan(sent));
      expect(s.lastUpdate['title'], 'Track 1');
      expect(s.lastUpdate['playing'], true);
      music.dispose();
    });

    test('a restored queue stays out until it plays', () async {
      final s = _System();
      final music = MusicPlayerController(
        engineFactory: ({bool video = true}) => FakePlayerEngine(),
        mediaSession: s.media,
      );
      final other = MusicPlayerController(
        engineFactory: ({bool video = true}) => FakePlayerEngine(),
        mediaSession: SystemMediaSession(enabled: false),
      );
      await other.play(_tracks(2));
      await music.restore(other.snapshot());
      expect(s.updates, isEmpty);
      // The button of a gamepad, Play in the menu bar of a Mac (BUG-287).
      s.media.togglePlay();
      await Future<void>.delayed(Duration.zero);
      expect(s.updates, isNotEmpty);
      expect(s.lastUpdate['playing'], true);
      s.media.togglePlay();
      await Future<void>.delayed(Duration.zero);
      expect(music.playing, isFalse);
      music.dispose();
      s.media.togglePlay(); // nobody to play: nothing happens
      other.dispose();
    });
  });

  group('video player', () {
    Future<(_System, FakePlayerEngine)> open(
      WidgetTester t, {
      Widget Function(BuildContext)? liveBar,
      bool pauseInBackground = false,
      bool window = false,
      bool edges = false,
      bool mac = false,
      bool alreadyFullscreen = false,
      bool pushed = false,
      Future<UpNextItem?> Function()? loadNext,
    }) async {
      final s = _System(
        window: window || mac,
        edges: edges,
        leavesFullscreen: mac,
      );
      noteWindowFullscreen(alreadyFullscreen);
      addTearDown(() => noteWindowFullscreen(false));
      final engine = FakePlayerEngine(
        loadedDuration: const Duration(minutes: 30),
      );
      final player = PlayerScreen(
        request: const PlayRequest(
          uri: '/media/movie.mkv',
          title: 'Big Buck Bunny',
          artworkUri: '/media/poster.jpg',
        ),
        onProgress: (_, _) {},
        engineFactory: ({bool video = true}) => engine,
        mediaSession: s.media,
        pip: s.pip,
        liveBar: liveBar,
        loadNext: loadNext,
        pauseInBackground: pauseInBackground,
      );
      await t.pumpWidget(MaterialApp(home: pushed ? const SizedBox() : player));
      if (pushed) {
        final nav = t.state<NavigatorState>(find.byType(Navigator));
        unawaited(nav.push(MaterialPageRoute<void>(builder: (_) => player)));
        await t.pumpAndSettle();
      }
      await t.pump();
      engine.emit((v) => v.copyWith(videoWidth: 1920, videoHeight: 800));
      await t.pump();
      return (s, engine);
    }

    testWidgets('claims the session and enables auto-PiP while playing', (
      t,
    ) async {
      final (s, engine) = await open(t);
      expect(s.lastUpdate['kind'], 'video');
      expect(s.lastUpdate['title'], 'Big Buck Bunny');
      expect(s.lastUpdate['seekable'], true);
      final configure = s.pipCalls.lastWhere((c) => c.method == 'configure');
      expect(configure.arguments, {
        'autoEnter': true,
        'width': 1920,
        'height': 800,
      });
      engine.emit((v) => v.copyWith(playing: false));
      await t.pump();
      expect(
        s.pipCalls.lastWhere((c) => c.method == 'configure').arguments,
        containsPair('autoEnter', false),
      );

      s.media.dispatch(MediaSessionCommand.play);
      expect(engine.calls.last, 'play');
      s.media.dispatch(MediaSessionCommand.seek, const Duration(minutes: 2));
      expect(engine.calls.last, 'seek:120000');

      await t.pumpWidget(const SizedBox());
      expect(s.session.last.method, 'clear');
      expect(
        s.pipCalls.lastWhere((c) => c.method == 'configure').arguments,
        containsPair('autoEnter', false),
      );
    });

    testWidgets('BUG-729: «previous» comes with «next», never alone', (
      t,
    ) async {
      final (film, _) = await open(t);
      expect(film.lastUpdate['hasNext'], false);
      expect(film.lastUpdate['hasPrevious'], false);
      await t.pumpWidget(const SizedBox());

      final (episode, engine) = await open(
        t,
        loadNext: () async => UpNextItem(
          request: const PlayRequest(uri: '/media/e2.mkv', title: 'Episode 2'),
          onProgress: (_, _) {},
        ),
      );
      expect(episode.lastUpdate['hasNext'], true);
      expect(episode.lastUpdate['hasPrevious'], true);
      episode.media.dispatch(MediaSessionCommand.previous);
      expect(engine.calls.last, 'seek:0');
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('UI-081: the menu bar jumps, opens the tracks and sets the '
        'volume', (t) async {
      final (s, engine) = await open(t);
      expect(s.media.canSeek, isTrue);
      s.media.seekBy(forward: true);
      expect(engine.calls.last, 'seek:10000');

      final controls = s.media.active!.controls!;
      final state = t.state<PlayerScreenState>(find.byType(PlayerScreen));
      controls.openSubtitles!();
      await t.pump();
      expect(state.osd.panel, OsdPanel.subtitles);
      controls.openAudio!();
      await t.pump();
      expect(state.osd.panel, OsdPanel.audio);
      controls.openAudio!();
      await t.pump();
      expect(state.osd.panel, OsdPanel.none);

      final volume = engine.state.value.volume;
      controls.changeVolume!(-5);
      await t.pump();
      expect(engine.state.value.volume, volume - 5);
      controls.toggleMute!();
      await t.pump();
      expect(engine.state.value.volume, 0);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 5));
    });

    testWidgets('UI-081: ⌘ and a key is the menu bar\'s', (t) async {
      final (_, engine) = await open(t);
      final before = engine.calls.length;
      await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      for (final key in [
        LogicalKeyboardKey.keyK,
        LogicalKeyboardKey.keyL,
        LogicalKeyboardKey.keyM,
      ]) {
        await t.sendKeyEvent(key);
      }
      await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await t.pump();
      expect(engine.calls, hasLength(before));
      await t.sendKeyEvent(LogicalKeyboardKey.keyL);
      expect(engine.calls.last, 'seek:10000');
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 5));
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('PiP shows only the picture; closing it pauses', (t) async {
      final (s, engine) = await open(t);
      // The OSD button (PiP is supported on this "device").
      expect(find.byKey(const ValueKey('osd-pip')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('osd-pip')));
      await t.pump();
      expect(s.pipCalls.last.method, 'enter');

      s.pip.onChanged(inPip: true);
      await t.pump();
      expect(find.byKey(const ValueKey('osd')), findsNothing);
      expect(find.byKey(const ValueKey('osd-video')), findsOneWidget);

      s.pip.onChanged(inPip: false);
      await t.pump();
      expect(find.byKey(const ValueKey('osd')), findsOneWidget);
      expect(engine.calls.last, isNot('pause'));

      s.pip.onChanged(inPip: true);
      s.pip.onChanged(inPip: false, dismissed: true);
      await t.pump();
      expect(engine.calls.last, 'pause');
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('PLAY-DSK-005: a computer\'s mini window', (t) async {
      final (s, engine) = await open(t, window: true);
      List<String> calls() => [for (final c in s.pipCalls) c.method];
      Finder key(String k) => find.byKey(ValueKey(k));
      await t.tap(key('osd-pip'));
      await t.pump();
      final enter = s.pipCalls.last;
      expect(enter.method, 'enter');
      expect(enter.arguments, {'width': 1920, 'height': 800});
      expect(calls(), isNot(contains('configure')), reason: 'a phone thing');
      expect(key('osd'), findsNothing);
      expect(key('mini-window'), findsOneWidget);
      // The picture moves the window, the buttons do their work.
      await t.drag(key('mini-window'), const Offset(60, 40));
      expect(calls().last, 'drag');
      expect(engine.state.value.playing, isTrue);
      await t.tap(key('mini-window-play'));
      await t.pump(const Duration(milliseconds: 400));
      expect(engine.state.value.playing, isFalse);
      // Esc goes back to the large window, not out of the film.
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump();
      expect(calls().last, 'leave');
      expect(key('osd'), findsOneWidget);
      expect(find.byType(PlayerScreen), findsOneWidget);
      // P both ways.
      await t.sendKeyEvent(LogicalKeyboardKey.keyP);
      await t.pump();
      expect(key('mini-window'), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.keyP);
      await t.pump();
      expect(key('mini-window'), findsNothing);
      // A closed player leaves no small window behind.
      await t.sendKeyEvent(LogicalKeyboardKey.keyP);
      await t.pump();
      await t.pumpWidget(const SizedBox());
      expect(calls().last, 'leave');
    });

    group('BUG-237: a Mac', () {
      Finder key(String k) => find.byKey(ValueKey(k));

      /// The player's own requests for full screen (media_kit).
      List<String> fullscreenCalls(WidgetTester t) {
        const channel = MethodChannel('com.alexmercerind/media_kit_video');
        final calls = <String>[];
        final m = t.binding.defaultBinaryMessenger;
        m.setMockMethodCallHandler(channel, (c) async {
          if (c.method.endsWith('NativeFullscreen')) calls.add(c.method);
          return null;
        });
        addTearDown(() => m.setMockMethodCallHandler(channel, null));
        return calls;
      }

      const enterFull = 'Utils.EnterNativeFullscreen';
      const exitFull = 'Utils.ExitNativeFullscreen';

      testWidgets('the mini window from the green button\'s full screen', (
        t,
      ) async {
        final asked = fullscreenCalls(t);
        final (s, _) = await open(t, mac: true);
        await s.windowFullscreen(true);
        await t.pump();
        // The native side leaves full screen, tells so, and then answers.
        s.onEnter = () async {
          await s.windowFullscreen(false);
          return true;
        };
        await t.tap(key('osd-pip'));
        await t.pump();
        expect(key('mini-window'), findsOneWidget);
        expect(asked, isEmpty, reason: 'two toggles would undo each other');
        // The same window again: full screen.
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await t.pump();
        expect(s.pipCalls.last.method, 'leave');
        expect(asked, [enterFull]);
        await s.windowFullscreen(true);
        // Closing the film leaves the green button's full screen alone.
        await t.pumpWidget(const SizedBox());
        expect(asked, [enterFull]);
      });

      testWidgets('F knows what the window is', (t) async {
        final asked = fullscreenCalls(t);
        final (s, _) = await open(t, mac: true, alreadyFullscreen: true);
        await t.sendKeyEvent(LogicalKeyboardKey.keyF);
        await t.pump();
        expect(asked, [exitFull]);
        await s.windowFullscreen(false);
        // The player's full screen, taken back by the green button.
        await t.sendKeyEvent(LogicalKeyboardKey.keyF);
        await s.windowFullscreen(true);
        await s.windowFullscreen(false);
        await t.sendKeyEvent(LogicalKeyboardKey.keyF);
        await t.pump();
        expect(asked, [exitFull, enterFull, enterFull]);
        await t.pumpWidget(const SizedBox());
        expect(asked.last, exitFull, reason: 'its own is taken back');
      });

      testWidgets('a film closed in the mini window of a full screen app', (
        t,
      ) async {
        final asked = fullscreenCalls(t);
        final (s, _) = await open(t, mac: true, alreadyFullscreen: true);
        s.onEnter = () async {
          await s.windowFullscreen(false);
          return true;
        };
        await t.tap(key('osd-pip'));
        await t.pump();
        await t.pumpWidget(const SizedBox());
        await t.pump();
        expect(s.pipCalls.map((c) => c.method), contains('leave'));
        expect(asked, [enterFull]);
      });

      testWidgets('a film closed while the window still moves', (t) async {
        final asked = fullscreenCalls(t);
        // The player's own full screen, then the TV mode's.
        for (final own in [true, false]) {
          final (s, _) = await open(t, mac: true, alreadyFullscreen: !own);
          if (own) await t.sendKeyEvent(LogicalKeyboardKey.keyF);
          await t.pump();
          asked.clear();
          final answer = Completer<bool>();
          final still = Completer<void>();
          s.onEnter = () => answer.future;
          s.onLeave = () => still.future;
          await t.tap(key('osd-pip'));
          await t.pump();
          await t.pumpWidget(const SizedBox());
          answer.complete(false);
          await t.pump();
          expect(s.pipCalls.last.method, 'leave');
          expect(asked, isEmpty, reason: 'macOS ignores it in an animation');
          // The way into full screen ends in it, the way out does not.
          await s.windowFullscreen(own);
          still.complete();
          await t.pump();
          expect(asked, [own ? exitFull : enterFull]);
        }
      });
    });

    testWidgets('BUG-237: closed on the way out of full screen', (t) async {
      // Windows and Linux: the player asks for the way out itself.
      const channel = MethodChannel('com.alexmercerind/media_kit_video');
      final out = Completer<void>();
      final m = t.binding.defaultBinaryMessenger;
      m.setMockMethodCallHandler(
        channel,
        (c) async =>
            c.method == 'Utils.ExitNativeFullscreen' ? await out.future : null,
      );
      addTearDown(() => m.setMockMethodCallHandler(channel, null));
      final (s, _) = await open(t, window: true);
      await t.sendKeyEvent(LogicalKeyboardKey.keyF);
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.keyP);
      await t.pump();
      await t.pumpWidget(const SizedBox());
      out.complete();
      await t.pump();
      expect(s.pipCalls.map((c) => c.method), isNot(contains('enter')));
      expect(s.pip.active.value, isFalse);
    });

    testWidgets('BUG-237: the button says that it did not work', (t) async {
      final (s, _) = await open(t, window: true);
      Finder key(String k) => find.byKey(ValueKey(k));
      s.onEnter = () => false;
      await t.tap(key('osd-pip'));
      await t.pump();
      expect(find.text('Picture in picture did not open'), findsOneWidget);
      expect(key('mini-window'), findsNothing);
      await t.pump(const Duration(seconds: 4));
      expect(key('osd-feedback'), findsNothing);

      // No answer at all: it is not waited for for ever, one press asks once,
      // and a late window is called off.
      final never = Completer<bool>();
      s.onEnter = () => never.future;
      s.pipCalls.clear();
      await t.sendKeyEvent(LogicalKeyboardKey.keyP);
      await t.sendKeyEvent(LogicalKeyboardKey.keyP);
      await t.pump(SystemPip.enterTimeout);
      await t.pump();
      expect(find.text('Picture in picture did not open'), findsOneWidget);
      expect([for (final c in s.pipCalls) c.method], ['enter', 'leave']);
      never.complete(true);
      await t.pump();
      expect(s.pip.active.value, isFalse);

      // And it works again.
      s.onEnter = () => true;
      await t.sendKeyEvent(LogicalKeyboardKey.keyP);
      await t.pump();
      expect(key('mini-window'), findsOneWidget);
      await t.pump(const Duration(seconds: 4));
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('BUG-237: a player closed meanwhile calls the window off', (
      t,
    ) async {
      final (s, _) = await open(t, window: true);
      final answer = Completer<bool>();
      s.onEnter = () => answer.future;
      await t.tap(find.byKey(const ValueKey('osd-pip')));
      await t.pump();
      await t.pumpWidget(const SizedBox());
      expect(s.pipCalls.last.method, 'leave');
      answer.complete(true);
      await t.pump();
      expect(s.pip.active.value, isFalse);
      await t.pump(SystemPip.enterTimeout);
    });

    testWidgets('BUG-307: Esc calls off a mini window on its way', (t) async {
      for (final twice in [false, true]) {
        final (s, _) = await open(t, window: true, pushed: true);
        final answer = Completer<bool>();
        s.onEnter = () => answer.future;
        await t.sendKeyEvent(LogicalKeyboardKey.keyP);
        await t.pump();
        // The runner answers `enter` first, `leave` after the animation.
        final still = Completer<void>();
        s.onLeave = () => still.future;
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        answer.complete(false);
        await t.pump();
        expect(s.pipCalls.last.method, 'leave');
        expect(find.text('Picture in picture did not open'), findsNothing);
        if (twice) await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await t.pump();
        still.complete();
        await t.pumpAndSettle();
        expect(find.byType(PlayerScreen), twice ? findsNothing : findsOne);
        expect(s.pip.active.value, isFalse);
        await t.pumpWidget(const SizedBox());
      }
    });

    testWidgets('PLAY-DSK-005: its edges size a frameless mini window', (
      t,
    ) async {
      Finder key(String k) => find.byKey(ValueKey(k));
      // Windows and macOS keep the system's edges.
      var (s, _) = await open(t, window: true);
      await t.tap(key('osd-pip'));
      await t.pump();
      expect(key('mini-window-edge-bottomRight'), findsNothing);
      await t.pumpWidget(const SizedBox());

      (s, _) = await open(t, window: true, edges: true);
      await t.tap(key('osd-pip'));
      await t.pump();
      expect(
        find.byWidgetPredicate(
          (w) =>
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value.startsWith(
                'mini-window-edge-',
              ),
        ),
        findsNWidgets(MiniWindowEdge.values.length),
      );
      await t.drag(key('mini-window-edge-bottomRight'), const Offset(30, 20));
      expect(s.pipCalls.last.method, 'resize');
      expect(s.pipCalls.last.arguments, {'edge': 7});
      await t.drag(key('mini-window-edge-left'), const Offset(-30, 0));
      expect(s.pipCalls.last.arguments, {'edge': 3});
      // The picture still moves it.
      await t.drag(key('mini-window'), const Offset(60, 40));
      expect(s.pipCalls.last.method, 'drag');
      await t.pump(const Duration(milliseconds: 400));
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('J, K and L: back, pause, forward', (t) async {
      final (_, engine) = await open(t);
      engine.emit((v) => v.copyWith(position: const Duration(minutes: 5)));
      await t.sendKeyEvent(LogicalKeyboardKey.keyL);
      await t.sendKeyEvent(LogicalKeyboardKey.keyK);
      await t.pump();
      expect(engine.state.value.playing, isFalse);
      expect(
        engine.state.value.position,
        const Duration(minutes: 5, seconds: 10),
      );
      await t.sendKeyEvent(LogicalKeyboardKey.keyJ);
      await t.pump();
      expect(engine.state.value.position, const Duration(minutes: 5));
      await t.pump(const Duration(seconds: 5));
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('the other monitors are dark only when asked', (t) async {
      final s = _System(window: true);
      await s.pip.fullscreen(true);
      expect(s.pipCalls, isEmpty);
      s.pip.dimOthers.value = true;
      await s.pip.fullscreen(true);
      await s.pip.fullscreen(true);
      await s.pip.fullscreen(false);
      expect(
        [for (final c in s.pipCalls) '${c.method} ${c.arguments}'],
        ['dim {on: true}', 'dim {on: false}'],
      );
    });

    testWidgets('pauses in the background without a PiP window', (t) async {
      final (_, engine) = await open(t, pauseInBackground: true);
      expect(engine.state.value.playing, true);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await t.pump();
      expect(engine.calls.last, isNot('pause'));
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await t.pump();
      expect(engine.calls.where((c) => c == 'pause'), hasLength(1));
      expect(engine.state.value.playing, false);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump();
      // It stays paused: the user resumes it.
      expect(engine.calls.last, 'pause');
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('keeps playing in a PiP window', (t) async {
      final (s, engine) = await open(t, pauseInBackground: true);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      s.pip.onChanged(inPip: true);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await t.pump();
      expect(engine.calls, isNot(contains('pause')));
      expect(engine.state.value.playing, true);
      s.pip.onChanged(inPip: false);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('a live stream is not seekable in the session', (t) async {
      final (s, engine) = await open(t, liveBar: (_) => const SizedBox());
      expect(s.lastUpdate['kind'], 'live');
      expect(s.lastUpdate['seekable'], false);
      s.media.dispatch(MediaSessionCommand.duck);
      expect(engine.calls.last, 'volume:20.0');
      s.media.dispatch(MediaSessionCommand.unduck);
      expect(engine.calls.last, 'volume:100.0');
      await t.pumpWidget(const SizedBox());
    });
  });
}

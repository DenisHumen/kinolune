// SPDX-License-Identifier: MPL-2.0
//
// UI-079: files opened from outside the app. A file of the library plays as
// its title from the saved position, any other one as it is; several play one
// after another; subtitles go to their film; App Lock keeps them until the
// PIN; «Open Recent» exists only while nothing of the profile is private.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/integration/player.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/app_links.dart';
import 'package:kinolune/platform/open_recent.dart';
import 'package:kinolune/profiles/profile_controller.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

const _first = LibraryItem(
  id: 'm1',
  kind: ItemKind.movie,
  title: 'First Film',
  filePath: '/media/Films/First.mkv',
  durationMs: 6000000,
);
const _track = LibraryItem(
  id: 't1',
  kind: ItemKind.track,
  title: 'Known Song',
  artist: 'Somebody',
  filePath: '/media/Music/song.flac',
);

class _App {
  _App(this.services, this.library, this.films);

  final AppServices services;
  final FakeLibrary library;

  /// The engines of the video players, oldest first.
  final List<FakePlayerEngine> films;
}

Future<_App> _start(
  WidgetTester t, {
  List<LibraryItem> items = const [_first, _track],
  Map<String, List<MediaVersion>> versions = const {},
  FakeProfiles? profiles,
}) async {
  setSurface(t, const Size(1280, 800));
  final films = <FakePlayerEngine>[];
  final library = FakeLibrary.items(
    items,
    versions: versions,
    progress: [
      Progress(
        itemId: 'm1',
        positionMs: 1000000,
        durationMs: 6000000,
        updatedAt: DateTime(2026),
      ),
    ],
  );
  final preferences = MemoryPreferences();
  preferences.values[Preferences.profilesPickerOnStart] = 'false';
  preferences.values[Preferences.onboardingDone] = 'true';
  final services = await demoServices(
    library: library,
    profiles: profiles,
    preferences: preferences,
    engineFactory: ({bool video = true}) {
      final engine = FakePlayerEngine(
        loadedDuration: const Duration(minutes: 100),
      );
      if (video) films.add(engine);
      return engine;
    },
  );
  await t.pumpWidget(testApp(services));
  await settle(t);
  return _App(services, library, films);
}

Future<void> _open(WidgetTester t, List<String> paths) async {
  for (final link in AppLink.fromArguments(paths)) {
    AppLinkQueue.instance.add(link);
  }
  await settle(t, 20);
}

PlayerScreenState _player(WidgetTester t) =>
    t.state<PlayerScreenState>(find.byType(PlayerScreen));

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

void main() {
  // On Windows the player asks which formats go to the receiver untouched,
  // and in a test nobody answers.
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel(AudioPassthrough.channelName),
          (_) async => '',
        );
  });
  tearDown(() {
    AppLinkQueue.instance.reset();
    LaunchLinks.reset();
  });

  testWidgets('a file of the library opens as its title and goes on', (
    t,
  ) async {
    final app = await _start(t);
    await _open(t, ['/media/Films/First.mkv']);
    expect(_player(t).request.title, 'First Film');
    expect(_player(t).request.startPositionMs, 1000000);
    app.films.last.emit(
      (s) => s.copyWith(position: const Duration(minutes: 30)),
    );
    await _close(t);
    expect((await app.library.progress('m1'))!.positionMs, 1800000);
  });

  testWidgets('the version the user chose plays, without a question', (
    t,
  ) async {
    await _start(
      t,
      items: const [
        LibraryItem(
          id: 'm1',
          kind: ItemKind.movie,
          title: 'First Film',
          filePath: '/media/Films/First.mkv',
          versionCount: 2,
        ),
      ],
      versions: const {
        'm1': [
          MediaVersion(
            id: 'v1',
            label: '1080p',
            filePath: '/media/Films/First.mkv',
            sizeBytes: 1,
            isDefault: true,
          ),
          MediaVersion(
            id: 'v2',
            label: '4K',
            filePath: '/media/Films/First.2160p.mkv',
            sizeBytes: 2,
          ),
        ],
      },
    );
    await _open(t, ['/media/Films/First.mkv']);
    expect(_player(t).request.uri, '/media/Films/First.mkv');
    await _close(t);
  });

  testWidgets('any other file plays as it is and leaves no trace', (t) async {
    final app = await _start(t);
    await _open(t, ['/elsewhere/holiday.mkv']);
    expect(_player(t).request.uri, '/elsewhere/holiday.mkv');
    expect(_player(t).request.title, 'holiday.mkv');
    expect(await app.library.item('/elsewhere/holiday.mkv'), isNull);
    expect((await app.library.movies().first).map((i) => i.id), ['m1']);
    await _close(t);
  });

  testWidgets('several files play one after another, by name', (t) async {
    final app = await _start(t);
    await _open(t, [
      '/media/Films/First.mkv',
      '/elsewhere/Clip 10.mkv',
      '/elsewhere/Clip 2.mkv',
    ]);
    expect(find.byType(PlayerScreen), findsOneWidget);
    expect(_player(t).request.title, 'Clip 2.mkv');

    Future<void> next() async {
      app.films.last.finish();
      await settle(t, 3);
      await t.tap(find.byKey(const ValueKey('up-next-play')));
      await settle(t, 4);
    }

    await next();
    expect(_player(t).request.title, 'Clip 10.mkv');
    expect(app.services.handoff.playingItemId, isNull);
    await next();
    expect(_player(t).request.title, 'First Film');
    expect(_player(t).request.startPositionMs, 1000000);
    // The other devices hear about the title only.
    expect(app.services.handoff.playingItemId, 'm1');
    // BUG-272: and can control it.
    expect(app.services.handoff.engine, same(app.films.single));
    Navigator.of(t.element(find.byType(PlayerScreen))).pop();
    await settle(t);
    expect(app.services.handoff.playingItemId, isNull);
    await _close(t);
  });

  testWidgets('a title after a file outside the library has its engine again '
      '(BUG-272)', (t) async {
    final app = await _start(
      t,
      items: const [
        _first,
        LibraryItem(
          id: 'm2',
          kind: ItemKind.movie,
          title: 'Third Film',
          filePath: '/media/Films/Third.mkv',
          durationMs: 6000000,
        ),
      ],
    );
    final handoff = app.services.handoff;
    await _open(t, [
      '/media/Films/First.mkv',
      '/elsewhere/Second.mkv',
      '/media/Films/Third.mkv',
    ]);
    expect(handoff.playingItemId, 'm1');
    expect(handoff.engine, same(app.films.single));

    Future<void> next(String title) async {
      app.films.last.finish();
      await settle(t, 3);
      await t.tap(find.byKey(const ValueKey('up-next-play')));
      await settle(t, 4);
      expect(_player(t).request.title, title);
    }

    await next('Second.mkv');
    expect(handoff.playingItemId, isNull);
    expect(handoff.engine, isNull);
    await next('Third Film');
    expect(handoff.playingItemId, 'm2');
    expect(handoff.engine, same(app.films.single));
    // The player that began the first session ends the last one.
    await _close(t);
    expect(handoff.playingItemId, isNull);
    expect(handoff.engine, isNull);
  });

  testWidgets('a new file replaces the film that plays', (t) async {
    await _start(t);
    await _open(t, ['/media/Films/First.mkv']);
    await t.pump(const Duration(seconds: 1));
    await _open(t, ['/elsewhere/holiday.mkv']);
    await t.pump(const Duration(seconds: 1));
    await settle(t);
    expect(find.byType(PlayerScreen), findsOneWidget);
    expect(_player(t).request.title, 'holiday.mkv');
    await _close(t);
  });

  testWidgets('a second file at once leaves one player, not two', (t) async {
    final app = await _start(t);
    AppLinkQueue.instance.add(const FileLink('/elsewhere/one.mkv'));
    final players = find.byType(PlayerScreen, skipOffstage: false);
    for (var i = 0; i < 50 && players.evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 5));
    }
    // The first player has only just been built.
    expect(players, findsOneWidget);
    await _open(t, ['/media/Films/First.mkv']);
    expect(players, findsOneWidget);
    expect(_player(t).request.title, 'First Film');
    expect(app.films.where((e) => !e.disposed), hasLength(1));
    await _close(t);
  });

  testWidgets('the same film opened twice at once opens', (t) async {
    final app = await _start(t);
    AppLinkQueue.instance
      ..add(const FileLink('/media/Films/First.mkv'))
      ..add(const FileLink('/media/Films/First.mkv'));
    await settle(t, 20);
    expect(find.byType(PlayerScreen), findsOneWidget);
    expect(_player(t).request.title, 'First Film');
    expect(app.films.where((e) => !e.disposed), hasLength(1));
    await _close(t);
  });

  testWidgets('music a film paused is offered after the file in its place', (
    t,
  ) async {
    final app = await _start(t);
    final music = app.services.music;
    final offer = find.byKey(
      const ValueKey('music-resume-offer'),
      skipOffstage: false,
    );
    await music.play([const PlayRequest(uri: '/song.flac', title: 'Song')]);
    await _open(t, ['/media/Films/First.mkv']);
    expect(music.playing, isFalse);
    await t.pump(const Duration(seconds: 1));
    await _open(t, ['/elsewhere/holiday.mkv']);
    await t.pump(const Duration(seconds: 1));
    await settle(t);
    expect(_player(t).request.title, 'holiday.mkv');
    expect(offer, findsNothing);
    _player(t).exit();
    await settle(t, 20);
    expect(find.byType(PlayerScreen), findsNothing);
    expect(offer, findsOneWidget);
    await t.tap(find.byKey(const ValueKey('music-resume')));
    await settle(t, 4);
    expect(music.playing, isTrue);
    music.pause();
    await _close(t);
  });

  testWidgets('subtitles opened with a film are shown over it', (t) async {
    await _start(t);
    await _open(t, ['/elsewhere/other.name.srt', '/elsewhere/holiday.mkv']);
    expect(_player(t).request.uri, '/elsewhere/holiday.mkv');
    expect(_player(t).request.subtitleUri, '/elsewhere/other.name.srt');
    // The player still looks beside the film itself.
    expect(_player(t).request.subtitles, isNull);
    await _close(t);
  });

  testWidgets('subtitles alone open the film beside them', (t) async {
    final dir = Directory.systemTemp.createTempSync('open-files');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/holiday.mkv').writeAsBytesSync([0]);
    File('${dir.path}/holiday.en.srt').writeAsBytesSync([0]);
    await _start(t);
    await _open(t, ['${dir.path}/holiday.en.srt']);
    expect(_player(t).request.title, 'holiday.mkv');
    expect(_player(t).request.subtitleUri, '${dir.path}/holiday.en.srt');
    await _close(t);
  });

  testWidgets('subtitles without a film say so in one line', (t) async {
    await _start(t);
    await _open(t, ['/elsewhere/lonely.srt']);
    expect(find.byType(PlayerScreen), findsNothing);
    final en = lookupAppLocalizations(const Locale('en'));
    expect(find.text(en.openFilesNoVideo), findsOneWidget);
    await _close(t);
  });

  testWidgets('music goes to the music player, known tracks with their names', (
    t,
  ) async {
    final app = await _start(t);
    await _open(t, ['/media/Music/song.flac', '/elsewhere/a.mp3']);
    expect(find.byType(PlayerScreen), findsNothing);
    final queue = app.services.music.queue.items;
    expect(queue.map((r) => r.title), ['a.mp3', 'Known Song']);
    expect(queue.last.itemId, 't1');
    await _close(t);
  });

  testWidgets('with App Lock the file waits for the PIN', (t) async {
    final app = await _start(t, profiles: FakeProfiles.demo());
    final profiles = app.services.profileControl;
    await profiles.setAppLock(true);
    profiles.onBackground();
    await settle(t);
    expect(profiles.locked, isTrue);
    await _open(t, ['/elsewhere/holiday.mkv']);
    expect(find.byType(PlayerScreen), findsNothing);
    expect(await profiles.unlockApp('1234'), PinCheck.ok);
    await settle(t, 20);
    expect(_player(t).request.title, 'holiday.mkv');
    await _close(t);
  });

  group('OpenRecent', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('app.kinolune/open-files');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      calls.clear();
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return switch (call.method) {
          'recents' || 'note' => [
            {'path': '/a/b.mkv', 'name': 'b.mkv'},
          ],
          'panel' => ['file:///a/b.mkv'],
          _ => null,
        };
      });
    });
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
    });

    Future<ProfileController> profiles(LibraryProfile profile) async {
      final c = ProfileController(
        store: FakeProfiles(profiles: [profile], pins: {1: '1234'}),
        preferences: MemoryPreferences(),
      );
      await c.init();
      return c;
    }

    test('lists the files of the profile and forgets them', () async {
      final recent = OpenRecent();
      expect(recent.files, isNull);
      recent.follow(
        await profiles(const LibraryProfile(id: 1, syncId: 'p', name: 'A')),
      );
      await pumpEventQueue();
      expect(recent.files!.map((f) => f.name), ['b.mkv']);
      expect((calls.single.arguments as Map)['profile'], 'p');
      expect(await recent.pick(), ['file:///a/b.mkv']);
      expect(await recent.open(recent.files!.single), isNull);
      await recent.clear();
      expect(recent.files, isEmpty);
      expect(calls.last.method, 'forget');
    });

    for (final (name, profile) in const [
      ('a PIN', LibraryProfile(id: 1, syncId: 'p', name: 'A', hasPin: true)),
      (
        'a kid profile',
        LibraryProfile(id: 1, syncId: 'p', name: 'A', isKid: true),
      ),
    ]) {
      test('with $name there is no list and nothing is kept', () async {
        final recent = OpenRecent()..follow(await profiles(profile));
        await recent.note(['/a/b.mkv']);
        await pumpEventQueue();
        expect(recent.files, isNull);
        expect(calls.map((c) => c.method), ['forget']);
      });
    }

    test('nowhere but on a Mac', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final recent = OpenRecent()
        ..follow(
          await profiles(const LibraryProfile(id: 1, syncId: 'p', name: 'A')),
        );
      await pumpEventQueue();
      expect(recent.files, isNull);
      expect(await recent.places('/a/b.mkv'), (path: null, share: null));
      expect(calls, isEmpty);
    });
  });
}

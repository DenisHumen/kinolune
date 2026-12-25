// SPDX-License-Identifier: MPL-2.0
//
// UI-076: what changes while the services are joining: the app leaves the
// screen, another profile is picked, the user goes elsewhere, another
// device sends its changes, a service answers after its deadline.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/app.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/features/music/music_extras_settings.dart';
import 'package:kinolune/features/music/music_queue_store.dart';
import 'package:kinolune/features/music/scrobbling.dart';
import 'package:kinolune/integration/android_player.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';

import 'package:kinolune/platform/app_links.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/profiles/profile_controller.dart' show PinCheck;
import 'package:kinolune/screens/ai_fallback_settings.dart';
import 'package:kinolune/screens/detail_sections.dart' show playExtra;
import 'package:kinolune/screens/episode_marks.dart';
import 'package:kinolune/screens/library_item_menu.dart';
import 'package:kinolune/screens/library_lists_ui.dart';
import 'package:kinolune/screens/own_videos.dart' show playOwnVideo;
import 'package:kinolune/screens/playback.dart' show openNowPlaying, playVideo;
import 'package:kinolune/screens/sources_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/start/join_services.dart';
import 'package:kinolune/start/late.dart';
import 'package:kinolune/start/late_device_sync.dart';
import 'package:kinolune/start/late_sources.dart';
import 'package:kinolune/start/late_twitch_backend.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/twitch/live_notifications.dart';
import 'package:kinolune/widgets/focusable.dart' show KButton;
import 'package:material_ui/material_ui.dart';
import 'package:pa_library/pa_library.dart'
    show
        LibraryContentKinds,
        MediaExtra,
        MediaExtraKind,
        OwnVideo,
        watchMarksOf;
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

import 'support/fake_jellyfin.dart';
import 'support/fake_trakt.dart';
import 'support/test_app.dart';

final l = lookupAppLocalizations(const Locale('en'));
final _busy = find.byKey(const ValueKey('video-opening'));
final _players = find.byType(PlayerScreen, skipOffstage: false);
final _play = find.byKey(const ValueKey('home-hero-play'));

MemoryPreferences _prefs() =>
    MemoryPreferences()..values[Preferences.onboardingDone] = 'true';

/// The keychain answers when the test says so.
class _SlowStore extends MemorySecureStore {
  final answered = Completer<void>();

  @override
  Future<String?> read(String key) async {
    await answered.future;
    return super.read(key);
  }
}

class _Asking implements LiveNotifier {
  final answer = Completer<bool>();
  int asked = 0;

  @override
  Future<bool> init() {
    asked++;
    return answer.future;
  }

  @override
  Future<void> show(
    LiveAlertInfo alert, {
    required String title,
    String? body,
  }) async {}
}

class _Watcher implements LiveEventSource {
  bool started = false, stopped = false;

  @override
  Stream<LiveEvent> start(List<LiveWatch> channels, LivePower power) {
    started = true;
    return const Stream.empty();
  }

  @override
  void update(List<LiveWatch> channels) {}

  @override
  void setPower(LivePower power) {}

  @override
  void pollNow() {}

  @override
  void stop() => stopped = true;
}

class _Scrobbles implements ScrobbleBackend {
  String? account;
  final started = <String>[];

  @override
  bool get hasProjectLastfmKey => true;

  @override
  Future<ScrobbleStatus> configure({
    String? lastfmSessionKey,
    String? lastfmApiKey,
    String? lastfmSecret,
    String? listenbrainzToken,
  }) async {
    account = lastfmSessionKey;
    return const ScrobbleStatus();
  }

  @override
  Future<void> trackStarted(String id, ScrobbleTrack t, int at) async =>
      started.add('$account ${t.title}');

  @override
  Future<void> stopped() async {}

  @override
  Future<void> progress(int positionMs, bool playing) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

PlayRequest _track(String id) =>
    PlayRequest(uri: 'file:///$id.flac', itemId: id, title: id, artist: 'Band');

AppServices _services({
  SecureStore? store,
  MemoryPreferences? preferences,
  FakeProfiles? profiles,
  LateDeviceSync? sync,
  FakeLibrary? library,
  LateSourceManager? sources,
  ScrobbleBackend? scrobbles,
  void Function()? onChange,
}) => AppServices(
  library: library ?? FakeLibrary.demo(scanStepDelay: Duration.zero),
  secureStore: store ?? MemorySecureStore(),
  preferences: preferences ?? _prefs(),
  profileStore: profiles,
  playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
  sourceManager: sources ?? LateSourceManager(),
  sync: sync ?? LateDeviceSync(),
  onRemoteLibraryChange: onChange,
  scrobbleBackend: scrobbles,
);

Future<void> _show(
  WidgetTester t,
  AppServices s, {
  FormFactor form = FormFactor.desktop,
}) async {
  setSurface(t, const Size(1280, 800));
  await t.pumpWidget(KinoluneApp(services: s, formFactor: form));
  await settle(t, 4);
}

Future<void> _end(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

void main() {
  setUpAll(loadAppFonts);
  setUp(() {
    // On a Windows host nobody answers this one in a test (as BUG-137).
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel(AudioPassthrough.channelName),
          (_) async => '',
        );
  });

  group('the deadline of a step', () {
    testWidgets('does not count the time the app was stopped', (t) async {
      var clock = Duration.zero;
      final work = Completer<String>();
      String? got;
      var ended = false;
      unawaited(
        openStep('x', () => work.future, clock: () => clock).then((v) {
          got = v;
          ended = true;
        }),
      );
      Future<void> second({Duration stopped = Duration.zero}) async {
        clock += const Duration(seconds: 1) + stopped;
        await t.pump(const Duration(seconds: 1));
      }

      for (var i = 0; i < 19; i++) {
        await second();
      }
      // An hour in the background, in the last second of the deadline.
      await second(stopped: const Duration(hours: 1));
      expect(ended, isFalse);
      work.complete('there');
      await t.pump();
      expect(got, 'there');
    });

    testWidgets('what answers after it still takes its place', (t) async {
      final work = Completer<String>();
      final place = Late<String>();
      unawaited(
        openStep('x', () => work.future, late: place.attach).then((v) {
          if (v == null) place.giveUp('none');
        }),
      );
      await t.pump(stepWaitsAtMost + const Duration(seconds: 1));
      expect((place.value, place.standIn), ('none', true));
      expect(await place.future, 'none');
      work.complete('there');
      await t.pump();
      expect((place.value, place.standIn), ('there', false));
      expect(await place.future, 'there');
      // Only once.
      expect(place.attach('other'), isFalse);
      expect(place.value, 'there');
    });

    test('a sync that comes late is started and heard', () async {
      final sync = LateDeviceSync()..giveUp();
      final seen = <SyncEventKind>[];
      sync.events.listen((e) => seen.add(e.kind));
      expect(await sync.start(), isFalse);
      expect(sync.available, isFalse);
      final real = FakeDeviceSync.demo();
      sync.attach(real);
      real.changeHere();
      await pumpEventQueue();
      expect(sync.available, isTrue);
      expect(seen, contains(SyncEventKind.cloudPending));
    });

    test('a Twitch section not opened in time forgets nobody', () async {
      final late = LateTwitchBackend()..giveUp();
      const cached =
          '{"user_id":"1","login":"ann","display_name":"Ann","fetched_at":1}';
      final prefs = _prefs()..values[Preferences.twitchAccountProfile] = cached;
      final s = AppServices(
        library: FakeLibrary.demo(),
        secureStore: MemorySecureStore(),
        preferences: prefs,
        twitchBackend: late,
      );
      await s.initFirst();
      await s.initRest();
      expect(s.twitch.accountKnown, isFalse);
      expect(prefs.values[Preferences.twitchAccountProfile], cached);
      // It is there after all, and nobody is signed in.
      late.attach(
        FakeTwitchBackend.demo(now: DateTime(2026, 12, 24), signedIn: false),
      );
      await s.twitch.initAccount();
      expect(s.twitch.accountKnown, isTrue);
      expect(prefs.values[Preferences.twitchAccountProfile], isNull);
    });
  });

  test('a change of another device during the join is shown', () async {
    final sync = LateDeviceSync();
    var changes = 0;
    final sources = LateSourceManager();
    final s = _services(
      sync: sync,
      sources: sources,
      onChange: () => changes++,
    );
    await s.initFirst();
    final real = FakeDeviceSync.demo();
    sync.attach(real);
    real.changeElsewhere();
    await pumpEventQueue();
    expect(changes, 1);
    sources.attach(FakeSourceManager(s.library));
    await s.initRest();
    await pumpEventQueue();
    expect(s.managedSources, isNotEmpty);
    expect(changes, 1);
  });

  group('the question about notifications is open', () {
    late _Asking asking;
    late List<_Watcher> made;
    late FakeTwitchBackend twitch;

    Future<AppServices> start({FakeProfiles? profiles}) async {
      asking = _Asking();
      made = [];
      twitch = FakeTwitchBackend.demo(now: DateTime(2026, 12, 24));
      final s = AppServices(
        library: FakeLibrary.demo(),
        secureStore: MemorySecureStore(),
        preferences: _prefs(),
        profileStore: profiles,
        twitchBackend: twitch,
        liveNotifier: asking,
        playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
        liveSources: (t) {
          if (t.account == null) return null;
          made.add(_Watcher());
          return made.last;
        },
      );
      await s.initFirst();
      await s.twitch.addFavorite(twitch.channels.first);
      await s.initRest();
      unawaited(s.initLive());
      await pumpEventQueue();
      expect(asking.asked, 1);
      return s;
    }

    Iterable<_Watcher> alive() => made.where((w) => w.started && !w.stopped);

    test('one watcher starts after it, and can be stopped', () async {
      final s = await start();
      await s.twitch.addFavorite(twitch.channels[1]);
      await s.twitch.refresh();
      await pumpEventQueue();
      asking.answer.complete(true);
      await pumpEventQueue();
      expect(alive(), hasLength(1));
      await s.liveNotifications.setEnabled(false);
      expect(s.liveNotifications.running, isFalse);
      expect(alive(), isEmpty);
    });

    test('turned off or signed out by then, none starts', () async {
      final s = await start();
      await s.liveNotifications.setEnabled(false);
      asking.answer.complete(true);
      await pumpEventQueue();
      expect(alive(), isEmpty);

      final other = await start();
      await other.twitch.signOut();
      expect(other.twitch.account, isNull);
      asking.answer.complete(true);
      await pumpEventQueue();
      expect(other.liveNotifications.running, isFalse);
      expect(alive(), isEmpty);
    });

    test('another profile gets its own music all the same', () async {
      final profiles = FakeProfiles.demo();
      final s = await start(profiles: profiles);
      await s.music.play([_track('alex')]);
      await pumpEventQueue();
      final prefs = s.preferences as MemoryPreferences;
      final sam = s.profileControl.all.firstWhere((p) => p.name == 'Sam');
      expect(await s.profileControl.switchTo(sam), PinCheck.ok);
      await pumpEventQueue();
      expect(s.music.current?.itemId, isNot('alex'));
      expect(s.music.playing, isFalse);
      await s.music.play([_track('sam')]);
      await pumpEventQueue();
      expect(
        prefs.values[Preferences.musicQueue('default')],
        allOf(contains('alex'), isNot(contains('sam'))),
      );
      expect(prefs.values[Preferences.musicQueue('p-sam')], contains('sam'));
    });
  });

  test(
    'a silent keychain: nothing goes to the old profile’s account',
    () async {
      final store = _SlowStore();
      String account(String key) =>
          jsonEncode(ScrobbleAccounts(lastfmSession: key).toJson());
      store.values[scrobbleAccountsKey('a')] = account('A');
      store.values[scrobbleAccountsKey('b')] = account('B');
      var profile = 'a';
      final backend = _Scrobbles();
      final player = MusicPlayerController(
        engineFactory: ({bool video = true}) => FakePlayerEngine(),
      );
      final c = MusicScrobbleController(
        backend: backend,
        player: player,
        secureStore: store,
        profileId: () async => profile,
      );
      addTearDown(c.dispose);
      // Asked for the first profile too late: it does not come back.
      unawaited(c.load());
      await pumpEventQueue();
      profile = 'b';
      unawaited(c.switchProfile());
      await pumpEventQueue();
      expect((c.enabled, backend.account), (false, null));
      await player.play([_track('early')]);
      await pumpEventQueue();
      expect(backend.started, isEmpty);
      store.answered.complete();
      await pumpEventQueue();
      expect((c.accounts.lastfmSession, backend.account), ('B', 'B'));
      // Connected and left again: the accounts go at once.
      profile = 'a';
      c.detach();
      await pumpEventQueue();
      expect(backend.account, isNull);
      expect(c.enabled, isFalse);
    },
  );

  group('the saved queue is still being read', () {
    late MemoryPreferences prefs;
    late Completer<Map<String, PlayRequest>?> tracks;
    late MusicPlayerController player;
    late String profile;
    String? kept(String id) => prefs.values[Preferences.musicQueue(id)];

    Future<MusicQueueStore> reading() async {
      prefs = MemoryPreferences();
      profile = 'a';
      MusicPlayerController music() => MusicPlayerController(
        engineFactory: ({bool video = true}) => FakePlayerEngine(),
      );
      final old = music();
      final before = MusicQueueStore(
        player: old,
        preferences: prefs,
        profileId: () async => profile,
        libraryTracks: () async => null,
      );
      await before.load();
      await old.play([_track('old')]);
      await before.save();
      before.dispose();
      expect(kept('a'), contains('old'));
      tracks = Completer();
      player = music();
      final store = MusicQueueStore(
        player: player,
        preferences: prefs,
        profileId: () async => profile,
        libraryTracks: () => tracks.future,
      );
      unawaited(store.load());
      await pumpEventQueue();
      return store;
    }

    test('the app is hidden: it stays saved, and is restored', () async {
      final store = await reading();
      await store.save();
      expect(kept('a'), contains('old'));
      tracks.complete(null);
      await store.ready;
      expect(player.current?.itemId, 'old');
      // From now on an empty player is an empty queue.
      await player.stop();
      await store.save();
      expect(kept('a'), anyOf(isNull, isNot(contains('old'))));
    });

    test('another profile is picked: the first keeps its queue', () async {
      final store = await reading();
      profile = 'b';
      unawaited(store.switchProfile());
      await pumpEventQueue();
      tracks.complete(null);
      await store.ready;
      expect(kept('a'), contains('old'));
      expect(player.hasQueue, isFalse);
    });

    test('music the user starts meanwhile is saved', () async {
      final store = await reading();
      await player.play([_track('new')]);
      await store.save();
      expect(kept('a'), contains('new'));
    });
  });

  group('the place of a film cut off with the app (Android)', () {
    const id = 'movie-harbor-lights';

    Future<AppServices> start(Future<_LastPlayback> Function() take) async {
      debugTakeLastPlayback = take;
      addTearDown(() => debugTakeLastPlayback = null);
      final profiles = FakeProfiles.demo();
      final s = _services(
        profiles: profiles,
        library: _ByProfile(profiles, await FakeLibrary.demo().movies().first),
      );
      await s.initFirst();
      return s;
    }

    const state = (
      tag: id,
      state: {'position_ms': 600000, 'duration_ms': 6000000},
    );

    test('goes to who watched it, not to who is picked next', () async {
      final answer = Completer<_LastPlayback>();
      final s = await start(() => answer.future);
      final sam = s.profileControl.all.firstWhere((p) => p.name == 'Sam');
      final switched = s.profileControl.switchTo(sam);
      await pumpEventQueue();
      expect(s.profileControl.active?.name, 'Alex');
      answer.complete(state);
      expect(await switched, PinCheck.ok);
      expect((s.library as _ByProfile).saved, [('Alex', id, 600000)]);
      (s.sourceManager as LateSourceManager).attach(
        FakeSourceManager(s.library),
      );
      await s.initRest();
      expect((s.library as _ByProfile).saved, hasLength(1));
    });

    test('a system that does not answer: dropped, not given away', () async {
      final answer = Completer<_LastPlayback>();
      final s = await start(() => answer.future);
      final sam = s.profileControl.all.firstWhere((p) => p.name == 'Sam');
      expect(await s.profileControl.switchTo(sam), PinCheck.ok);
      answer.complete(state);
      await pumpEventQueue();
      expect((s.library as _ByProfile).saved, isEmpty);
    });

    test('does not undo what was marked since', () async {
      final answer = Completer<_LastPlayback>();
      final s = await start(() => answer.future);
      await markWatched(s.library, (await s.library.item(id))!);
      answer.complete(state);
      await pumpEventQueue();
      expect((await s.library.progress(id))?.watched, isTrue);
    });
  });

  group('«Смотреть» waits for the services', () {
    testWidgets('and is dropped by another section', (t) async {
      final s = _services();
      await s.initFirst();
      await _show(t, s);
      await t.tap(_play);
      await t.pump(const Duration(seconds: 1));
      expect(_busy, findsOneWidget);
      t.state<AppShellState>(find.byType(AppShell)).select(Section.settings);
      await t.pump();
      expect(_busy, findsNothing);
      await t.pump(const Duration(seconds: 6));
      await settle(t, 8);
      expect(_players, findsNothing);
      await _end(t);
    });

    testWidgets('and is taken back by Back on a TV', (t) async {
      final s = _services();
      await s.initFirst();
      await _show(t, s, form: FormFactor.tv);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(t, 2);
      await t.sendKeyEvent(LogicalKeyboardKey.select);
      await t.pump(const Duration(seconds: 1));
      expect(_busy, findsOneWidget);
      expect(await t.binding.handlePopRoute(), isTrue);
      await t.pump();
      expect(_busy, findsNothing);
      await t.pump(const Duration(seconds: 6));
      await settle(t, 8);
      expect(_players, findsNothing);
      expect(find.byType(AppShell), findsOneWidget);
      await _end(t);
    });

    testWidgets('and gives way to a file that is opened', (t) async {
      final s = _services();
      await s.initFirst();
      await _show(t, s);
      await t.tap(_play);
      await t.pump(const Duration(seconds: 1));
      unawaited(
        openAppLink(
          t.state<AppShellState>(find.byType(AppShell)),
          const FileLink('/videos/clip.mkv'),
        ),
      );
      await settle(t, 4);
      await t.pump(const Duration(seconds: 6));
      await settle(t, 8);
      expect(t.widgetList<PlayerScreen>(_players).map((p) => p.request.title), [
        'clip.mkv',
      ]);
      await _end(t);
    });
  });

  group('a film dropped after the music was paused for it', () {
    late AppServices s;

    Future<void> open(WidgetTester t) async {
      s = _services(sync: _SlowHint());
      await s.initFirst();
      await _show(t, s);
      (s.sourceManager as LateSourceManager).attach(
        FakeSourceManager(s.library),
      );
      unawaited(s.initRest());
      for (var i = 0; i < 40 && !s.joined; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(s.joined, isTrue);
      unawaited(s.music.play([_track('song')]));
      await settle(t, 4);
      expect(s.music.playing, isTrue);
      await t.tap(_play);
      await t.pump(const Duration(milliseconds: 300));
      expect(s.music.playing, isFalse);
      expect(_players, findsNothing);
    }

    final offer = find.byKey(const ValueKey('music-resume-offer'));

    testWidgets('a link that cannot play leaves the film its music', (t) async {
      await open(t);
      await t.pump(const Duration(seconds: 6));
      await settle(t, 8);
      expect(_players, findsOneWidget);
      final film = (await s.library.movies().first).first;
      var said = false, cleared = false;
      await playVideo(
        t.element(find.byType(AppShell, skipOffstage: false)),
        film.withFile(film.playbackUri, unplayable: Unplayable.protectedDisc),
        clear: () async => cleared = true,
        onUnplayable: (_) => said = true,
      );
      await settle(t, 4);
      expect((said, cleared), (true, false));
      expect(offer, findsNothing);
      expect(s.music.interruptedByVideo, isTrue);
      Navigator.of(t.element(_players)).pop();
      await settle(t, 8);
      expect(offer, findsOneWidget);
      await _end(t);
    });

    testWidgets('by another section: the music is offered back', (t) async {
      await open(t);
      t.state<AppShellState>(find.byType(AppShell)).select(Section.settings);
      await t.pump(const Duration(seconds: 1));
      await settle(t, 4);
      expect(_players, findsNothing);
      expect(offer, findsOneWidget);
      await t.tap(find.byKey(const ValueKey('music-resume')));
      await settle(t, 4);
      expect(s.music.playing, isTrue);
      await _end(t);
    });

    testWidgets('by another video: nothing is offered over it', (t) async {
      await open(t);
      unawaited(
        openAppLink(
          t.state<AppShellState>(find.byType(AppShell)),
          const FileLink('/videos/clip.mkv'),
        ),
      );
      // The link waits for a frame, then drops the film.
      await t.pump();
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      await settle(t, 4);
      expect(_players, findsOneWidget);
      expect(offer, findsNothing);
      expect(s.music.playing, isFalse);
      await _end(t);
    });

    testWidgets('by another film: offered once, after that one', (t) async {
      await open(t);
      final film = (await s.library.item('movie-harbor-lights'))!;
      unawaited(
        playVideo(
          t.element(find.byKey(const ValueKey('home-hero'))),
          film,
          fromStart: true,
        ),
      );
      await t.pump(const Duration(seconds: 1));
      await settle(t, 4);
      expect(_players, findsOneWidget);
      expect(offer, findsNothing);
      t.state<NavigatorState>(find.byType(Navigator).first).pop();
      await settle(t, 6);
      expect(offer, findsOneWidget);
      await t.pump(const Duration(seconds: 10));
      await _end(t);
    });

    /// The film is dropped, and the offer is on the screen.
    Future<void> openAndDrop(WidgetTester t) async {
      await open(t);
      t.state<AppShellState>(find.byType(AppShell)).select(Section.settings);
      await t.pump(const Duration(seconds: 1));
      await settle(t, 4);
      expect(offer, findsOneWidget);
    }

    Future<void> playNext(WidgetTester t) async {
      final film = (await s.library.item('movie-harbor-lights'))!;
      unawaited(
        playVideo(t.element(find.byType(AppShell)), film, fromStart: true),
      );
      await t.pump(const Duration(seconds: 1));
      await settle(t, 4);
      expect(_players, findsOneWidget);
      // Not over the film either.
      expect(offer, findsNothing);
    }

    Future<void> closePlayer(WidgetTester t) async {
      t.state<NavigatorState>(find.byType(Navigator).first).pop();
      await settle(t, 6);
      expect(_players, findsNothing);
    }

    testWidgets('the next film is closed at once: its offer works', (t) async {
      await openAndDrop(t);
      await playNext(t);
      await closePlayer(t);
      expect(offer, findsOneWidget);
      await t.tap(find.byKey(const ValueKey('music-resume')));
      await settle(t, 4);
      expect(s.music.playing, isTrue);
      await _end(t);
    });

    testWidgets('the next film outlasts the offer: a new one comes', (t) async {
      await openAndDrop(t);
      await playNext(t);
      for (var i = 0; i < 12; i++) {
        await t.pump(const Duration(seconds: 1));
      }
      expect(s.music.interruptedByVideo, isTrue);
      await closePlayer(t);
      expect(offer, findsOneWidget);
      await t.tap(find.byKey(const ValueKey('music-resume')));
      await settle(t, 4);
      expect(s.music.playing, isTrue);
      await _end(t);
    });

    testWidgets('an offer nobody takes is the end of it', (t) async {
      await openAndDrop(t);
      await t.pump(const Duration(seconds: 10));
      await settle(t, 4);
      expect(offer, findsNothing);
      expect(s.music.interruptedByVideo, isFalse);
      await _end(t);
    });

    testWidgets('by Now Playing, which is no video: offered', (t) async {
      await open(t);
      openNowPlaying(t.element(find.byType(AppShell)));
      await t.pump(const Duration(seconds: 1));
      await settle(t, 4);
      expect(_players, findsNothing);
      expect(offer, findsWidgets);
      await t.pump(const Duration(seconds: 10));
      await _end(t);
    });

    testWidgets('by an extra: nothing is offered over it', (t) async {
      await open(t);
      final film = (await s.library.item('movie-harbor-lights'))!;
      unawaited(
        playExtra(
          t.element(find.byType(AppShell)),
          film,
          const MediaExtra(
            kind: MediaExtraKind.trailer,
            title: 'Extra',
            filePath: '/videos/extra.mkv',
            sizeBytes: 1,
          ),
        ),
      );
      await t.pump(const Duration(seconds: 1));
      await settle(t, 4);
      expect(_players, findsOneWidget);
      expect(offer, findsNothing);
      await _end(t);
    });

    testWidgets('by an own video that cannot be played: why, then the '
        'offer', (t) async {
      await open(t);
      unawaited(
        playOwnVideo(
          t.element(find.byType(AppShell)),
          _NoUris(),
          OwnVideo(
            fileId: 1,
            sourceId: 1,
            relPath: 'clip.mp4',
            title: 'clip',
            sizeBytes: 1,
            takenAt: DateTime(2026),
          ),
        ),
      );
      await t.pump(const Duration(seconds: 1));
      await settle(t, 4);
      expect(_players, findsNothing);
      expect(find.text(l.browserCannotPlay), findsOneWidget);
      expect(offer, findsNothing);
      for (var i = 0; i < 5; i++) {
        await t.pump(const Duration(seconds: 1));
      }
      await settle(t, 4);
      expect(offer, findsOneWidget);
      await t.tap(find.byKey(const ValueKey('music-resume')));
      await settle(t, 4);
      expect(s.music.playing, isTrue);
      await _end(t);
    });
  });

  group('the servers hear of it when they are there', () {
    late FakeJellyfinLink jellyfin;
    late AppServices s;

    Future<void> open(WidgetTester t) async {
      s = _services();
      await s.initFirst();
      await _show(t, s);
      jellyfin = FakeJellyfinLink();
    }

    Future<void> join(WidgetTester t) async {
      (s.sourceManager as LateSourceManager).attach(
        FakeSourceManager(s.library),
      );
      (s.sync as LateDeviceSync).giveUp();
      s.join(
        (s) => s
          ..jellyfin = jellyfin
          ..trakt = _Trakt(),
      );
      unawaited(s.initRest());
      for (var i = 0; i < 40 && !s.joined; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(s.joined, isTrue);
      await settle(t, 2);
    }

    testWidgets('marks, favourites and stars, in their order', (t) async {
      await open(t);
      final film = (await s.library.item('movie-harbor-lights'))!;
      final context = t.element(find.byKey(const ValueKey('home-hero')));
      final lists = libraryListsOf(context)!;
      await setFavorite(context, lists, film, true);
      await markWatched(s.library, film, services: s);
      await markUnwatched(
        s.library,
        watchMarksOf(s.library)!,
        film,
        services: s,
      );
      await s.tellServers(() async {
        await s.trakt!.setRating(film.id, 4);
      });
      expect(await lists.isFavorite(film.id), isTrue);
      expect(jellyfin.calls, isEmpty);
      // Longer than an action waits: they are not forgotten.
      await t.pump(const Duration(seconds: 10));
      await join(t);
      expect(jellyfin.calls, [
        'favorite ${film.id} true',
        'watched ${film.id} true',
        'watched ${film.id} false',
      ]);
      expect((s.trakt! as _Trakt).told, [
        'watched ${film.id} true',
        'watched ${film.id} false',
        'stars ${film.id} 4',
      ]);
      s.traktSync?.dispose();
      await _end(t);
    });

    testWidgets('episodes: «Undo» is there at once', (t) async {
      await open(t);
      final show = (await s.library.shows().first).first;
      final episodes = await s.library.episodes(show.id).first;
      final context = t.element(find.byKey(const ValueKey('home-hero')));
      unawaited(setEpisodesWatched(context, episodes, watched: true));
      await settle(t, 3);
      expect(find.byType(SnackBar), findsOneWidget);
      expect(jellyfin.calls, isEmpty);
      await join(t);
      expect(jellyfin.calls, isNotEmpty);
      await t.pump(const Duration(seconds: 10));
      s.traktSync?.dispose();
      await _end(t);
    });
  });

  testWidgets('the AI helper’s form waits for what is saved', (t) async {
    final store = _SlowStore()..values[SecureStore.aiKey] = 'made-up';
    final prefs = _prefs()
      ..values[Preferences.aiMode] = AiFallbackMode.ownKey.name
      ..values[Preferences.aiEndpoint] = 'https://ai.test/v1'
      ..values[Preferences.aiModel] = 'model-x';
    final s = _services(store: store, preferences: prefs);
    await s.initFirst();
    setSurface(t, const Size(900, 1400));
    await t.pumpWidget(
      Services(
        services: s,
        child: MaterialApp(
          localizationsDelegates: kLocalizationsDelegates,
          home: const Scaffold(
            body: SingleChildScrollView(child: AiFallbackSettingsForm()),
          ),
        ),
      ),
    );
    await t.pump();
    // The fields save themselves (DSN-054): there are none before that.
    final mode = find.byKey(const ValueKey('settings-ai-mode'));
    final model = find.byKey(const ValueKey('settings-ai-model'));
    expect(find.byKey(const ValueKey('settings-ai-waits')), findsOneWidget);
    expect(mode, findsNothing);
    expect(model, findsNothing);
    (s.sourceManager as LateSourceManager).attach(FakeSourceManager(s.library));
    store.answered.complete();
    unawaited(s.initRest());
    await settle(t, 6);
    expect(find.text('https://ai.test/v1'), findsOneWidget);
    await t.enterText(model, 'model-y');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await settle(t, 4);
    expect(prefs.values[Preferences.aiModel], 'model-y');
    expect(prefs.values[Preferences.aiEndpoint], 'https://ai.test/v1');
    expect(store.values[SecureStore.aiKey], 'made-up');
    await _end(t);
  });

  testWidgets('scrobbling waits for the saved accounts', (t) async {
    final store = _SlowStore()
      ..values[scrobbleAccountsKey('default')] = jsonEncode(
        const ScrobbleAccounts(lastfmName: 'me', lastfmSession: 'k').toJson(),
      );
    final s = _services(store: store, scrobbles: _Scrobbles());
    await s.initFirst();
    setSurface(t, const Size(900, 1400));
    await t.pumpWidget(
      Services(
        services: s,
        child: MaterialApp(
          localizationsDelegates: kLocalizationsDelegates,
          home: const Scaffold(
            body: SingleChildScrollView(child: ScrobbleSettingsSection()),
          ),
        ),
      ),
    );
    unawaited(s.scrobbling.load());
    await settle(t, 2);
    Iterable<bool> enabled() => t
        .widgetList<KButton>(find.byType(KButton))
        .map((b) => b.onPressed != null);
    expect(enabled(), [false, false]);
    expect(find.text(l.scrobbleNotConnected), findsNothing);
    final before = t.getSize(find.byType(ScrobbleSettingsSection));
    store.answered.complete();
    await settle(t, 2);
    expect(enabled(), [true, true]);
    expect(find.text(l.scrobbleConnectedAs('me')), findsOneWidget);
    expect(t.getSize(find.byType(ScrobbleSettingsSection)), before);
    s.scrobbling.dispose();
    await _end(t);
  });

  testWidgets('Sources do not say «none» before they are read', (t) async {
    final s = _services();
    await s.initFirst();
    setSurface(t, const Size(1000, 900));
    await t.pumpWidget(
      Services(
        services: s,
        child: MaterialApp(
          localizationsDelegates: kLocalizationsDelegates,
          home: const SourcesScreen(),
        ),
      ),
    );
    await t.pump();
    expect(find.text(l.sourcesEmpty), findsNothing);
    expect(find.byKey(const ValueKey('sources-waits')), findsOneWidget);
    final manager = _Checked(s.library);
    (s.sourceManager as LateSourceManager).attach(manager);
    unawaited(s.initRest());
    await settle(t, 8);
    expect(find.byKey(const ValueKey('sources-waits')), findsNothing);
    expect(s.managedSources, isNotEmpty);
    expect(manager.checked, isNotEmpty, reason: 'checked on opening');
    await _end(t);
  });
}

/// The other devices do not answer in the time they are given.
/// Nothing of it can be played here.
class _NoUris implements LibraryContentKinds {
  @override
  Future<List<String>> ownVideoPlayUris(OwnVideo video) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SlowHint extends LateDeviceSync {
  _SlowHint() {
    giveUp();
  }

  @override
  Future<ResumeHint?> resumeHint(
    String itemId, {
    Duration timeout = Duration.zero,
  }) => Future.delayed(timeout, () => null);
}

typedef _LastPlayback = ({String tag, Map<String, Object?> state})?;

/// Whose progress is written.
class _ByProfile extends FakeLibrary {
  _ByProfile(this.profiles, super.items) : super.items();

  final FakeProfiles profiles;
  final saved = <(String, String, int)>[];

  @override
  Future<void> saveProgress(Progress p) async {
    final who = await profiles.activeProfile();
    if (!p.watched) saved.add((who.name, p.itemId, p.positionMs));
    return super.saveProgress(p);
  }
}

class _Trakt extends FakeTrakt {
  _Trakt() : super(account: 'me');

  final told = <String>[];

  @override
  Future<bool> setWatched(String itemId, bool watched) async {
    told.add('watched $itemId $watched');
    return true;
  }

  @override
  Future<bool> setRating(String itemId, int? stars) async {
    told.add('stars $itemId $stars');
    return true;
  }
}

class _Checked extends FakeSourceManager {
  _Checked(super.library);

  final checked = <String>[];

  @override
  Future<SourceStatusInfo> check(String id) {
    checked.add(id);
    return super.check(id);
  }
}

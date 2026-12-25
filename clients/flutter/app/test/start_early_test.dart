// SPDX-License-Identifier: MPL-2.0
//
// UI-076: what people do on the first screen before the services joined,
// and services that never answer.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/app.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/features/music/music_queue_store.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/profiles/profile_controller.dart' show PinCheck;
import 'package:kinolune/screens/add_source_dialog.dart';
import 'package:kinolune/screens/playback.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/sources/source_text.dart';
import 'package:kinolune/start/app_start.dart';
import 'package:kinolune/start/join_services.dart';
import 'package:kinolune/start/late_device_sync.dart';
import 'package:kinolune/start/late_sources.dart';
import 'package:kinolune/start/start_device.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/widgets/artwork_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaPerformanceProfile;
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

final l = lookupAppLocalizations(const Locale('en'));
final _hero = find.byKey(const ValueKey('home-hero'));
final _busy = find.byKey(const ValueKey('video-opening'));
final _players = find.byType(PlayerScreen, skipOffstage: false);

class _HungStore implements SecureStore {
  @override
  Future<String?> read(String key) => Completer<Never>().future;

  @override
  Future<void> write(String key, String? value) => Completer<Never>().future;
}

/// A big music collection: its tracks come when the test says so.
class _SlowMusic extends FakeLibrary {
  _SlowMusic(super.items) : super.items();

  final answered = Completer<void>();

  @override
  Stream<List<LibraryItem>> tracks() async* {
    await answered.future;
    yield* super.tracks();
  }
}

AppStart _start({Library? library, SecureStore? store}) => AppStart(
  device: StartDevice(
    formFactor: FormFactor.desktop,
    performance: PaPerformanceProfile.full,
    dataDir: Directory.systemTemp.path,
  ),
  library: library ?? FakeLibrary.demo(),
  onRustCore: true,
  preferences: MemoryPreferences()..values[Preferences.onboardingDone] = 'true',
  secureStore: store ?? _HungStore(),
  playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
  system: false,
);

Future<void> _show(WidgetTester t, AppServices s) async {
  setSurface(t, const Size(1280, 800));
  await t.pumpWidget(KinoluneApp(services: s, formFactor: FormFactor.desktop));
  await settle(t, 4);
}

Future<void> _end(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

void main() {
  setUpAll(loadAppFonts);
  tearDown(() => loopbackArtReady = null);

  group('«Смотреть» before the services joined', () {
    // On a Windows host nobody answers this one in a test (as BUG-137).
    const audio = MethodChannel(AudioPassthrough.channelName);
    setUp(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(audio, (_) async => ''),
    );

    testWidgets('pressed three times opens one player, and says it heard', (
      t,
    ) async {
      final start = _start();
      await start.first(const []);
      await _show(t, start.services);
      final play = find.byKey(const ValueKey('home-hero-play'));
      expect(_busy, findsNothing);
      for (var i = 0; i < 3; i++) {
        await t.tap(play);
        await t.pump(const Duration(milliseconds: 400));
        expect(_players, findsNothing);
        expect(_busy, findsOneWidget);
      }
      // Nothing ever joins, device sync included: the film plays anyway.
      await t.pump(const Duration(seconds: 5));
      await settle(t, 8);
      expect(_players, findsOneWidget);
      expect(_busy, findsNothing);
      await t.pump(const Duration(seconds: 6));
      expect(_players, findsOneWidget);
      // Closed and pressed again: that is a new press.
      Navigator.of(t.element(_players)).pop();
      await settle(t, 8);
      expect(_players, findsNothing);
      await t.tap(play);
      await t.pump(const Duration(seconds: 6));
      await settle(t, 8);
      expect(_players, findsOneWidget);
      await _end(t);
    });

    testWidgets('starts as soon as the services are there', (t) async {
      final start = _start(store: MemorySecureStore());
      final s = start.services;
      await start.first(const []);
      await _show(t, s);
      await t.tap(find.byKey(const ValueKey('home-hero-play')));
      await t.pump(const Duration(milliseconds: 100));
      expect(_players, findsNothing);
      start.settle();
      unawaited(s.initRest());
      for (var i = 0; i < 40 && _players.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(_players, findsOneWidget);
      await _end(t);
    });

    testWidgets('another film takes the place of the first', (t) async {
      final start = _start();
      await start.first(const []);
      await _show(t, start.services);
      final films = await start.library.movies().first;
      final context = t.element(_hero);
      unawaited(playVideo(context, films[0]));
      await t.pump(const Duration(seconds: 1));
      unawaited(playVideo(context, films[1]));
      await t.pump(const Duration(seconds: 6));
      await settle(t, 8);
      expect(t.widgetList<PlayerScreen>(_players).map((p) => p.request.title), [
        films[1].title,
      ]);
      await _end(t);
    });
  });

  testWidgets('a link opened twice before the services joined plays once', (
    t,
  ) async {
    final start = _start();
    await start.first(const []);
    await _show(t, start.services);
    final film = (await start.library.movies().first).first;
    final context = t.element(_hero);
    // The second one called off the turn of the first (BUG-272).
    var second = false;
    unawaited(playVideo(context, film, wanted: () => !second));
    await t.pump(const Duration(seconds: 1));
    second = true;
    unawaited(playVideo(context, film, clear: () async => true));
    await t.pump(const Duration(seconds: 6));
    await settle(t, 8);
    expect(_players, findsOneWidget);
    await _end(t);
  });

  testWidgets('a film asked for before App Lock does not open under it', (
    t,
  ) async {
    final s = AppServices(
      library: FakeLibrary.demo(),
      secureStore: _HungStore(),
      preferences: MemoryPreferences()
        ..values[Preferences.onboardingDone] = 'true'
        ..values[Preferences.profilesPickerOnStart] = 'false'
        ..values[Preferences.profilesAppLock] = 'true',
      profileStore: FakeProfiles.demo(),
      playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
      sourceManager: LateSourceManager(),
      sync: LateDeviceSync(),
    );
    await s.initFirst();
    expect(await s.profileControl.unlockApp('1234'), PinCheck.ok);
    await _show(t, s);
    await t.tap(find.byKey(const ValueKey('home-hero-play')));
    await t.pump(const Duration(milliseconds: 400));
    expect(_busy, findsOneWidget);
    s.profileControl.onBackground();
    await t.pump(const Duration(seconds: 6));
    await settle(t, 4);
    expect(s.profileControl.locked, isTrue);
    expect(_players, findsNothing);
    expect(_busy, findsNothing);
    await _end(t);
  });

  test('device sync that is not there does not hold a film', () async {
    final sync = LateDeviceSync();
    const soon = Duration(seconds: 1);
    expect(await sync.resumeHint('x').timeout(soon), isNull);
    await sync.startPlaying('x').timeout(soon);
    await sync
        .heartbeat(
          'x',
          positionMs: 1,
          durationMs: 2,
          state: SyncPlayState.playing,
        )
        .timeout(soon);
  });

  group('music started before the saved queue is read', () {
    PlayRequest track(String id) =>
        PlayRequest(uri: 'file:///$id.flac', itemId: id, title: id);
    MusicPlayerController player() => MusicPlayerController(
      engineFactory: ({bool video = true}) => FakePlayerEngine(),
    );
    MusicQueueStore store(MusicPlayerController p, Preferences prefs) =>
        MusicQueueStore(
          player: p,
          preferences: prefs,
          profileId: () async => null,
          libraryTracks: () async => null,
        );
    final key = Preferences.musicQueue('default');

    Future<MemoryPreferences> saved() async {
      final prefs = MemoryPreferences();
      final old = player();
      final s = store(old, prefs);
      await s.load();
      await old.play([track('old')]);
      await s.save();
      s.dispose();
      expect(prefs.values[key], contains('old'));
      return prefs;
    }

    test('goes on and is what is kept', () async {
      final prefs = await saved();
      final p = player();
      final s = store(p, prefs);
      await p.play([track('new')]);
      await s.load();
      expect(p.current?.itemId, 'new');
      expect(p.playing, isTrue);
      expect(jsonDecode(prefs.values[key]!), isA<Map<String, Object?>>());
      expect(prefs.values[key], contains('new'));
      expect(prefs.values[key], isNot(contains('old')));
      // Read once more (a profile picked before the services joined).
      await s.load();
      expect(p.playing, isTrue);
    });

    test('a restored queue the user plays is not stopped either', () async {
      final prefs = await saved();
      final p = player();
      final s = store(p, prefs);
      await s.load();
      expect(p.current?.itemId, 'old');
      expect(p.playing, isFalse);
      p.resume();
      await pumpEventQueue();
      expect(p.playing, isTrue);
      await s.load();
      expect(p.playing, isTrue);
    });
  });

  testWidgets('a profile is picked while every service hangs', (t) async {
    final s = AppServices(
      library: FakeLibrary.demo(),
      secureStore: _HungStore(),
      preferences: MemoryPreferences()
        ..values[Preferences.onboardingDone] = 'true',
      profileStore: FakeProfiles.demo(),
      sourceManager: LateSourceManager(),
      sync: LateDeviceSync(),
    );
    await s.initFirst();
    await _show(t, s);
    expect(s.profileControl.pickerPending, isTrue);
    expect(find.byType(AppShell), findsNothing);
    final mia = s.profileControl.all.firstWhere((p) => p.isKid);
    PinCheck? done;
    unawaited(s.profileControl.switchTo(mia).then((v) => done = v));
    await t.pump(const Duration(milliseconds: 1100));
    await settle(t, 2);
    expect(done, PinCheck.ok);
    expect(s.profileControl.active?.id, mia.id);
    expect(s.profile.value?.name, mia.name);
    expect(find.byType(AppShell), findsOneWidget);
    await _end(t);
  });

  group('Home and a music collection that takes a while', () {
    Future<_SlowMusic> library({required bool films}) async {
      final demo = FakeLibrary.demo();
      return _SlowMusic([
        if (films) ...await demo.movies().first,
        ...await demo.tracks().first,
      ]);
    }

    testWidgets('the films are there without it', (t) async {
      final lib = await library(films: true);
      final start = _start(library: lib);
      await start.first(const []);
      await _show(t, start.services);
      expect(_hero, findsOneWidget);
      final rect = t.getRect(_hero);
      lib.answered.complete();
      await settle(t, 6);
      expect(t.getRect(_hero), rect);
      await _end(t);
    });

    testWidgets('with music alone Home is not «empty» meanwhile', (t) async {
      final lib = await library(films: false);
      final start = _start(library: lib);
      await start.first(const []);
      await _show(t, start.services);
      final empty = find.byKey(const ValueKey('home-add-source'));
      expect(empty, findsNothing);
      lib.answered.complete();
      await settle(t, 6);
      expect(empty, findsNothing);
      expect(find.byKey(const ValueKey('home-row-music')), findsOneWidget);
      await _end(t);
    });
  });

  testWidgets('pictures of network sources wait here, not in the proxy', (
    t,
  ) async {
    final png = (await rootBundle.load('assets/placeholders/poster.png')).buffer
        .asUint8List();
    await t.runAsync(() async {
      // Without the mock of the test binding.
      final http = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = http);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var now = 0, most = 0, served = 0;
      server.listen((r) async {
        now++;
        served++;
        if (now > most) most = now;
        await Future<void>.delayed(const Duration(milliseconds: 5));
        r.response.add(png);
        now--;
        await r.response.close();
      });
      final ready = Completer<void>();
      loopbackArtReady = ready.future;
      final shown = <Future<void>>[];
      for (var i = 0; i < 40; i++) {
        final done = Completer<void>();
        shown.add(done.future);
        artworkProvider('http://127.0.0.1:${server.port}/t/$i.png', width: 64)
            .resolve(ImageConfiguration.empty)
            .addListener(
              ImageStreamListener(
                (_, _) => done.isCompleted ? null : done.complete(),
                onError: done.completeError,
              ),
            );
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(served, 0, reason: 'the sources are not connected yet');
      ready.complete();
      await Future.wait(shown).timeout(const Duration(seconds: 20));
      expect(served, 40);
      expect(most, lessThanOrEqualTo(LoopbackArtworkImage.connections));
    });
  });

  group('a service that never answers', () {
    testWidgets('costs its own step a while', (t) async {
      Object? got = 'nothing yet';
      unawaited(
        openStep<Object>(
          'hung',
          () => Completer<Object>().future,
        ).then((v) => got = v),
      );
      await t.pump(stepWaitsAtMost - const Duration(seconds: 1));
      expect(got, 'nothing yet');
      await t.pump(const Duration(seconds: 2));
      expect(got, isNull);
    });

    testWidgets('does not keep the scan and the sync from starting', (t) async {
      final lib = FakeLibrary.demo();
      final s = AppServices(
        library: lib,
        secureStore: _HungStore(),
        preferences: MemoryPreferences(),
        sourceManager: LateSourceManager(), // Nobody attaches it.
      );
      await s.initFirst();
      unawaited(s.initRest());
      await t.pump(const Duration(seconds: 1));
      expect((s.joined, lib.watching), (false, false));
      await t.pump(AppServices.setUpWaitsAtMost);
      expect((s.joined, lib.watching), (true, true));
    });

    testWidgets('the join ends without the folders', (t) async {
      final start = _start();
      await start.first(const []);
      var joined = false;
      unawaited(
        joinServices(
          start,
          folders: Completer<Map<String, String>>().future,
        ).then((_) => joined = true),
      );
      for (var i = 0; i < 40 && !joined; i++) {
        await t.pump(const Duration(seconds: 2));
      }
      expect(joined, isTrue);
      expect(start.services.joined, isTrue);
      expect(start.sourcesReached.isCompleted, isTrue);
      await _end(t);
    });
  });

  testWidgets('a source form waits for its service', (t) async {
    final start = _start();
    final s = start.services;
    await start.first(const []);
    await _show(t, s);
    unawaited(showAddSourceDialog(t.element(_hero)));
    await settle(t, 4);
    expect(find.text(l.sourcesUnavailableReduced), findsNothing);
    // The place first, then what stands there (DSN-054).
    final place = find.byKey(const ValueKey('source-place-server'));
    await t.ensureVisible(place);
    await t.pump();
    await t.tap(place);
    await settle(t, 4);
    final row = find.byKey(const ValueKey('source-kind-jellyfin'));
    await t.ensureVisible(row);
    await t.pump();
    await t.tap(row);
    await settle(t, 2);
    final waits = find.byKey(const ValueKey('source-form-waits'));
    expect(waits, findsOneWidget);
    // This build turns out to have no Jellyfin client.
    start.settle();
    unawaited(s.initRest());
    await t.pump(const Duration(seconds: 31));
    await settle(t, 4);
    expect(waits, findsNothing);
    expect(find.text(l.sourcesUnavailableReduced), findsOneWidget);
    await _end(t);
  });
}

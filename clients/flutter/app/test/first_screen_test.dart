// SPDX-License-Identifier: MPL-2.0
//
// UI-076: the first screen does not wait for anything but this device. Here
// every service, the keychain and the network hang for good, and Home with
// the library is there all the same; then the services join and nothing on
// the screen moves. The other half of the rule, what main() may await at
// all, is test/start_order_test.dart.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/app.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/integration/library.dart' show ItemKind;
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/home_screen.dart';
import 'package:kinolune/screens/onboarding_screen.dart';
import 'package:kinolune/screens/server_setup_screen.dart' show openNewServer;
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secret_storage.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/availability.dart';
import 'package:kinolune/sources/discovery.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/start/app_start.dart';
import 'package:kinolune/start/late_device_sync.dart';
import 'package:kinolune/start/late_sources.dart';
import 'package:kinolune/start/late_twitch_backend.dart';
import 'package:kinolune/start/start_device.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/twitch/live_notifications.dart';
import 'package:kinolune/twitch/twitch_backend.dart';
import 'package:pa_design/pa_design.dart' show PaPerformanceProfile;
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

/// A keychain that is locked and never answers.
class _HungStore implements SecureStore {
  int asked = 0;

  Future<Never> _hang() {
    asked++;
    return Completer<Never>().future;
  }

  @override
  Future<String?> read(String key) => _hang();

  @override
  Future<void> write(String key, String? value) => _hang();
}

/// The system asks the user, who does not answer.
class _AskingNotifier extends NoLiveNotifier {
  int asked = 0;

  @override
  Future<bool> init() {
    asked++;
    return Completer<bool>().future;
  }
}

class _SilentLive implements LiveEventSource {
  @override
  Stream<LiveEvent> start(List<LiveWatch> channels, LivePower power) =>
      const Stream.empty();

  @override
  void update(List<LiveWatch> channels) {}

  @override
  void setPower(LivePower power) {}

  @override
  void pollNow() {}

  @override
  void stop() {}
}

/// No connection ever ends.
class _HungNetwork extends HttpOverrides {
  int asked = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..connectionFactory = (url, proxyHost, proxyPort) {
          asked++;
          return Completer<ConnectionTask<Socket>>().future;
        };
}

const _desktop = Size(1280, 800);
final _hero = find.byKey(const ValueKey('home-hero'));

/// The first thing on Home of [ff] (DSN-065: a TV has a row, no banner).
Finder _firstOf(FormFactor ff) =>
    ff == FormFactor.tv ? find.byKey(const ValueKey('tv-home-first')) : _hero;

/// The texts of Home and where they are.
List<(String?, Rect)> _texts() => [
  for (final e
      in find
          .descendant(of: find.byType(HomeScreen), matching: find.byType(Text))
          .evaluate())
    if (e.renderObject case final RenderBox box)
      ((e.widget as Text).data, box.localToGlobal(Offset.zero) & box.size),
];

AppStart _start({
  FormFactor formFactor = FormFactor.desktop,
  Preferences? preferences,
  SecureStore? store,
  bool empty = false,
}) => AppStart(
  device: StartDevice(
    formFactor: formFactor,
    performance: PaPerformanceProfile.full,
    dataDir: Directory.systemTemp.path,
  ),
  library: empty ? FakeLibrary() : FakeLibrary.demo(openFilms: true),
  onRustCore: true,
  preferences:
      preferences ??
      (MemoryPreferences()..values[Preferences.onboardingDone] = 'true'),
  secureStore: store ?? _HungStore(),
  system: false,
);

Future<void> _show(WidgetTester t, AppServices s, FormFactor ff) async {
  setSurface(t, _desktop);
  await t.pumpWidget(KinoluneApp(services: s, formFactor: ff));
}

Future<void> _end(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

void main() {
  setUpAll(loadAppFonts);

  for (final ff in FormFactor.values) {
    testWidgets('Home is there while every service hangs (${ff.name})', (
      t,
    ) async {
      final before = HttpOverrides.current;
      HttpOverrides.global = _HungNetwork();
      addTearDown(() => HttpOverrides.global = before);
      final store = _HungStore();
      final start = _start(formFactor: ff, store: store);
      var ready = false;
      unawaited(start.first(const []).then((_) => ready = true));
      await t.pump();
      await t.pump();
      expect(ready, isTrue, reason: 'something before the screen waits');
      expect(
        start.services.liveNotifications.power,
        ff == FormFactor.phone ? LivePower.battery : LivePower.plugged,
      );
      expect(store.asked, 0, reason: 'the keychain may ask for a password');
      await _show(t, start.services, ff);
      await settle(t, 3);
      expect(find.byType(AppShell), findsOneWidget);
      expect(_firstOf(ff), findsOneWidget);
      expect(t.takeException(), isNull);
      await _end(t);
    });
  }

  testWidgets('a new user gets the first-run steps the same way', (t) async {
    final start = _start(empty: true, preferences: MemoryPreferences());
    await start.first(const []);
    await _show(t, start.services, FormFactor.desktop);
    await settle(t, 3);
    expect(find.byType(OnboardingScreen), findsOneWidget);
    await _end(t);
  });

  testWidgets('--tv opens Home as a TV from the first frame', (t) async {
    final start = _start();
    await start.first(const ['--tv']);
    expect(start.services.tvMode.on, isTrue);
    await _end(t);
  });

  for (final ff in FormFactor.values) {
    testWidgets('the services join and nothing moves (${ff.name})', (t) async {
      final start = _start(formFactor: ff, store: MemorySecureStore());
      final s = start.services;
      await start.first(const []);
      await _show(t, s, ff);
      await settle(t, 6);
      final events = <SyncEventKind>[];
      final sub = s.sync.events.listen((e) => events.add(e.kind));
      final hero = t.getRect(_firstOf(ff));
      final before = _texts();
      final shell = t.state(find.byType(AppShell));

      expect(s.joined, isFalse);
      start.sources.attach(FakeSourceManager(s.library));
      start.discovery.attach(const NoSourceDiscovery());
      start.sync.attach(FakeDeviceSync.demo());
      start.availability.attach(FakeAvailability());
      start.servers.attach(const NoServerFamilyLink());
      start.twitch.attach(const LocalTwitchBackend());
      // No keychain here: said in a strip under the page, which stays where
      // it is; only its lowest part is not seen.
      s.join(
        (s) => s.secretStorage = const SecretStorageInfo(
          backend: 'encrypted-file',
          fallbackKind: SecretFallbackKind.unavailable,
        ),
      );
      await t.pump();
      expect(t.getRect(_firstOf(ff)), hero);
      // Files and the test's own clock take turns.
      unawaited(s.initRest());
      for (var i = 0; i < 100 && !s.joined; i++) {
        await t.runAsync(() => Future<void>.delayed(Duration.zero));
        await t.pump();
      }
      await settle(t, 6);

      expect(s.joined, isTrue);
      expect(s.managedSources, isNotEmpty);
      final strip = t.getRect(
        find.byKey(const ValueKey('secret-fallback-notice')),
      );
      expect(events, contains(SyncEventKind.devicesChanged));
      expect(t.getRect(_firstOf(ff)), hero);
      expect(t.state(find.byType(AppShell)), same(shell));
      final seen = before.where((e) => e.$2.bottom <= strip.top).toList();
      expect(seen.length, greaterThan(5));
      expect(_texts(), containsAll(seen));
      unawaited(sub.cancel());
      await _end(t);
    });
  }

  testWidgets('a tap on a found server that starts the app is not lost', (
    t,
  ) async {
    final start = _start(store: MemorySecureStore());
    await start.first(const []);
    await _show(t, start.services, FormFactor.desktop);
    await settle(t, 3);
    bool? opened;
    unawaited(
      openNewServer(t.element(_hero), 'server').then((v) => opened = v),
    );
    await t.pump();
    expect(opened, isNull, reason: 'the server services are not there yet');
    // They never come here: the tap ends after a while.
    await t.pump(const Duration(seconds: 6));
    expect(opened, isFalse);
    await _end(t);
  });

  test('frames already agreed to are not asked about again', () async {
    final start = _start(
      preferences: MemoryPreferences()
        ..values[Preferences.animeFrameSearchNotice] = 'seen',
    );
    await start.first(const []);
    expect(start.services.frameSearchNoticeSeen.value, isTrue);
  });

  testWidgets('a locked app shows the lock first, never what is under it', (
    t,
  ) async {
    final prefs = MemoryPreferences()
      ..values[Preferences.onboardingDone] = 'true'
      ..values[Preferences.profilesPickerOnStart] = 'false'
      ..values[Preferences.profilesAppLock] = 'true';
    final s = AppServices(
      library: FakeLibrary.demo(openFilms: true),
      secureStore: _HungStore(),
      preferences: prefs,
      profileStore: FakeProfiles.demo(),
      sourceManager: LateSourceManager(),
      sync: LateDeviceSync(),
      availability: LateAvailability(),
      twitchBackend: LateTwitchBackend(),
    );
    await s.initFirst();
    setSurface(t, _desktop);
    await t.pumpWidget(
      KinoluneApp(services: s, formFactor: FormFactor.desktop),
    );
    // Every frame from the first on.
    for (var i = 0; i < 6; i++) {
      expect(find.byKey(const ValueKey('profiles-app-lock')), findsOneWidget);
      await t.pump(const Duration(milliseconds: 16));
    }
    await _end(t);
  });

  testWidgets('a kid profile is a kid profile from the first frame', (t) async {
    final prefs = MemoryPreferences()
      ..values[Preferences.onboardingDone] = 'true'
      ..values[Preferences.showTwitch] = 'true'
      ..values[Preferences.profilesPickerOnStart] = 'false';
    final s = AppServices(
      library: FakeLibrary.demo(openFilms: true),
      secureStore: _HungStore(),
      preferences: prefs,
      profileStore: FakeProfiles.demo(kidActive: true),
      twitchBackend: LateTwitchBackend(),
    );
    await s.initFirst();
    expect(s.profileControl.restricted, isTrue);
    expect(s.twitchVisible, isFalse);
  });

  test('the Twitch account is not forgotten while its section opens', () async {
    final demo = FakeTwitchBackend.demo(now: DateTime(2026, 12, 23));
    final late = LateTwitchBackend();
    const cached =
        '{"user_id":"1","login":"ann","display_name":"Ann","fetched_at":1}';
    final prefs = MemoryPreferences()
      ..values[Preferences.twitchAccountProfile] = cached
      ..values[Preferences.twitchFavorites] = '[{"login":"quietkettle"}]';
    final s = AppServices(
      library: FakeLibrary.demo(),
      secureStore: _HungStore(),
      preferences: prefs,
      twitchBackend: late,
    );
    await s.initFirst();
    expect(prefs.values[Preferences.twitchAccountProfile], cached);
    // A favourite added by then does not cost the saved ones.
    unawaited(s.twitch.addFavorite(demo.channels.first));
    await Future<void>.delayed(Duration.zero);
    expect(
      prefs.values[Preferences.twitchFavorites],
      allOf(contains('quietkettle'), contains(demo.channels.first.login)),
    );
    late.attach(const LocalTwitchBackend());
    expect(s.twitch.backend, isA<LocalTwitchBackend>());
  });

  test('sync events that come right away reach the early listeners', () async {
    final sync = LateDeviceSync();
    final seen = <SyncEventKind>[];
    sync.events.listen((e) => seen.add(e.kind));
    var started = false;
    unawaited(sync.start().then((_) => started = true));
    await Future<void>.delayed(Duration.zero);
    expect(started, isFalse, reason: 'start waits for the service');
    final fake = FakeDeviceSync.demo();
    sync.attach(fake);
    fake.changeHere();
    await Future<void>.delayed(Duration.zero);
    expect(started, isTrue);
    expect(seen, contains(SyncEventKind.cloudPending));
    expect(sync.devices(), fake.devices());
  });

  test('what could not be opened is «none», nobody waits for it', () async {
    final start = _start(store: MemorySecureStore());
    await start.first(const []);
    final sources = start.sources.list();
    final families = start.servers.catalog(ItemKind.movie);
    final syncing = start.sync.start();
    start.settle();
    expect(await sources, isA<List<ManagedSource>>());
    expect((await families).titles, isEmpty);
    expect(await syncing, isFalse);
    expect(start.services.twitch.backend, isA<LocalTwitchBackend>());
    // And what did open stays.
    final other = _start(store: MemorySecureStore());
    final real = FakeSourceManager(other.library);
    other.sources.attach(real);
    other.settle();
    List<String> ids(List<ManagedSource> l) => [for (final m in l) m.id];
    expect(ids(await other.sources.list()), ids(await real.list()));
  });

  test('the question about notifications holds nothing up', () async {
    final notifier = _AskingNotifier();
    final demo = FakeTwitchBackend.demo(now: DateTime(2026, 12, 23));
    final s = AppServices(
      library: FakeLibrary.demo(),
      secureStore: MemorySecureStore(),
      preferences: MemoryPreferences()
        ..values[Preferences.onboardingDone] = 'true',
      twitchBackend: demo,
      liveNotifier: notifier,
      liveSources: (_) => _SilentLive(),
    );
    await s.initFirst();
    await s.twitch.addFavorite(demo.channels.first);
    await s.initRest();
    expect(s.joined, isTrue);
    expect(notifier.asked, 0);
    unawaited(s.initLive());
    for (var i = 0; i < 20 && notifier.asked == 0; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(notifier.asked, 1);
  });

  test('a setting made early reaches the source manager', () async {
    final late = LateSourceManager()..setSshRsaAllowed(false);
    final real = FakeSourceManager(FakeLibrary.demo());
    late.attach(real);
    expect(real.sshRsaAllowed, isFalse);
  });

  test(
    'a service that never opens costs an action seconds, not a hang',
    () async {
      final s = AppServices(
        library: FakeLibrary.demo(),
        secureStore: _HungStore(),
      );
      expect(s.joined, isTrue, reason: 'nothing to wait for in a plain app');
      await s.initFirst();
      expect(s.joined, isFalse);
      await s.waitJoined(atMost: const Duration(milliseconds: 20));
      expect(s.joined, isFalse);
    },
  );
}

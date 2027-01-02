// SPDX-License-Identifier: MPL-2.0
//
// UI-015: profiles and parental control in the app, on in-memory profiles
// (FakeProfiles: a parent with PIN 1234, a second adult, a kid profile).
// The same flow on the real core: profiles_rust_test.dart.

import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_offline.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/fakes/fake_source_files.dart';
import 'package:kinolune/files/library_upload.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/integration/player.dart' show SystemPip;
import 'package:kinolune/offline/offline_downloads.dart';
import 'package:kinolune/platform/app_menu.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/notices/in_app_notices.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/profiles/ask_on_wake.dart';
import 'package:kinolune/profiles/pin_limiter.dart';
import 'package:kinolune/profiles/pin_pad.dart' show showPinDialog;
import 'package:kinolune/profiles/profile_avatar.dart';
import 'package:kinolune/profiles/profile_controller.dart';
import 'package:kinolune/screens/about_screen.dart';
import 'package:kinolune/screens/downloads_screen.dart';
import 'package:kinolune/screens/search_screen.dart';
import 'package:kinolune/screens/settings_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sync/cloud_sync_controller.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/tv_mode/tv_input_signal.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:kinolune/widgets/second_click.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' show PlayRequest, PlayerScreen;
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

/// Preferences without the start picker (tests open the app directly).
MemoryPreferences _prefs({bool picker = false, bool empty = false}) {
  final p = MemoryPreferences();
  if (!picker) p.values[Preferences.profilesPickerOnStart] = 'false';
  if (empty) p.values[Preferences.onboardingDone] = 'true';
  return p;
}

Future<AppServices> _services({
  bool kid = false,
  bool picker = false,
  bool empty = false,
  FakeProfiles? profiles,
  MemoryPreferences? prefs,
}) => demoServices(
  empty: empty,
  preferences: prefs ?? _prefs(picker: picker, empty: empty),
  profiles: profiles ?? FakeProfiles.demo(kidActive: kid),
);

AppShellState _shell(WidgetTester t) => t.state(find.byType(AppShell));

Future<void> _open(WidgetTester t, AppServices s, {FormFactor? ff}) async {
  setSurface(t, const Size(1280, 800));
  await t.pumpWidget(testApp(s, formFactor: ff ?? FormFactor.desktop));
  await settle(t);
}

Future<void> _select(WidgetTester t, Section s) async {
  _shell(t).select(s);
  await settle(t, 6);
}

/// Taps the digits of [pin] and OK on the visible pad.
Future<void> _tapPin(WidgetTester t, String pin) async {
  for (final d in pin.split('')) {
    await t.tap(find.byKey(ValueKey('pin-key-$d')).last);
    await t.pump();
  }
  await t.tap(find.byKey(const ValueKey('pin-key-ok')).last);
  await settle(t, 4);
}

final _settingsGate = find.byKey(const ValueKey('profiles-gate-settings'));

void main() {
  setUpAll(loadAppFonts);

  group('PinAttemptLimiter', () {
    test('five free tries, then a doubling wait up to the cap', () async {
      var now = DateTime(2026, 11, 14, 12);
      final prefs = MemoryPreferences();
      final l = PinAttemptLimiter(preferences: prefs, clock: () => now);
      for (var i = 0; i < 4; i++) {
        await l.fail();
        expect(l.locked, isFalse);
      }
      expect(l.attemptsBeforeWait, 1);
      await l.fail();
      expect(l.locked, isTrue);
      expect(l.remaining, const Duration(seconds: 30));
      now = now.add(const Duration(seconds: 31));
      expect(l.locked, isFalse);
      await l.fail();
      expect(l.remaining, const Duration(minutes: 1));
      expect(l.delayAfter(7), const Duration(minutes: 2));
      expect(l.delayAfter(40), const Duration(hours: 1));

      // Kept across restarts.
      final again = PinAttemptLimiter(preferences: prefs, clock: () => now);
      await again.load();
      expect(again.failures, 6);
      expect(again.locked, isTrue);

      await again.succeed();
      expect(again.failures, 0);
      expect(again.locked, isFalse);
      expect(prefs.values[Preferences.profilesPinAttempts], isNull);
    });

    test('a stored wait longer than the cap is cut to it', () async {
      final now = DateTime(2026, 11, 14, 12);
      final prefs = MemoryPreferences()
        ..values[Preferences.profilesPinAttempts] =
            '{"failures": 9, "until": ${now.add(const Duration(days: 30)).millisecondsSinceEpoch}}';
      final l = PinAttemptLimiter(preferences: prefs, clock: () => now);
      await l.load();
      expect(l.remaining, const Duration(hours: 1));
    });
  });

  testWidgets('BUG-443: a notice waits for the lock and for who watches', (
    t,
  ) async {
    final s = await demoServices(profiles: FakeProfiles.demo());
    await _open(t, s);
    final c = s.profileControl;
    final card = find.byKey(const ValueKey('in-app-notice'));
    void post(String id) => s.notices.post(
      InAppNotice(id: id, kind: InAppNoticeKind.library, title: (_) => id),
    );

    c.askOnWake();
    await settle(t, 6);
    expect(c.pickerPending, isTrue);
    post('a film');
    await settle(t, 6);
    expect(card, findsNothing);
    // Its time does not run while nobody sees it.
    await t.pump(InAppNotice.defaultDuration * 2);
    c.dismissPicker();
    await settle(t, 6);
    expect(card, findsOneWidget);
    s.notices.clear();

    await c.setAppLock(true);
    c.onBackground();
    await settle(t, 6);
    expect(c.locked, isTrue);
    post('another film');
    await settle(t, 6);
    expect(card, findsNothing);
    await _tapPin(t, '1234');
    await settle(t, 6);
    expect(c.locked, isFalse);
    expect(card, findsOneWidget);
    s.notices.clear();
    await settle(t);
  });

  testWidgets('a profile made on another device shows without a restart', (
    t,
  ) async {
    final sync = FakeDeviceSync.demo();
    final store = FakeProfiles.demo();
    final s = await demoServices(
      preferences: _prefs(),
      profiles: store,
      sync: sync,
    );
    await s.startSync();
    await _open(t, s);
    expect(s.profileControl.all.map((p) => p.name), isNot(contains('Zoe')));
    await store.createProfile(const ProfileSettings(name: 'Zoe'));
    sync.changeElsewhere();
    await settle(t);
    expect(s.profileControl.all.map((p) => p.name), contains('Zoe'));
  });

  group('ProfileController', () {
    Matcher refused(ProfileChangeError error) =>
        isA<ProfileChangeException>().having((e) => e.error, 'error', error);

    Future<ProfileController> ctl(FakeProfiles store) async {
      final c = ProfileController(store: store, preferences: _prefs());
      await c.init();
      return c;
    }

    test('leaving a kid profile needs the parent PIN', () async {
      final c = await ctl(FakeProfiles.demo(kidActive: true));
      final sam = c.all.firstWhere((p) => p.name == 'Sam');
      final alex = c.all.firstWhere((p) => p.name == 'Alex');
      expect(c.needsFor(sam).parentPin, isTrue);
      expect(c.needsFor(sam).profilePin, isFalse);
      // The parent's own PIN is a parent PIN: asked once.
      expect(c.needsFor(alex).parentPin, isFalse);
      expect(c.needsFor(alex).profilePin, isTrue);
      expect(c.needsFor(c.active!).any, isFalse);

      expect(await c.verifyParent('0000'), PinCheck.wrong);
      expect(await c.verifyParent('1234'), PinCheck.ok);
      expect(await c.switchTo(alex, pin: '1234'), PinCheck.ok);
      expect(c.active!.name, 'Alex');
      expect(c.restricted, isFalse);
    });

    test('a kid profile needs a parent PIN, which then stays', () async {
      final store = FakeProfiles();
      final c = await ctl(store);
      expect(
        () => c.create(const ProfileSettings.kid(name: 'Mia')),
        throwsA(isA<ProfileChangeException>()),
      );
      expect(() => c.setAppLock(true), throwsA(isA<ProfileChangeException>()));
      await c.setPin(c.active!.id, '2468');
      await c.create(const ProfileSettings.kid(name: 'Mia'));
      expect(c.all.length, 2);
      // The last parent PIN is not removed while a kid profile needs it.
      expect(
        () => c.setPin(c.active!.id, null),
        throwsA(refused(ProfileChangeError.lastParentPin)),
      );
      expect(
        () => c.delete(c.active!.id),
        throwsA(isA<ProfileChangeException>()),
      );
    });

    // BUG-323: the refusal said to set the PIN that was being removed.
    test('the last parent PIN stays for a lock, and says which', () async {
      final store = FakeProfiles();
      final c = await ctl(store);
      final alex = c.active!.id;
      await c.setPin(alex, '2468');
      for (final lock in [c.setAppLock, c.setSearchLock]) {
        await lock(true);
        await expectLater(
          c.setPin(alex, null),
          throwsA(refused(ProfileChangeError.lockNeedsPin)),
        );
        // Another parent keeps the lock working.
        final kim = await c.create(const ProfileSettings(name: 'Kim'));
        await c.setPin(kim.id, '1357');
        await c.setPin(alex, null);
        await expectLater(
          c.delete(kim.id),
          throwsA(refused(ProfileChangeError.lockNeedsPin)),
        );
        await c.setPin(alex, '2468');
        await c.delete(kim.id);
        await lock(false);
      }
      await c.setPin(alex, null);
      expect(c.hasParentPin, isFalse);
    });

    test('wrong PINs are rate limited across prompts', () async {
      final c = await ctl(FakeProfiles.demo(kidActive: true));
      for (var i = 0; i < 5; i++) {
        expect(await c.unlockSettings('9999'), PinCheck.wrong);
      }
      expect(c.limiter.locked, isTrue);
      // Locked out: even the right PIN is not checked, by any prompt.
      expect(await c.unlockSettings('1234'), PinCheck.locked);
      expect(await c.unlockSearch('1234'), PinCheck.locked);
      final alex = c.all.firstWhere((p) => p.name == 'Alex');
      expect(await c.switchTo(alex, pin: '1234'), PinCheck.locked);
      expect(c.settingsLocked, isTrue);
      expect(c.active!.name, 'Mia');
    });

    test('the backoff is the library\'s: a new controller sees it', () async {
      final store = FakeProfiles.demo(kidActive: true);
      for (var i = 0; i < 5; i++) {
        expect((await store.verifyParentPin('9999')).ok, isFalse);
      }
      final c = await ctl(store);
      expect(c.limiter.failures, 5);
      expect(c.limiter.locked, isTrue);
      expect(await c.unlockSettings('1234'), PinCheck.locked);
    });

    test('the library refuses changes from a kid profile without the '
        'parent PIN', () async {
      final store = FakeProfiles.demo(kidActive: true);
      final c = await ctl(store);
      final mia = c.active!;
      final again = isA<ProfileChangeException>().having(
        (e) => e.error,
        'error',
        ProfileChangeError.parentPinAgain,
      );
      // The UI did not ask; the library refuses anyway.
      await expectLater(
        c.update(mia.id, mia.settings.copyWith(maxAge: () => null)),
        throwsA(again),
      );
      expect(c.active!.maxAge, 12);

      expect(await c.unlockSettings('1234'), PinCheck.ok);
      expect(store.elevated, isTrue);
      await c.update(mia.id, mia.settings.copyWith(name: 'Mia B'));
      expect(c.active!.name, 'Mia B');

      // Leaving Settings ends the elevation in the library too.
      c.relockSettings();
      expect(store.elevated, isFalse);
      await expectLater(c.setPin(mia.id, '1357'), throwsA(again));
      expect(c.settingsLocked, isTrue);
    });
  });

  testWidgets('a kid profile cannot open Settings without the parent PIN', (
    t,
  ) async {
    final s = await _services(kid: true);
    await _open(t, s);
    await _select(t, Section.settings);
    expect(_settingsGate, findsOneWidget);
    expect(find.byType(SettingsScreen), findsNothing);

    await _tapPin(t, '0000');
    expect(find.byKey(const ValueKey('pin-error')), findsOneWidget);
    expect(find.byType(SettingsScreen), findsNothing);

    await _tapPin(t, '1234');
    expect(_settingsGate, findsNothing);
    expect(find.byType(SettingsScreen), findsOneWidget);
    await capture(t, 'ui015-settings-unlocked');

    // Leaving Settings locks them again.
    await _select(t, Section.home);
    await _select(t, Section.settings);
    expect(_settingsGate, findsOneWidget);
    expect(find.byType(SettingsScreen), findsNothing);
  });

  testWidgets('an adult profile opens Settings without a PIN', (t) async {
    final s = await _services();
    await _open(t, s);
    await _select(t, Section.settings);
    expect(_settingsGate, findsNothing);
    expect(find.byType(SettingsScreen), findsOneWidget);
    // DSN-029: in the «Профиль» group of Settings.
    await openSettingsGroup(t, 'profile');
    expect(
      find.byKey(const ValueKey('settings-section-profiles')),
      findsOneWidget,
    );
  });

  testWidgets('wrong PINs lock the pad for a while', (t) async {
    final s = await _services(kid: true);
    await _open(t, s);
    await _select(t, Section.settings);
    for (var i = 0; i < 5; i++) {
      await _tapPin(t, '9999');
    }
    expect(find.byKey(const ValueKey('pin-locked')), findsOneWidget);
    expect(s.profileControl.limiter.locked, isTrue);
    await capture(t, 'ui015-pin-locked');
    // Keys do nothing while locked; the right PIN does not open Settings.
    await _tapPin(t, '1234');
    expect(find.byType(SettingsScreen), findsNothing);
    expect(s.profileControl.limiter.failures, 5);
  });

  testWidgets('the PIN pad works with the D-pad and the remote', (t) async {
    final s = await _services(kid: true);
    await _open(t, s);
    await _select(t, Section.settings);
    // The pad focuses "1" first; walk 1 → 2 → 3 → 6 → 5 → 4 → 7 → erase
    // → 0 → OK.
    Future<void> press(LogicalKeyboardKey k) => pressKey(t, k);
    await press(LogicalKeyboardKey.select); // 1
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.select); // 2
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.select); // 3
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.arrowLeft);
    await press(LogicalKeyboardKey.arrowLeft);
    await press(LogicalKeyboardKey.select); // 4
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.select); // OK
    await settle(t, 4);
    expect(find.byType(SettingsScreen), findsOneWidget);
  });

  testWidgets('number keys, Backspace and Enter type a PIN', (t) async {
    final s = await _services(kid: true);
    await _open(t, s);
    await _select(t, Section.settings);
    for (final k in [
      LogicalKeyboardKey.digit1,
      LogicalKeyboardKey.digit9,
      LogicalKeyboardKey.backspace,
      LogicalKeyboardKey.numpad2,
      LogicalKeyboardKey.digit3,
      LogicalKeyboardKey.digit4,
      LogicalKeyboardKey.enter,
    ]) {
      await pressKey(t, k);
    }
    expect(find.byType(SettingsScreen), findsOneWidget);
  });

  testWidgets('Streams are hidden for a kid profile by default', (t) async {
    final s = await _services(kid: true);
    await s.setShowTwitch(true);
    await _open(t, s);
    expect(_shell(t).menuSections, isNot(contains(Section.twitch)));
    expect(s.twitchVisible, isFalse);
    await _select(t, Section.twitch);
    expect(_shell(t).section, Section.home);

    // The parent allows them for this profile.
    await s.profileControl.setHideTwitch(s.profileControl.active!, false);
    await settle(t, 4);
    expect(_shell(t).menuSections, contains(Section.twitch));
  });

  testWidgets('Streams stay for an adult profile', (t) async {
    final s = await _services();
    await s.setShowTwitch(true);
    await _open(t, s);
    expect(_shell(t).menuSections, contains(Section.twitch));
  });

  testWidgets('switching to the kid profile hides Streams at once', (t) async {
    final s = await _services();
    await s.setShowTwitch(true);
    await _open(t, s);
    expect(_shell(t).menuSections, contains(Section.twitch));
    final mia = s.profileControl.all.firstWhere((p) => p.isKid);
    expect(await s.profileControl.switchTo(mia), PinCheck.ok);
    await settle(t, 6);
    expect(_shell(t).menuSections, isNot(contains(Section.twitch)));
    expect(s.profile.value?.name, 'Mia');
  });

  testWidgets('Music is hidden when the white list leaves no tracks', (
    t,
  ) async {
    // The empty library has no tracks; the kid profile white-lists folders.
    final s = await _services(kid: true, empty: true);
    await _open(t, s);
    expect(s.profileControl.musicHidden, isTrue);
    expect(_shell(t).menuSections, isNot(contains(Section.music)));
    await _select(t, Section.music);
    expect(_shell(t).section, Section.home);
  });

  testWidgets('Music stays when the chosen folders have music', (t) async {
    final s = await _services(kid: true);
    await _open(t, s);
    expect(s.profileControl.musicHidden, isFalse);
    expect(_shell(t).menuSections, contains(Section.music));
  });

  group('the others come after this device joined them (BUG-795)', () {
    const sam = ProfileSettings(name: 'Sam');

    Future<(FakeProfiles, ProfileController)> alone({
      bool picker = true,
    }) async {
      final store = FakeProfiles();
      final c = ProfileController(
        store: store,
        preferences: _prefs(picker: picker),
      );
      addTearDown(c.dispose);
      await c.init();
      expect(c.pickerPending, isFalse);
      return (store, c);
    }

    test('it asks who is watching, once', () async {
      final (store, c) = await alone();
      c.askWhenOthersCome(null);
      expect(c.pickerPending, isFalse);
      await store.createProfile(sam);
      await c.refresh();
      expect(c.pickerPending, isTrue);
      expect(await c.switchTo(c.all.last), PinCheck.ok);
      await store.createProfile(const ProfileSettings(name: 'Mia'));
      await c.refresh();
      expect(c.pickerPending, isFalse);
    });

    test('not without joining, not when the picker is off', () async {
      var (store, c) = await alone();
      await store.createProfile(sam);
      await c.refresh();
      expect(c.pickerPending, isFalse);

      (store, c) = await alone(picker: false);
      c.askWhenOthersCome(null);
      await store.createProfile(sam);
      await c.refresh();
      expect(c.pickerPending, isFalse);
    });

    test('the first round decides: nobody asks much later', () async {
      for (final several in [true, false]) {
        final sync = FakeDeviceSync.demo()
          ..cloud = const CloudSyncState(enabled: true)
          ..accountSteps = [AccountStep.joined];
        final round = Completer<String>();
        var tokens = 0;
        final cloud = CloudSyncController(
          sync: sync,
          accountId: () => 'acc-1',
          syncToken: () => tokens++ == 0 ? Future.value('svc') : round.future,
          baseUrl: () => Uri.parse('https://api.example.org'),
        );
        addTearDown(cloud.dispose);
        await cloud.load();
        expect(cloud.busy, isTrue);
        final (store, c) = await alone();
        c.askWhenOthersCome(cloud);
        await pumpEventQueue();
        if (several) await store.createProfile(sam);
        expect(c.pickerPending, isFalse);
        round.complete('svc');
        await pumpEventQueue();
        expect(c.pickerPending, several);
        if (several) continue;
        await store.createProfile(sam);
        await c.refresh();
        expect(c.pickerPending, isFalse);
      }
    });

    testWidgets('a film is not cut short', (t) async {
      final (store, c) = await alone();
      c.askWhenOthersCome(null);
      await t.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            request: const PlayRequest(uri: '/film.mkv', title: 'Film'),
            onProgress: (_, _) {},
            engineFactory: ({bool video = true}) => FakePlayerEngine(),
          ),
        ),
      );
      await settle(t, 4);
      expect(PlayerScreen.anyOpen.value, isTrue);
      await store.createProfile(sam);
      await c.refresh();
      expect(c.pickerPending, isFalse);
      await t.pumpWidget(const SizedBox());
      await settle(t, 4);
      expect(c.pickerPending, isTrue);
    });
  });

  group('a TV that wakes up (DSN-073)', () {
    var now = DateTime(2026, 12, 30, 20);

    Widget host(AppServices s, {Widget child = const SizedBox()}) => Services(
      services: s,
      child: AskOnWake(enabled: true, now: () => now, child: child),
    );

    Future<AppServices> watch(WidgetTester t) async {
      now = DateTime(2026, 12, 30, 20);
      final s = await _services();
      await t.pumpWidget(host(s));
      return s;
    }

    void press() => TvInputSignal.instance.report();

    testWidgets('asks after half an hour without the remote', (t) async {
      final s = await watch(t);
      press();
      now = now.add(const Duration(minutes: 29));
      press();
      expect(s.profileControl.pickerPending, isFalse);
      // The minutes count from the last press.
      now = now.add(const Duration(minutes: 29));
      press();
      expect(s.profileControl.pickerPending, isFalse);
      now = now.add(const Duration(minutes: 31));
      press();
      expect(s.profileControl.pickerPending, isTrue);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('not after a film, not when it is off', (t) async {
      final s = await watch(t);
      press();
      await t.pumpWidget(
        host(
          s,
          child: MaterialApp(
            home: PlayerScreen(
              request: const PlayRequest(uri: '/film.mkv', title: 'Film'),
              onProgress: (_, _) {},
              engineFactory: ({bool video = true}) => FakePlayerEngine(),
            ),
          ),
        ),
      );
      await settle(t, 4);
      expect(PlayerScreen.anyOpen.value, isTrue);
      now = now.add(const Duration(hours: 2));
      press();
      // Closed: they were here a moment ago.
      await t.pumpWidget(host(s));
      await settle(t, 4);
      expect(PlayerScreen.anyOpen.value, isFalse);
      now = now.add(const Duration(minutes: 3));
      press();
      expect(s.profileControl.pickerPending, isFalse);

      await s.profileControl.setAsksOnWake(false);
      now = now.add(const Duration(hours: 9));
      press();
      expect(s.profileControl.pickerPending, isFalse);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('the people stand where the app was, picking one goes on', (
      t,
    ) async {
      final s = await _services();
      setSurface(t, const Size(960, 540), dpr: 2);
      await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
      await settle(t);
      expect(find.byType(AppShell), findsOneWidget);
      s.profileControl.askOnWake();
      await settle(t, 10);
      final picker = find.byKey(const ValueKey('profile-picker-start'));
      expect(picker, findsOneWidget);
      await capture(t, 'dsn-073-who');
      await t.sendKeyEvent(LogicalKeyboardKey.select);
      await settle(t, 14);
      // The one who watched last has a PIN: the digits of the remote.
      expect(find.byKey(const ValueKey('pin-dialog')), findsOneWidget);
      for (final digit in const [
        LogicalKeyboardKey.digit1,
        LogicalKeyboardKey.digit2,
        LogicalKeyboardKey.digit3,
        LogicalKeyboardKey.digit4,
      ]) {
        await t.sendKeyEvent(digit);
        await t.pump();
      }
      await settle(t, 4);
      if (find.byKey(const ValueKey('pin-dialog')).evaluate().isNotEmpty) {
        await t.tap(find.byKey(const ValueKey('pin-key-ok')).last);
      }
      await settle(t, 14);
      expect(picker, findsNothing);
      expect(find.byType(AppShell), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  });

  testWidgets('who is watching at start; leaving the kid profile asks the '
      'parent PIN', (t) async {
    final s = await _services(kid: true, picker: true);
    await _open(t, s);
    expect(find.byKey(const ValueKey('profile-picker-start')), findsOneWidget);
    expect(find.byType(AppShell), findsNothing);
    await capture(t, 'ui015-picker');

    await t.tap(find.byKey(const ValueKey('profile-pick-2'))); // Sam
    await settle(t, 6);
    expect(find.byKey(const ValueKey('pin-dialog')), findsOneWidget);
    await _tapPin(t, '1234');
    expect(find.byType(AppShell), findsOneWidget);
    expect(s.profileControl.active!.name, 'Sam');
  });

  test('BUG-441: App Lock and «Who is watching?» ask one PIN once', () async {
    final s = await _services(picker: true);
    final ctl = s.profileControl;
    final own = ctl.active!;
    expect(own.hasPin, isTrue);
    expect(ctl.pickerPending, isTrue);
    expect(ctl.needsFor(own).profilePin, isTrue);

    await ctl.setAppLock(true);
    // A start with App Lock: locked first, the people behind it.
    ctl.onBackground();
    expect(ctl.locked, isTrue);
    expect(ctl.needsFor(own).profilePin, isTrue);
    expect(await ctl.unlockApp('0000'), PinCheck.wrong);
    expect(ctl.needsFor(own).profilePin, isTrue);
    expect(await ctl.unlockApp('1234'), PinCheck.ok);
    expect(ctl.pickerPending, isTrue);
    expect(ctl.needsFor(own).profilePin, isFalse);
    expect(await ctl.switchTo(own), PinCheck.ok);
    expect(ctl.pickerPending, isFalse);
    // Only that one time.
    expect(ctl.needsFor(own).profilePin, isTrue);

    ctl.askOnWake();
    expect(ctl.pickerPending, isTrue);
    expect(ctl.needsFor(own).profilePin, isTrue);
  });

  testWidgets('BUG-680: the second click of a double click on a profile does '
      'not open what comes under it', (t) async {
    final s = await _services(kid: true, picker: true);
    await _open(t, s);
    final kid = s.profileControl.profiles.firstWhere((p) => p.kid);
    await t.tap(find.byKey(ValueKey('profile-pick-${kid.id}')));
    // The page under it has just come.
    for (var i = 0; i < 40 && find.byType(AppShell).evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 20));
    }
    expect(find.byType(AppShell), findsOneWidget);
    final shell = t.state<AppShellState>(find.byType(AppShell));
    final settings = find.byKey(const ValueKey('nav-settings'));
    final before = shell.tab;
    final there = [
      for (final section in [Section.movies, Section.shows])
        find.text(section.label(lookupAppLocalizations(const Locale('en')))),
    ].firstWhere((f) => f.evaluate().isNotEmpty, orElse: () => settings);
    final at = t.getCenter(there.first);
    await t.tapAt(at);
    await t.pump(const Duration(milliseconds: 100));
    expect(shell.tab, before, reason: 'the second click');
    // Somebody who clicks after that means it.
    await t.pump(AfterClick.wait);
    await t.tapAt(at);
    await settle(t, 4);
    expect(shell.tab, isNot(before));
  });

  testWidgets('the kid picks the kid profile without a PIN', (t) async {
    final s = await _services(kid: true, picker: true);
    await _open(t, s);
    await t.tap(find.byKey(const ValueKey('profile-pick-3')));
    await settle(t, 6);
    expect(find.byKey(const ValueKey('pin-dialog')), findsNothing);
    expect(find.byType(AppShell), findsOneWidget);
  });

  // BUG-082: a kid profile with a PIN of its own is still entered without
  // one; leaving it asks for the parent PIN, on every form factor.
  for (final ff in [FormFactor.phone, FormFactor.desktop, FormFactor.tv]) {
    testWidgets('a kid profile with its own PIN is entered without it '
        '(${ff.name})', (t) async {
      final store = FakeProfiles.demo();
      await store.setProfilePin(3, '5555');
      final s = await _services(picker: true, profiles: store);
      await _open(t, s, ff: ff);
      await t.tap(find.byKey(const ValueKey('profile-pick-3')));
      await settle(t, 6);
      expect(find.byKey(const ValueKey('pin-dialog')), findsNothing);
      expect(find.byType(AppShell), findsOneWidget);
      expect(s.profileControl.active!.name, 'Mia');

      final sam = s.profileControl.all.firstWhere((p) => p.name == 'Sam');
      final needs = s.profileControl.needsFor(sam);
      expect(needs.parentPin, isTrue, reason: 'leaving needs the parent PIN');
      expect(await s.profileControl.switchTo(sam), isNot(PinCheck.ok));
      expect(s.profileControl.active!.name, 'Mia');
    });
  }

  testWidgets('App Lock asks for a PIN at start and after the background', (
    t,
  ) async {
    final prefs = _prefs()..values[Preferences.profilesAppLock] = 'true';
    final s = await _services(prefs: prefs);
    await _open(t, s);
    expect(find.byKey(const ValueKey('profiles-app-lock')), findsOneWidget);
    await capture(t, 'ui015-app-lock');
    await _tapPin(t, '1234');
    expect(find.byKey(const ValueKey('profiles-app-lock')), findsNothing);

    s.profileControl.onBackground();
    await settle(t, 4);
    expect(find.byKey(const ValueKey('profiles-app-lock')), findsOneWidget);
  });

  for (final ff in const [FormFactor.tv, FormFactor.desktop]) {
    testWidgets('BUG-742: after App Lock the focus is where it was ($ff)', (
      t,
    ) async {
      final prefs = _prefs()..values[Preferences.profilesAppLock] = 'true';
      final s = await _services(prefs: prefs);
      await _open(t, s, ff: ff);
      await _tapPin(t, '1234');
      await settle(t);
      FocusNode focus() => FocusManager.instance.primaryFocus!;
      if (ff == FormFactor.tv) {
        // A start with the lock: the remote has something to stand on.
        expect(focus(), isNot(isA<FocusScopeNode>()));
      }
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await settle(t);
      final before = focus();
      expect(before, isNot(isA<FocusScopeNode>()));

      s.profileControl.onBackground();
      await settle(t, 4);
      expect(focus().debugLabel, 'pin-key-1');
      await _tapPin(t, '1234');
      expect(focus(), before);
    });
  }

  testWidgets(
    'BUG-742: Search Lock under App Lock: the remote is in the menu',
    (t) async {
      final prefs = _prefs()
        ..values[Preferences.profilesAppLock] = 'true'
        ..values[Preferences.profilesSearchLock] = 'true';
      final s = await _services(prefs: prefs);
      await _open(t, s, ff: FormFactor.tv);
      await _tapPin(t, '1234');
      await _select(t, Section.search);
      // Inside the open Search: the PIN stands there instead once it is back.
      await _tapPin(t, '1234');
      _shell(t).enterTvPage();
      await settle(t, 4);
      s.profileControl.onBackground();
      await settle(t, 4);
      await _tapPin(t, '1234');
      await settle(t, 4);
      expect(
        find.byKey(const ValueKey('profiles-gate-search')),
        findsOneWidget,
      );
      expect(_shell(t).menuFocus[Section.search]!.hasPrimaryFocus, isTrue);
    },
  );

  // BUG-267: the iOS app switcher keeps the last frame; a Mac says
  // `inactive` when another window is clicked.
  testWidgets(
    'App Lock covers the app switcher of iOS, not a window without focus',
    (t) async {
      final ios = defaultTargetPlatform == TargetPlatform.iOS;
      final cover = find.byKey(const ValueKey('personal-privacy-cover'));
      Future<void> go(AppLifecycleState state) async {
        t.binding.handleAppLifecycleStateChanged(state);
        await settle(t, 2);
      }

      final prefs = _prefs()..values[Preferences.profilesAppLock] = 'true';
      final s = await _services(prefs: prefs);
      await _open(t, s);
      await _tapPin(t, '1234');
      await go(AppLifecycleState.inactive);
      expect(cover, ios ? findsOneWidget : findsNothing);
      await go(AppLifecycleState.resumed);
      expect(cover, findsNothing);
      // PLAY-APL-014: a film in the system's window hides nothing else.
      if (ios) {
        SystemPip.instance.active.value = true;
        addTearDown(() => SystemPip.instance.active.value = false);
        await go(AppLifecycleState.inactive);
        expect(cover, findsOneWidget);
        SystemPip.instance.active.value = false;
        await go(AppLifecycleState.resumed);
      }
      expect(find.byKey(const ValueKey('profiles-app-lock')), findsNothing);
      // The island on the Lock Screen follows the same lock.
      expect(s.remoteIsland.mayShowTitle!(), !ios);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    }),
  );

  testWidgets('without App Lock nothing covers the app', (t) async {
    final s = await _services();
    await _open(t, s);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await settle(t, 2);
    expect(find.byKey(const ValueKey('personal-privacy-cover')), findsNothing);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(t, 2);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  // BUG-267: a link that waited for the profile opens during the check.
  testWidgets('the PIN dialog closes itself, not a page opened above it', (
    t,
  ) async {
    final s = await _services();
    await _open(t, s);
    final context = t.element(find.byType(AppShell));
    const page = ValueKey('opened-above');
    bool? ok;
    unawaited(
      showPinDialog(
        context,
        title: 'PIN',
        check: (pin) async {
          unawaited(
            Navigator.of(context, rootNavigator: true).push(
              MaterialPageRoute<void>(
                builder: (_) => const Scaffold(key: page),
              ),
            ),
          );
          return PinCheck.ok;
        },
      ).then((v) => ok = v),
    );
    await settle(t, 4);
    await _tapPin(t, '1234');
    await settle(t, 6);
    expect(ok, isTrue);
    expect(find.byKey(page), findsOneWidget);
    expect(
      find.byKey(const ValueKey('pin-dialog'), skipOffstage: false),
      findsNothing,
    );
  });

  testWidgets('Search Lock asks for the parent PIN before Search', (t) async {
    final s = await _services();
    await s.profileControl.setSearchLock(true);
    s.profileControl.onBackground();
    await _open(t, s);
    await _select(t, Section.search);
    expect(find.byKey(const ValueKey('profiles-gate-search')), findsOneWidget);
    expect(find.byType(SearchScreen), findsNothing);
    await _tapPin(t, '1234');
    expect(find.byType(SearchScreen), findsOneWidget);
  });

  testWidgets('Search Lock holds once Settings are left (BUG-506)', (t) async {
    final s = await _services();
    await _open(t, s);
    await _select(t, Section.settings);
    await s.profileControl.setSearchLock(true);
    await _select(t, Section.search);
    expect(find.byKey(const ValueKey('profiles-gate-search')), findsOneWidget);
    expect(find.byType(SearchScreen), findsNothing);
  });

  testWidgets('a parent adds a kid profile in Settings', (t) async {
    final store = FakeProfiles.demo();
    final s = await _services(profiles: store);
    await _open(t, s);
    await _select(t, Section.settings);
    await openSettingsGroup(t, 'profile');
    await t.tap(find.byKey(const ValueKey('settings-profiles-manage')));
    await settle(t, 6);
    // The parent PIN first.
    expect(find.byKey(const ValueKey('pin-dialog')), findsOneWidget);
    await _tapPin(t, '1234');
    expect(find.byKey(const ValueKey('profiles-screen')), findsOneWidget);
    await capture(t, 'ui015-profiles');

    await t.tap(find.byKey(const ValueKey('profiles-add-kid')));
    await settle(t, 6);
    await t.enterText(find.byKey(const ValueKey('profile-name')), 'Leo');
    await t.pump();
    await capture(t, 'ui015-kid-editor');
    final save = find.byKey(const ValueKey('profile-save'));
    await t.ensureVisible(save);
    await settle(t, 2);
    await t.tap(save);
    await settle(t, 6);
    final leo = (await store.profiles()).firstWhere((p) => p.name == 'Leo');
    expect(leo.isKid, isTrue);
    expect(leo.maxAge, 12);
    expect(leo.hideUnrated, isTrue);
    expect(leo.restrictFolders, isTrue);
    expect(s.profileControl.hidesTwitch(leo), isTrue);
  });

  testWidgets('leaving a changed profile asks first (BUG-336)', (t) async {
    final store = FakeProfiles.demo();
    final s = await _services(profiles: store);
    await _open(t, s);
    await _select(t, Section.settings);
    await openSettingsGroup(t, 'profile');
    await t.tap(find.byKey(const ValueKey('settings-profiles-manage')));
    await settle(t, 6);
    await _tapPin(t, '1234');
    final kid = (await store.profiles()).firstWhere((p) => p.isKid);
    final editor = find.byKey(const ValueKey('profile-editor'));
    final dialog = find.byKey(const ValueKey('unsaved-dialog'));
    Future<void> edit() async {
      await t.tap(find.byKey(ValueKey('profiles-item-${kid.id}')));
      await settle(t, 6);
      expect(editor, findsOneWidget);
    }

    Future<bool> isKid() async =>
        (await store.profiles()).firstWhere((p) => p.id == kid.id).isKid;
    Future<void> toggle() async {
      final kidSwitch = find.byKey(const ValueKey('profile-kid'));
      await t.ensureVisible(kidSwitch);
      await settle(t, 2);
      await t.tap(kidSwitch);
      await settle(t, 4);
    }

    // Nothing changed: no question.
    await edit();
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 6);
    expect(dialog, findsNothing);
    expect(editor, findsNothing);

    // «Back» and Esc ask, a closed question stays on the page.
    await edit();
    await toggle();
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 6);
    expect(dialog, findsOneWidget);
    await t.tapAt(const Offset(4, 4));
    await settle(t, 6);
    expect(dialog, findsNothing);
    expect(editor, findsOneWidget);
    // The menu item of the open section is a way out too.
    await _select(t, Section.settings);
    expect(dialog, findsOneWidget);
    await t.tap(find.byKey(const ValueKey('unsaved-discard')));
    await settle(t, 6);
    expect(editor, findsNothing);
    expect(await isKid(), isTrue);

    // «Save» in the question saves and leaves; so does the page's own.
    await edit();
    await toggle();
    await t.tap(find.byType(BackButton).hitTestable());
    await settle(t, 6);
    await t.tap(find.byKey(const ValueKey('unsaved-save')));
    await settle(t, 6);
    expect(dialog, findsNothing);
    expect(editor, findsNothing);
    expect(await isKid(), isFalse);
  });

  testWidgets('a page opened from the menu bar keeps the changes of a '
      'profile (BUG-733)', (t) async {
    final store = FakeProfiles.demo();
    await _open(t, await _services(profiles: store));
    await _select(t, Section.settings);
    await openSettingsGroup(t, 'profile');
    await t.tap(find.byKey(const ValueKey('settings-profiles-manage')));
    await settle(t, 6);
    await _tapPin(t, '1234');
    final kid = (await store.profiles()).firstWhere((p) => p.isKid);
    await t.tap(find.byKey(ValueKey('profiles-item-${kid.id}')));
    await settle(t, 6);
    final kidSwitch = find.byKey(const ValueKey('profile-kid'));
    await t.ensureVisible(kidSwitch);
    await settle(t, 2);
    await t.tap(kidSwitch);
    await settle(t, 4);

    final editor = find.byKey(const ValueKey('profile-editor'));
    final dialog = find.byKey(const ValueKey('unsaved-dialog'));
    final actions = ShellMenuActions(AppMenuModel.instance);
    // Twice: still one page over the profile.
    for (var i = 0; i < 2; i++) {
      actions.openAbout();
      await settle(t, 6);
      expect(find.byType(AboutScreen), findsOneWidget);
      expect(dialog, findsNothing);
    }
    actions.back();
    await settle(t, 6);
    expect(find.byType(AboutScreen), findsNothing);
    expect(editor, findsOneWidget);

    // From another section, and the menu item of Settings over «About».
    await _select(t, Section.home);
    actions.openAbout();
    await settle(t, 6);
    await _select(t, Section.settings);
    expect(editor, findsOneWidget);
    expect(dialog, findsNothing);
    await _select(t, Section.settings);
    expect(dialog, findsOneWidget);
  });

  testWidgets('Downloads show a kid only what the kid may see, without the '
      'settings (BUG-189)', (t) async {
    final backend = FakeOfflineBackend(titles: const {});
    final s = await demoServices(
      preferences: _prefs(),
      profiles: FakeProfiles.demo(),
      files: FakeSourceFiles(),
      offline: OfflineController(backend),
    );
    final movie = (await s.library.movies().first).first;
    backend
      ..addCopy(movie.id, movie.title, 1000)
      // The fake library, as the core's, does not give a hidden item.
      ..addCopy('hidden', 'Not for kids', 1000);
    await s.offline!.refresh();
    await _open(t, s);
    expect(s.offline!.copies, hasLength(2));

    final mia = s.profileControl.all.firstWhere((p) => p.isKid);
    expect(await s.profileControl.switchTo(mia), PinCheck.ok);
    await settle(t, 6);
    expect([for (final c in s.offline!.copies) c.title], [movie.title]);
    expect(s.offline!.downloads, hasLength(2), reason: 'the queue goes on');

    final nav = t.state<NavigatorState>(find.byType(Navigator).first);
    unawaited(
      nav.push(
        MaterialPageRoute<void>(builder: (_) => const DownloadsScreen()),
      ),
    );
    await settle(t, 6);
    expect(find.text(movie.title), findsWidgets);
    expect(find.text('Not for kids'), findsNothing);
    expect(find.byKey(const ValueKey('downloads-settings')), findsNothing);
    expect(find.byType(AddToLibraryButton), findsNothing);
  });

  testWidgets('the unnamed main profile takes a limit without a name '
      '(BUG-188); the chosen colour is said (BUG-187)', (t) async {
    final s = await _services(profiles: FakeProfiles());
    await _open(t, s);
    await _select(t, Section.settings);
    await openSettingsGroup(t, 'profile');
    await t.tap(find.byKey(const ValueKey('settings-profiles-manage')));
    await settle(t, 6);
    await t.tap(find.byKey(const ValueKey('profiles-item-1')));
    await settle(t, 6);
    // BUG-630: the colour the list shows, not the one for new profiles.
    final own = find.byKey(const ValueKey('profile-avatar-color-0'));
    expect(t.widget<KFocusable>(own).selected, isTrue);
    final colour = find.byKey(const ValueKey('profile-avatar-color-3'));
    await t.tap(colour);
    await settle(t, 2);
    expect(t.widget<KFocusable>(colour).selected, isTrue);
    final save = find.byKey(const ValueKey('profile-save'));
    await t.ensureVisible(save);
    await settle(t, 2);
    await t.tap(save);
    await settle(t, 6);
    expect(save, findsNothing, reason: 'saved and closed');

    // A new one still needs a name, and says so at the field.
    await t.tap(find.byKey(const ValueKey('profiles-add')));
    await settle(t, 6);
    await t.ensureVisible(save);
    await settle(t, 2);
    await t.tap(save);
    await settle(t, 4);
    final field = find.byKey(const ValueKey('profile-name'));
    final error = find.text('Enter a name for the profile');
    expect(error, findsOneWidget);
    expect(
      t.getCenter(error).dx,
      moreOrLessEquals(t.getCenter(field).dx, epsilon: 1),
    );
  });

  testWidgets('the chosen colour stays in the row and does not move the '
      'others (BUG-480)', (t) async {
    setSurface(t, const Size(375, 667));
    var value = const AvatarRef(color: 0);
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => AvatarPicker(
              value: value,
              name: 'Mia',
              onChanged: (v) => setState(() => value = v),
            ),
          ),
        ),
      ),
    );
    Offset at(int i) =>
        t.getCenter(find.byKey(ValueKey('profile-avatar-color-$i')));
    final before = [for (var i = 0; i < 8; i++) at(i)];
    expect(before[0].dy, before[1].dy);
    await t.tap(find.byKey(const ValueKey('profile-avatar-color-3')));
    await settle(t, 4);
    expect(value.color, 3);
    expect([for (var i = 0; i < 8; i++) at(i)], before);
  });

  testWidgets('each profile has its own search history', (t) async {
    final s = await _services();
    final adultKey = s.profileControl.searchHistoryKey;
    expect(adultKey, Preferences.searchHistory);
    final mia = s.profileControl.all.firstWhere((p) => p.isKid);
    await s.profileControl.switchTo(mia);
    expect(s.profileControl.searchHistoryKey, isNot(adultKey));
  });
}

// SPDX-License-Identifier: MPL-2.0
//
// TWI-045: Settings → Devices shows where the shared Twitch sign-in is
// active and signs out on a chosen device or on all of them. BUG-045: a
// warning when Twitch kept a removed device's refresh token.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/fakes/fake_twitch_history.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/services/external_links.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/twitch/removed_device_warning.dart';
import 'package:kinolune/twitch/twitch_auth_sync.dart';
import 'package:kinolune/widgets/thing_row.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart' as core;

import 'support/test_app.dart';

final _en = lookupAppLocalizations(const Locale('en'));

Future<void> _openDevices(WidgetTester t) async {
  // DSN-029: in the «devices» group of Settings.
  await openSettingsGroup(t, 'devices');
  await t.ensureVisible(find.text(_en.devicesTitle).last);
  await settle(t, 4);
  await t.tap(find.text(_en.devicesTitle).last);
  await settle(t, 10);
}

Future<FakeTwitchAuthSync> _pump(
  WidgetTester t, {
  bool twitch = true,
  bool removedDeviceMaySignIn = false,
  bool removedDeviceTookSignIn = false,
  String? login = 'kinolune_demo',
  FakeTwitchHistory? history,
  Map<String, bool> devices = const {
    'kdemo-desktop': true,
    'kdemo-tv': true,
    'kdemo-phone': false,
  },
}) async {
  setSurface(t, const Size(1280, 1400));
  final services = await demoServices(
    twitch: history == null ? null : FakeTwitchBackend.demo(now: demoNow),
    twitchHistory: history,
  );
  if (twitch) {
    await services.preferences.write(Preferences.showTwitch, 'true');
    await services.init();
  }
  final auth = FakeTwitchAuthSync(
    thisDevice: 'kdemo-desktop',
    devices: devices,
    removedDeviceMaySignIn: removedDeviceMaySignIn,
    removedDeviceTookSignIn: removedDeviceTookSignIn,
    login: login,
  );
  twitchAuthSync.value = auth;
  addTearDown(() => twitchAuthSync.value = null);
  await t.pumpWidget(testApp(services, section: Section.settings));
  await settle(t);
  await _openDevices(t);
  return auth;
}

const _signedIn = core.CoreTwitchSharedState(
  signedInHere: true,
  offHere: false,
  shared: false,
  devices: [],
  removedDeviceMaySignIn: false,
  removedDeviceTookSignIn: false,
);

/// The core, refusing the first [failures] rounds as without a network.
class _Core implements core.CoreTwitchAuthSync {
  _Core({this.failures = 0});

  int failures;
  int rounds = 0;

  /// What [state] waits for: a sync round being written.
  Completer<core.CoreTwitchSharedState>? busy;

  @override
  Future<core.CoreTwitchSharedState> reconcile() async {
    rounds++;
    if (failures > 0) {
      failures--;
      throw const core.TwitchAuthSyncError(code: 'network', message: '');
    }
    return state();
  }

  @override
  Future<core.CoreTwitchSharedState> state() async =>
      await busy?.future ?? _signedIn;

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

Finder _row(String id) => find.byKey(ValueKey('devices-twitch-$id'));

void main() {
  setUpAll(loadAppFonts);

  testWidgets('lists where Twitch is signed in', (t) async {
    await _pump(t);
    expect(find.text(_en.devicesTwitchTitle), findsOneWidget);
    expect(
      find.text(_en.devicesTwitchAccount('kinolune_demo')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: _row('kdemo-tv'),
        matching: find.text(_en.devicesTwitchActive),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: _row('kdemo-phone'),
        matching: find.text(_en.devicesTwitchInactive),
      ),
      findsOneWidget,
    );
    // Only signed-in devices offer to sign out; this one says "here".
    expect(
      find.byKey(const ValueKey('devices-twitch-signout-kdemo-phone')),
      findsNothing,
    );
    expect(
      t
          .widget<RowButton>(
            find.byKey(const ValueKey('devices-twitch-signout-kdemo-desktop')),
          )
          .label,
      _en.devicesTwitchSignOutHere,
    );
  });

  testWidgets('signs out on the chosen device only', (t) async {
    final auth = await _pump(t);
    final button = find.byKey(
      const ValueKey('devices-twitch-signout-kdemo-tv'),
    );
    await t.ensureVisible(button);
    await t.tap(button);
    await settle(t, 4);
    expect(auth.actions, ['device:kdemo-tv']);
    expect(
      find.descendant(
        of: _row('kdemo-tv'),
        matching: find.text(_en.devicesTwitchInactive),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: _row('kdemo-desktop'),
        matching: find.text(_en.devicesTwitchActive),
      ),
      findsOneWidget,
      reason: 'this device stays signed in',
    );
  });

  testWidgets('signs out here and shows the note', (t) async {
    final auth = await _pump(t);
    final button = find.byKey(
      const ValueKey('devices-twitch-signout-kdemo-desktop'),
    );
    await t.ensureVisible(button);
    await t.tap(button);
    await settle(t, 4);
    expect(auth.actions, ['here']);
    expect(find.text(_en.devicesTwitchOffHere), findsOneWidget);
    expect(
      find.descendant(
        of: _row('kdemo-tv'),
        matching: find.text(_en.devicesTwitchActive),
      ),
      findsOneWidget,
    );
  });

  testWidgets('signs out on all devices after a confirmation', (t) async {
    final auth = await _pump(t);
    final all = find.byKey(const ValueKey('devices-twitch-signout-all'));
    await t.ensureVisible(all);
    await t.tap(all);
    await settle(t, 4);
    expect(find.text(_en.devicesTwitchSignOutAllTitle), findsOneWidget);
    await t.tap(find.text(_en.commonCancel));
    await settle(t, 4);
    expect(auth.actions, isEmpty);
    await t.ensureVisible(all);
    await t.tap(all);
    await settle(t, 4);
    await t.tap(
      find.byKey(const ValueKey('devices-twitch-signout-all-confirm')),
    );
    await settle(t, 4);
    expect(auth.actions, ['everywhere']);
    expect(find.text(_en.devicesTwitchTitle), findsNothing);
  });

  // TWI-053: the account's conversations go with an explicit sign-out
  // everywhere, said beforehand and with a way back.
  for (final undo in [false, true]) {
    testWidgets('signing out everywhere and the conversations, undo: $undo', (
      t,
    ) async {
      // Synced: gone everywhere; not synced: other devices keep theirs.
      final history = FakeTwitchHistory.demo(now: demoNow)..sync = !undo;
      final auth = await _pump(t, history: history);
      final all = find.byKey(const ValueKey('devices-twitch-signout-all'));
      await t.ensureVisible(all);
      await t.tap(all);
      await settle(t, 4);
      expect(
        find.textContaining(_en.twitchHistorySignOutWarning),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          undo
              ? _en.twitchHistoryDeleteWhereHere
              : _en.twitchHistoryDeleteWhereSynced,
        ),
        findsOneWidget,
      );
      await t.tap(
        find.byKey(const ValueKey('devices-twitch-signout-all-confirm')),
      );
      await settle(t, 6);
      expect(auth.actions, ['everywhere']);
      expect(history.forgotten, isEmpty);
      if (undo) await t.tap(find.text(_en.commonUndo));
      await t.pump(const Duration(seconds: 12));
      await settle(t);
      expect(history.forgotten.length, undo ? 0 : 1);
      if (!undo) expect(history.forgotten.single, startsWith('account:'));
    });
  }

  testWidgets('signing out of one device keeps the conversations', (t) async {
    final history = FakeTwitchHistory.demo(now: demoNow);
    await _pump(t, history: history);
    final button = find.byKey(
      const ValueKey('devices-twitch-signout-kdemo-desktop'),
    );
    await t.ensureVisible(button);
    await t.tap(button);
    await t.pump(const Duration(seconds: 12));
    await settle(t);
    expect(history.forgotten, isEmpty);
  });

  testWidgets('warns when a removed device may still sign in', (t) async {
    final warning = find.byKey(
      const ValueKey('devices-twitch-removed-device-warning'),
    );
    final auth = await _pump(t, removedDeviceMaySignIn: true);
    expect(warning, findsOneWidget);
    expect(find.text(_en.twitchRevokeRotationWarning), findsOneWidget);
    expect(
      find.byKey(const ValueKey('devices-twitch-disconnected')),
      findsNothing,
      reason: 'signing out on all devices is the way',
    );
    final all = find.byKey(const ValueKey('devices-twitch-signout-all'));
    await t.ensureVisible(all);
    await t.tap(all);
    await settle(t, 4);
    await t.tap(
      find.byKey(const ValueKey('devices-twitch-signout-all-confirm')),
    );
    await settle(t, 4);
    expect(auth.actions, ['everywhere']);
    expect(warning, findsNothing);
  });

  // Signing out here cannot end what the removed device has made its own.
  for (final login in ['kinolune_demo', null]) {
    testWidgets('a sign-in the removed device took, here: $login', (t) async {
      final opened = <Uri>[];
      final open = openExternalLink;
      openExternalLink = (url) async {
        opened.add(url);
        return true;
      };
      addTearDown(() => openExternalLink = open);
      final warning = find.byKey(
        const ValueKey('devices-twitch-removed-device-warning'),
      );
      final auth = await _pump(t, removedDeviceTookSignIn: true, login: login);
      expect(find.text(_en.twitchRemovedDeviceTook), findsOneWidget);
      expect(
        find.byKey(const ValueKey('devices-twitch-signout-all')),
        login == null ? findsNothing : findsOneWidget,
      );
      await auth.signOutEverywhere();
      await settle(t, 4);
      expect(warning, findsOneWidget, reason: 'it goes on over there');

      final connections = find.byKey(
        const ValueKey('devices-twitch-connections'),
      );
      await t.ensureVisible(connections);
      await t.tap(connections);
      await settle(t, 2);
      expect(opened.single.toString(), kTwitchConnectionsUrl);
      await t.tap(find.byKey(const ValueKey('devices-twitch-disconnected')));
      await settle(t, 4);
      expect(auth.actions, ['everywhere', 'disconnected']);
      expect(warning, findsNothing);
    });
  }

  testWidgets('a round that failed is tried again without an event', (t) async {
    final fake = _Core(failures: 2);
    final service = CoreTwitchAuthSyncService.of(fake, null, first: _signedIn);
    expect(service.state.value.signedInHere, isTrue, reason: 'from the start');
    await t.pump(const Duration(seconds: 1));
    expect(fake.rounds, 1);
    await t.pump(CoreTwitchAuthSyncService.firstRetry);
    expect(fake.rounds, 2);
    // Longer the second time.
    await t.pump(CoreTwitchAuthSyncService.firstRetry);
    expect(fake.rounds, 2);
    await t.pump(CoreTwitchAuthSyncService.firstRetry);
    expect(fake.rounds, 3);
    // It worked: nothing more is asked.
    await t.pump(const Duration(hours: 2));
    expect(fake.rounds, 3);
    service.dispose();
  });

  testWidgets('a disposed service does not try again', (t) async {
    final fake = _Core(failures: 1);
    final service = CoreTwitchAuthSyncService.of(fake, null, first: _signedIn);
    await t.pump(const Duration(seconds: 1));
    service.dispose();
    await t.pump(const Duration(hours: 1));
    expect(fake.rounds, 1);
  });

  // BUG-735: the core answers after the sync round that is being written.
  for (final disposed in [false, true]) {
    testWidgets('a late state after a failed round, disposed: $disposed', (
      t,
    ) async {
      final busy = Completer<core.CoreTwitchSharedState>();
      final fake = _Core(failures: 1)..busy = busy;
      final service = CoreTwitchAuthSyncService.of(
        fake,
        null,
        first: _signedIn,
      );
      await t.pump(const Duration(seconds: 1));
      expect(fake.rounds, 1);
      expect(service.state.value.signedInHere, isTrue);
      if (disposed) service.dispose();
      busy.complete(
        const core.CoreTwitchSharedState(
          signedInHere: false,
          offHere: true,
          shared: false,
          devices: [],
          removedDeviceMaySignIn: false,
          removedDeviceTookSignIn: false,
        ),
      );
      await t.pump();
      if (!disposed) {
        expect(service.state.value.offHere, isTrue);
        service.dispose();
      }
      await t.pump(const Duration(hours: 1));
      expect(fake.rounds, 1);
    });
  }

  test('the warning shows without a family and without a sign-in', () {
    expect(
      const TwitchSharedState(removedDeviceMaySignIn: true).visible,
      isTrue,
    );
    expect(const TwitchSharedState(login: 'someone').visible, isFalse);
  });

  testWidgets('no warning after a clean rotation', (t) async {
    await _pump(t);
    expect(
      find.byKey(const ValueKey('devices-twitch-removed-device-warning')),
      findsNothing,
    );
  });

  testWidgets('no panel while the Twitch module is off', (t) async {
    await _pump(t, twitch: false);
    expect(find.text(_en.devicesTwitchTitle), findsNothing);
  });
}

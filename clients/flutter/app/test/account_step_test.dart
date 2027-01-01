// SPDX-License-Identifier: MPL-2.0
//
// SUB-051: signed in with Kinolune+, a new device has everything at once,
// while the others are off. When the account is asked, what the person sees
// and the two things only they can say. The core's half is in
// core/crates/pa-catalog/tests/account_key.rs.
//   flutter test test/account_step_test.dart

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/sync/cloud_sync_controller.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/sync/find_devices.dart';
import 'package:kinolune/sync/own_devices_cards.dart';
import 'package:kinolune/widgets/kinolune_plus.dart';
import 'package:material_ui/material_ui.dart';

import 'support/sign_in_backend.dart';
import 'support/test_app.dart';

final en = lookupAppLocalizations(const Locale('en'));

Finder _key(String k) => find.byKey(ValueKey(k));

class _Backend extends SignInBackend {
  _Backend() {
    done = true;
  }

  @override
  Future<AccountSubscription> subscription(
    String token, {
    RequestProver? prove,
  }) async => const AccountSubscription(
    status: SubscriptionStatus.active,
    features: ['cloud_sync', 'remote_control'],
  );
}

CloudSyncController _cloud(
  DeviceSync sync, {
  Preferences? prefs,
  Duration lookAgain = const Duration(seconds: 12),
}) => CloudSyncController(
  sync: sync,
  accountId: () => 'acc-1',
  syncToken: () async => 'svc',
  baseUrl: () => Uri.parse('https://api.example.org'),
  preferences: prefs,
  lookAgain: lookAgain,
);

Widget _around(AppServices services, Widget child) => Services(
  services: services,
  child: FormFactorScope(
    formFactor: FormFactor.phone,
    child: MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: child,
    ),
  ),
);

void main() {
  group('the account is asked', () {
    test('at start, again while another device has to be opened', () async {
      final sync = FakeDeviceSync.demo()
        ..accountSteps = [
          AccountStep.waiting,
          AccountStep.waiting,
          AccountStep.joined,
          AccountStep.ready,
        ];
      final c = _cloud(sync, lookAgain: const Duration(milliseconds: 20));
      addTearDown(c.dispose);
      await c.load();
      expect(c.step, AccountStep.waiting);
      expect(c.keys, isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(c.step, AccountStep.joined);
      expect(c.keys, isTrue);
      expect(sync.accountAsked, ['step', 'step', 'step']);
    });

    test('and joined, nothing is asked or told', () async {
      final sync = FakeDeviceSync.demo()
        ..cloudNews = CloudNews.turnedOn
        ..accountSteps = [AccountStep.joined];
      final c = _cloud(sync);
      addTearDown(c.dispose);
      await c.load();
      expect(c.state.enabled, isTrue);
      expect(c.news, CloudNews.none);
      expect(c.asks, isFalse);
    });

    test('a key goes only after a yes; a no is kept', () async {
      final prefs = MemoryPreferences();
      final sync = FakeDeviceSync.demo()
        ..accountSteps = [AccountStep.ask]
        ..cloudNews = CloudNews.turnedOn;
      var c = _cloud(sync, prefs: prefs);
      await c.load();
      expect(c.asks, isTrue);
      expect(c.news, CloudNews.none, reason: 'one question at a time');
      c.later();
      await pumpEventQueue();
      expect(c.asks, isFalse);
      expect(c.news, CloudNews.turnedOn);
      c.dispose();

      c = _cloud(sync, prefs: prefs);
      await c.load();
      expect(c.step, AccountStep.ask);
      expect(c.asks, isFalse);
      expect(sync.accountAsked, isNot(contains('step agreed')));
      sync.accountSteps = [AccountStep.created, AccountStep.ready];
      await c.agree();
      expect(sync.accountAsked.last, 'step agreed');
      expect(c.keys, isTrue);
      c.dispose();
    });

    test('the switch of the account page', () async {
      final sync = FakeDeviceSync.demo()..accountSteps = [AccountStep.ready];
      final c = _cloud(sync);
      addTearDown(c.dispose);
      await c.load();
      await c.setKeys(false);
      expect((c.step, c.keys), (AccountStep.off, false));
      await c.setKeys(true);
      expect(c.keys, isTrue);
      expect(sync.accountAsked, ['step', 'keys off', 'keys on']);
    });
  });

  testWidgets('the cards of Home', (t) async {
    setSurface(t, const Size(390, 844));
    for (final (step, title, said) in [
      (AccountStep.ask, en.accountKeysAsk, 'step agreed'),
      (AccountStep.separate, en.accountMoveTitle, 'step moves'),
    ]) {
      final sync = FakeDeviceSync.demo()..accountSteps = [step];
      final c = _cloud(sync);
      await c.load();
      await t.pumpWidget(
        _around(
          await demoServices(sync: sync),
          Scaffold(
            body: ListenableBuilder(
              listenable: c,
              builder: (_, _) =>
                  c.asks ? AccountStepCard(cloud: c) : const SizedBox(),
            ),
          ),
        ),
      );
      await settle(t);
      expect(find.text(title), findsOneWidget);
      sync.accountSteps = [AccountStep.joined];
      await t.tap(_key('account-step-yes'));
      await settle(t);
      expect(sync.accountAsked.last, said);
      expect(find.text(title), findsNothing);
      c.dispose();
      await t.pumpWidget(const SizedBox());
    }
  });

  testWidgets('Home says to open the other device, until it is open', (
    t,
  ) async {
    setSurface(t, const Size(390, 844));
    final sync = FakeDeviceSync.demo()
      ..accountSteps = [AccountStep.waiting, AccountStep.joined];
    final c = _cloud(sync);
    addTearDown(() => cloudSyncOfApp.value = null);
    cloudSyncOfApp.value = c;
    await c.load();
    await t.pumpWidget(
      _around(
        await demoServices(sync: sync),
        const Scaffold(body: HomeOwnDevices()),
      ),
    );
    await settle(t);
    expect(find.text(en.findDevicesNobody), findsOneWidget);
    await t.pump(const Duration(seconds: 13));
    await settle(t);
    expect(find.text(en.findDevicesNobody), findsNothing);
    cloudSyncOfApp.value = null;
    await t.pumpWidget(const SizedBox());
    c.dispose();
  });

  testWidgets('a sign-in ends with everything here, nobody else asked', (
    t,
  ) async {
    debugKinolunePlusLaunched = true;
    addTearDown(() => debugKinolunePlusLaunched = null);
    setSurface(t, const Size(390, 844));
    for (final step in [AccountStep.joined, AccountStep.created]) {
      final sync = FakeDeviceSync(id: 'phone', name: 'Phone')
        ..accountSteps = [AccountStep.waiting, step];
      final cloud = _cloud(sync, lookAgain: const Duration(milliseconds: 400));
      final account = signInController(_Backend());
      await account.signIn(AccountProvider.google, (_) async => true);
      await t.pumpWidget(
        _around(
          await demoServices(sync: sync),
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => openFindDevices(
                  context,
                  account: account,
                  cloudSync: cloud,
                ),
                child: const Text('go'),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('go'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 350));
      expect(_key('find-devices'), findsOneWidget);
      expect(sync.accountAsked.first, 'forgive');
      for (var i = 0; i < 12; i++) {
        await t.pump(const Duration(milliseconds: 30));
        // Rounds tell their news while the page goes away.
        unawaited(cloud.setEnabled(true));
        await t.pump(const Duration(milliseconds: 70));
      }
      expect(find.text('go', skipOffstage: false), findsOneWidget);
      if (step == AccountStep.joined) {
        expect(find.text(en.findDevicesDone), findsOneWidget);
        // It is the person's own account: no «Это не моё».
        expect(_key('find-devices-not-mine'), findsNothing);
      } else {
        expect(_key('find-devices'), findsNothing);
      }
      await t.pumpWidget(const SizedBox());
      cloud.dispose();
      account.dispose();
      await t.pump(const Duration(seconds: 20));
    }
  });

  testWidgets('the first device of the account is not told it joined', (
    t,
  ) async {
    debugKinolunePlusLaunched = true;
    addTearDown(() => debugKinolunePlusLaunched = null);
    setSurface(t, const Size(390, 844));
    final sync = FakeDeviceSync(id: 'phone', name: 'Phone')
      ..onlyAccount = true
      ..accountSteps = [AccountStep.ready];
    final cloud = _cloud(sync);
    final account = signInController(_Backend());
    await account.signIn(AccountProvider.google, (_) async => true);
    await t.pumpWidget(
      _around(
        await demoServices(sync: sync),
        Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () =>
                  openFindDevices(context, account: account, cloudSync: cloud),
              child: const Text('go'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('go'));
    await settle(t);
    expect(find.text(en.findDevicesDone), findsNothing);
    expect(find.text('go'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    cloud.dispose();
    account.dispose();
  });
}

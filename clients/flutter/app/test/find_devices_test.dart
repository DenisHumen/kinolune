// SPDX-License-Identifier: MPL-2.0
//
// SUB-043 (ADR-0263): the devices of one person find each other. The new one
// signs in, looks and asks by itself; the one already in use asks «Это вы?»
// with the same four pictures, one tap lets the new one in. On a phone, a
// computer and a TV with a remote. The core's half (marks, keys, sealed
// frames) is tested in core/crates/pa-catalog/tests/own_devices.rs.
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots flutter test test/find_devices_test.dart

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/account/account_screen.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/integration/library.dart' show ProfileSettings;
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/onboarding_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/sync/cloud_sync_controller.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/sync/family_join.dart';
import 'package:kinolune/sync/find_devices.dart';
import 'package:kinolune/sync/join_notices.dart';
import 'package:kinolune/sync/join_pictures.dart';
import 'package:kinolune/sync/own_devices_cards.dart';
import 'package:kinolune/widgets/form_window.dart';
import 'package:kinolune/widgets/kinolune_plus.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_device_keys.dart';
import 'support/sign_in_backend.dart';
import 'support/test_app.dart';

final en = lookupAppLocalizations(const Locale('en'));

Finder _key(String k) => find.byKey(ValueKey(k));

const _screens = [
  ('phone', FormFactor.phone, Size(390, 844)),
  ('desktop', FormFactor.desktop, Size(1280, 800)),
  ('tv', FormFactor.tv, Size(960, 540)),
];

class _Backend extends SignInBackend implements AccountDevicesSource {
  _Backend({this.plus = false}) {
    done = true;
  }

  final bool plus;
  final removed = <String>[];

  @override
  Future<AccountSubscription> subscription(
    String token, {
    RequestProver? prove,
  }) async => plus
      ? const AccountSubscription(
          status: SubscriptionStatus.active,
          features: ['cloud_sync', 'remote_control'],
        )
      : const AccountSubscription();

  @override
  Future<List<String>> devices(String token) async => ['here', 'a', 'b'];

  @override
  Future<void> removeDevice(String token, String id) async => removed.add(id);
}

/// BUG-679: an account that has as many devices as it can have.
class _Full extends _Backend implements AccountSessionsSource {
  _Full({this.why = const AccountException('device_limit')})
    : super(plus: true);

  final AccountException why;

  @override
  Future<RegisteredDevice> registerDevice(
    String token, {
    required String publicKey,
    String? platform,
    required RequestProver prove,
  }) async {
    if (removed.isEmpty) throw why;
    return const RegisteredDevice(id: 'here', thumbprint: 'thumb');
  }

  @override
  Future<List<AccountDevice>> accountDevices(String token) async => [
    for (final id in ['old', 'pc'])
      if (!removed.contains(id)) AccountDevice(id: id, platform: 'linux'),
  ];

  @override
  Future<void> signOutEverywhere(String token) async {}
}

Future<AccountController> _full(_Full backend) async {
  final c = AccountController(
    backend: backend,
    store: MemorySecureStore(),
    entitlements: MemoryEntitlements(),
    deviceKeys: FakeDeviceKeys(),
  );
  expect(await c.signIn(AccountProvider.google, (_) async => true), isTrue);
  return c;
}

Future<AccountController> _signedIn([_Backend? backend]) async {
  final c = signInController(backend ?? _Backend());
  expect(await c.signIn(AccountProvider.google, (_) async => true), isTrue);
  return c;
}

/// The person's computer and the new device in one network.
({FakeDeviceSync pc, FakeDeviceSync laptop}) _home({
  SyncDeviceKind kind = SyncDeviceKind.desktop,
}) {
  final lan = FakeSyncLan();
  FakeDeviceSync device(String id, String name, SyncDeviceKind kind) =>
      FakeDeviceSync(id: id, name: name, kind: kind, lan: lan)..pictured = true;
  return (
    pc: device('pc', 'PC', SyncDeviceKind.desktop)..accountId = 'acc-1',
    laptop: device('laptop', 'MacBook Air', kind),
  );
}

Future<AppServices> _services(
  DeviceSync sync, {
  bool kid = false,
  String? locale,
}) => demoServices(
  sync: sync,
  preferences: MemoryPreferences()
    ..values.addAll({
      Preferences.profilesPickerOnStart: 'false',
      Preferences.locale: ?locale,
    }),
  profiles: kid ? FakeProfiles.demo(kidActive: true) : null,
);

/// The app with the page of the search over Home.
Future<void> _open(
  WidgetTester t,
  AppServices services,
  AccountController account, {
  FormFactor form = FormFactor.desktop,
  VoidCallback? onWatch,
  CloudSyncController? cloudSync,
}) async {
  await t.pumpWidget(testApp(services, formFactor: form));
  await settle(t);
  unawaited(
    openFindDevices(
      t.element(find.byType(Navigator).first).navigator,
      account: account,
      cloudSync: cloudSync,
      onWatch: onWatch,
    ),
  );
  await settle(t);
}

extension on Element {
  BuildContext get navigator {
    BuildContext? found;
    void visit(Element e) {
      if (found != null) return;
      if (e.widget is Scaffold || e.widget is Focus) {
        found = e;
        return;
      }
      e.visitChildren(visit);
    }

    visitChildren(visit);
    return found!;
  }
}

bool _focused(Finder f) {
  final ctx = FocusManager.instance.primaryFocus?.context;
  if (ctx == null || f.evaluate().isEmpty) return false;
  final el = f.evaluate().single;
  if (ctx == el) return true;
  var hit = false;
  ctx.visitAncestorElements((e) {
    hit = e == el;
    return !hit;
  });
  return hit;
}

List<int> _shown(WidgetTester t) =>
    t.widget<JoinPictures>(find.byType(JoinPictures)).ids;

void main() {
  setUpAll(loadAppFonts);

  test('the pictures are the same in every build', () {
    // Part of the protocol: the other device may run another version.
    expect(joinPictureSet.map((p) => p.$1).join(' '), _order);
    expect({for (final p in joinPictureSet) p.$2}, hasLength(64));
    for (final code in ['en', 'ru', 'uk']) {
      final l = lookupAppLocalizations(Locale(code));
      final names = {for (final p in joinPictureSet) l.joinPictureName(p.$1)};
      expect(names, hasLength(64), reason: code);
      expect(names, isNot(contains('?')), reason: code);
    }
  });

  for (final (name, form, size) in _screens) {
    testWidgets('$name: a new device is let in after one tap elsewhere', (
      t,
    ) async {
      final (:pc, :laptop) = _home(
        kind: switch (form) {
          FormFactor.phone => SyncDeviceKind.phone,
          FormFactor.tv => SyncDeviceKind.tv,
          _ => SyncDeviceKind.desktop,
        },
      );
      final services = await _services(laptop);
      setSurface(t, size);
      var watched = 0;
      await _open(
        t,
        services,
        await _signedIn(),
        form: form,
        onWatch: () => watched++,
      );
      // Nobody pressed anything here: it asked by itself.
      expect(_key('find-devices-asking'), findsOneWidget);
      expect(find.text(en.findDevicesConfirmOn('PC')), findsOneWidget);
      expect(_shown(t), pc.requests.single.pictures);
      await capture(t, 'sub-043-asking-$name');
      if (form == FormFactor.tv) {
        expect(_focused(_key('find-devices-cancel')), isTrue);
      }

      await pc.joinAllow(pc.requests.single.id);
      await settle(t);
      expect(_key('find-devices-done'), findsOneWidget);
      expect(laptop.paired, isTrue);
      expect(_key('find-devices-not-mine'), findsOneWidget);
      await capture(t, 'sub-043-done-$name');
      if (form == FormFactor.tv) {
        expect(_focused(_key('find-devices-watch')), isTrue);
        await t.sendKeyEvent(LogicalKeyboardKey.select);
      } else {
        await t.tap(_key('find-devices-watch'));
      }
      await settle(t);
      expect(find.byType(FindDevicesPage), findsNothing);
      expect(watched, 1);
      expect(t.takeException(), isNull);
    });

    testWidgets('$name: «Это вы?» with the same pictures', (t) async {
      final (:pc, :laptop) = _home();
      final services = await _services(pc);
      setSurface(t, size);
      await t.pumpWidget(testApp(services, formFactor: form));
      await settle(t);
      await laptop.setAccount('acc-1');
      await laptop.findOwn();
      final now = await laptop.findOwnStep(Duration.zero);
      await settle(t);
      expect(_key('family-join-dialog'), findsOneWidget);
      expect(find.text(en.familyJoinNew('MacBook Air')), findsOneWidget);
      expect(_shown(t), now.pictures);
      await capture(t, 'sub-043-question-$name');
      final yes = _key('family-join-allow');
      if (form == FormFactor.tv) {
        // A stray OK does not let a stranger in.
        expect(_focused(_key('family-join-decline')), isTrue);
        await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await t.pump();
        if (!_focused(yes)) await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await t.pump();
        expect(_focused(yes), isTrue);
        await t.sendKeyEvent(LogicalKeyboardKey.select);
      } else {
        await t.tap(yes);
      }
      await settle(t);
      expect(laptop.paired && pc.paired, isTrue);
      expect(_key('family-join-dialog'), findsNothing);
    });
  }

  testWidgets('nobody answers: what to do, then no other devices', (t) async {
    final alone = FakeDeviceSync(id: 'phone', name: 'Phone');
    final services = await _services(alone);
    setSurface(t, const Size(390, 844));
    await _open(t, services, await _signedIn(), form: FormFactor.phone);
    expect(_key('find-devices-looking'), findsOneWidget);
    await t.pump(const Duration(seconds: 15));
    await settle(t);
    expect(find.text(en.findDevicesNobody), findsOneWidget);
    expect(find.text(en.findDevicesNobodyHome), findsOneWidget);
    // It goes on looking.
    expect(alone.finding, isTrue);
    await t.tap(_key('find-devices-no-others'));
    await settle(t);
    expect(find.text(en.findDevicesAloneNo), findsOneWidget);
    expect(alone.finding, isFalse);
    await capture(t, 'sub-043-alone-phone');
    await t.tap(_key('find-devices-fresh'));
    await settle(t);
    expect(find.byType(FindDevicesPage), findsNothing);
  });

  for (final (name, form, size) in _screens) {
    testWidgets(
      '$name: an account without a place says so and goes on (BUG-679)',
      (t) async {
        final backend = _Full();
        final services = await _services(
          FakeDeviceSync(id: 'new', name: 'New'),
        );
        setSurface(t, size, dpr: form == FormFactor.tv ? 2 : 1);
        await _open(t, services, await _full(backend), form: form);
        expect(find.text(en.findDevicesFull), findsOneWidget);
        expect(_key('find-devices-looking'), findsNothing);
        await capture(t, 'bug-679-$name');
        await t.tap(_key('find-devices-list'));
        await settle(t);
        // The list itself is checked in account_devices_test.dart.
        backend.removed.add('old');
        await t.state<NavigatorState>(find.byType(Navigator).last).maybePop();
        await settle(t);
        expect(find.text(en.findDevicesFull), findsNothing);
        expect(_key('find-devices-looking'), findsOneWidget);
      },
    );
  }

  testWidgets('too many new devices lately: later, or at home (BUG-679)', (
    t,
  ) async {
    final services = await _services(FakeDeviceSync(id: 'new', name: 'New'));
    setSurface(t, const Size(390, 844));
    await _open(
      t,
      services,
      await _full(
        _Full(
          why: const AccountException(
            'rate_limited',
            AccountController.deviceRotationLimit,
          ),
        ),
      ),
      form: FormFactor.phone,
    );
    expect(find.text(en.findDevicesTooOftenHint), findsOneWidget);
    expect(_key('find-devices-list'), findsNothing);
  });

  testWidgets('somebody comes after a while; leaving ends the search', (
    t,
  ) async {
    final (:pc, :laptop) = _home();
    pc
      ..accountId = null
      ..available = false;
    final services = await _services(laptop);
    setSurface(t, const Size(1280, 800));
    await _open(t, services, await _signedIn(_Backend(plus: true)));
    await t.pump(const Duration(seconds: 15));
    await settle(t);
    // With Kinolune+ it can be anywhere.
    expect(find.text(en.findDevicesNobodyPlus), findsOneWidget);
    pc.available = true;
    await pc.setAccount('acc-1');
    await settle(t);
    expect(_key('find-devices-asking'), findsOneWidget);
    await t.tap(_key('find-devices-cancel'));
    await settle(t);
    expect(laptop.finding, isFalse);
    expect(pc.requests, isEmpty);
  });

  // BUG-721: a computer of somebody else nearby hid the advice, and the page
  // searched for ever.
  testWidgets('the account waits for its other device: it says so at once', (
    t,
  ) async {
    final (:pc, :laptop) = _home(kind: SyncDeviceKind.phone);
    pc
      ..accountId = null
      ..pictured = false;
    laptop
      ..pictured = false
      ..accountSteps = [AccountStep.waiting];
    final cloud = _cloud(laptop, MemoryPreferences());
    addTearDown(cloud.dispose);
    final services = await _services(laptop);
    setSurface(t, const Size(390, 844));
    await _open(
      t,
      services,
      await _signedIn(_Backend(plus: true)),
      form: FormFactor.phone,
      cloudSync: cloud,
    );
    await t.pump(const Duration(seconds: 5));
    await settle(t);
    expect(find.text(en.findDevicesNobody), findsOneWidget);
    expect(find.text(en.findDevicesNobodyPlus), findsOneWidget);
    expect(_key('find-devices-near'), findsNothing);
    await capture(t, 'bug-721-waits-phone');
    await t.tap(_key('find-devices-skip'));
    await settle(t);
  });

  // BUG-488: the version of the computer knows no account yet, and nothing
  // but «Open Kinolune on your other device» was said while it was open.
  testWidgets('a device that does not say whose it is lets in by the code', (
    t,
  ) async {
    final (:pc, :laptop) = _home(kind: SyncDeviceKind.phone);
    pc
      ..accountId = null
      ..pictured = false;
    laptop.pictured = false;
    final services = await _services(laptop);
    setSurface(t, const Size(390, 844));
    await _open(t, services, await _signedIn(), form: FormFactor.phone);
    await t.pump(const Duration(seconds: 5));
    await settle(t);
    expect(_key('find-devices-near'), findsOneWidget);
    expect(find.textContaining('PC'), findsOneWidget);
    await capture(t, 'bug-488-near-phone');
    await t.tap(find.text(en.familyJoinOfferAction));
    await settle(t);
    // It stays there while the other one is being answered.
    await t.pump(const Duration(seconds: 20));
    await settle(t);
    expect(_key('family-join-my-code'), findsOneWidget);
    await pc.joinAllow(pc.requests.single.id);
    await t.pump(const Duration(seconds: 5));
    await settle(t);
    expect(_key('find-devices-done'), findsOneWidget);
    expect(laptop.paired && pc.paired, isTrue);
  });

  testWidgets('away from home the new device has to say yes, too', (t) async {
    final (:pc, :laptop) = _home();
    pc.elsewhere = true;
    final services = await _services(laptop);
    setSurface(t, const Size(960, 540));
    await _open(
      t,
      services,
      await _signedIn(_Backend(plus: true)),
      form: FormFactor.tv,
    );
    expect(find.text(en.findDevicesIsYours('PC')), findsOneWidget);
    expect(_focused(_key('find-devices-no')), isTrue);
    await capture(t, 'sub-043-confirm-tv');
    // The other side alone does not decide.
    await pc.joinAllow(pc.requests.single.id);
    await settle(t);
    expect(laptop.paired, isFalse);
    await t.tap(_key('find-devices-yes'));
    await settle(t);
    expect(_key('find-devices-done'), findsOneWidget);
    expect(laptop.paired, isTrue);
    // It has just been asked.
    expect(_key('find-devices-not-mine'), findsNothing);
  });

  testWidgets('at home a device with sources has to say yes, too', (t) async {
    final (:pc, :laptop) = _home();
    laptop.ownSources = true;
    final services = await _services(laptop);
    setSurface(t, const Size(1280, 800));
    await _open(t, services, await _signedIn(_Backend(plus: true)));
    expect(_key('find-devices-confirm'), findsOneWidget);
    await pc.joinAllow(pc.requests.single.id);
    await settle(t);
    expect(laptop.paired, isFalse);
    await t.tap(_key('find-devices-yes'));
    await settle(t);
    expect(_key('find-devices-done'), findsOneWidget);
    expect(laptop.paired, isTrue);
  });

  testWidgets('two groups of one person: one is chosen', (t) async {
    final (:pc, :laptop) = _home();
    final tv = FakeDeviceSync(id: 'tv', name: 'Old TV', lan: pc.lan)
      ..accountId = 'acc-1';
    final services = await _services(laptop);
    setSurface(t, const Size(390, 844));
    await _open(t, services, await _signedIn(), form: FormFactor.phone);
    expect(find.text(en.findDevicesChoose), findsOneWidget);
    expect(pc.requests.isEmpty && tv.requests.isEmpty, isTrue);
    await capture(t, 'sub-043-choose-phone');
    await t.tap(_key('find-devices-${pc.offeredFamilyId}'));
    await settle(t);
    expect(pc.requests, hasLength(1));
    expect(tv.requests, isEmpty);
  });

  testWidgets('«Нет» there: said here, asked again', (t) async {
    final (:pc, :laptop) = _home();
    final services = await _services(laptop);
    setSurface(t, const Size(390, 844));
    await _open(t, services, await _signedIn(), form: FormFactor.phone);
    await pc.joinDecline(pc.requests.single.id);
    await settle(t);
    expect(find.text(en.findDevicesRefused), findsOneWidget);
    await pc.forgiveDevice('laptop');
    await t.tap(_key('find-devices-again'));
    await settle(t);
    expect(_key('find-devices-asking'), findsOneWidget);
  });

  testWidgets('«Это не моё» leaves again', (t) async {
    final (:pc, :laptop) = _home();
    final services = await _services(laptop);
    setSurface(t, const Size(1280, 800));
    await _open(t, services, await _signedIn());
    await pc.joinAllow(pc.requests.single.id);
    await settle(t);
    await t.tap(_key('find-devices-not-mine'));
    await settle(t);
    await t.tap(_key('find-devices-leave'));
    await settle(t);
    expect(laptop.paired, isFalse);
    expect(find.byType(FindDevicesPage), findsNothing);
  });

  testWidgets('a sign-in goes straight on to the search', (t) async {
    final (:pc, :laptop) = _home();
    final services = await _services(laptop);
    setSurface(t, const Size(390, 844));
    final account = signInController(_Backend());
    await t.pumpWidget(testApp(services, formFactor: FormFactor.phone));
    await settle(t);
    unawaited(
      Navigator.of(t.element(find.byType(Navigator).first).navigator).push(
        MaterialPageRoute<void>(
          builder: (_) => AccountScreen(controller: account),
        ),
      ),
    );
    await settle(t);
    unawaited(account.signIn(AccountProvider.google, (_) async => true));
    await settle(t);
    expect(find.byType(FindDevicesPage), findsOneWidget);
    expect(pc.requests, hasLength(1));
    expect(laptop.accountId, 'acc-1');
    // Left, it can be opened again from the page of the account.
    await t.tap(_key('find-devices-cancel'));
    await settle(t);
    expect(pc.requests, isEmpty);
    await t.tap(_key('account-find-devices'));
    await settle(t);
    expect(pc.requests, hasLength(1));
  });

  testWidgets('with other devices already a sign-in opens nothing', (t) async {
    final services = await _services(FakeDeviceSync.demo());
    setSurface(t, const Size(1280, 800));
    final account = signInController(_Backend());
    await t.pumpWidget(testApp(services));
    await settle(t);
    unawaited(
      Navigator.of(t.element(find.byType(Navigator).first).navigator).push(
        MaterialPageRoute<void>(
          builder: (_) => AccountScreen(controller: account),
        ),
      ),
    );
    await settle(t);
    unawaited(account.signIn(AccountProvider.google, (_) async => true));
    await settle(t);
    expect(_key('account-signed-in'), findsOneWidget);
    expect(find.byType(FindDevicesPage), findsNothing);
  });

  for (final (name, form, size) in _screens) {
    testWidgets('$name: the first run has a way in for a second device', (
      t,
    ) async {
      debugKinolunePlusLaunched = true;
      addTearDown(() => debugKinolunePlusLaunched = null);
      final services = await demoServices(
        empty: true,
        sync: FakeDeviceSync(id: 'new', name: 'New'),
        preferences: MemoryPreferences(),
      );
      expect(services.onboardingPending, isTrue);
      setSurface(t, size);
      await t.pumpWidget(testApp(services, formFactor: form));
      await settle(t, 20);
      final have = _key('onboarding-have-devices');
      expect(have, findsOneWidget);
      expect(_key('onboarding-next'), findsOneWidget);
      expect(t.takeException(), isNull);
      await capture(t, 'sub-043-welcome-$name');
      await t.ensureVisible(have);
      await t.tap(have);
      await settle(t);
      expect(find.byType(AccountScreen), findsOneWidget);
    });
  }

  // ------------------------------------------------- the other devices

  testWidgets('a child is not asked, the parent is', (t) async {
    final (:pc, :laptop) = _home();
    final services = await _services(pc, kid: true);
    setSurface(t, const Size(1280, 800));
    await t.pumpWidget(testApp(services));
    await settle(t);
    await laptop.setAccount('acc-1');
    await laptop.findOwn();
    await laptop.findOwnStep(Duration.zero);
    await settle(t);
    expect(_key('family-join-kid'), findsOneWidget);
    expect(_key('family-join-allow'), findsNothing);
    expect(find.byType(JoinPictures), findsNothing);
    await t.tap(_key('family-join-kid-ok'));
    await settle(t);
    expect(_key('family-join-kid'), findsNothing);
    expect(pc.requests, hasLength(1));
    // A grown-up takes over: the question is there now.
    final profiles = services.profileControl;
    final parent = profiles.all.firstWhere((p) => !p.isKid);
    await profiles.switchTo(parent, pin: '1234');
    await settle(t);
    expect(profiles.restricted, isFalse);
    expect(_key('family-join-dialog'), findsOneWidget);
  });

  Future<void> host(
    WidgetTester t,
    AppServices services,
    AccountController account,
  ) async {
    final navigator = GlobalKey<NavigatorState>();
    await t.pumpWidget(testApp(services));
    await settle(t);
    await t.pumpWidget(
      Services(
        services: services,
        child: FormFactorScope(
          formFactor: FormFactor.desktop,
          child: MaterialApp(
            navigatorKey: navigator,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => FamilyJoinHost(
              sync: services.sync,
              navigatorKey: navigator,
              account: () => account,
              child: child!,
            ),
            home: const Scaffold(),
          ),
        ),
      ),
    );
    await settle(t);
  }

  testWidgets('«Нет, не я»: the stranger goes from the account', (t) async {
    final (:pc, :laptop) = _home();
    laptop.elsewhere = true;
    final backend = _Backend(plus: true);
    final services = await _services(pc);
    setSurface(t, const Size(1280, 800));
    await host(t, services, await _signedIn(backend));
    await laptop.setAccount('acc-1');
    await laptop.findOwn();
    await laptop.findOwnStep(Duration.zero);
    await settle(t);
    await t.tap(_key('family-join-decline'));
    await settle(t);
    expect(find.text(en.familyJoinKeptOut('MacBook Air')), findsOneWidget);
    expect(backend.removed, ['backend-laptop']);
    expect(pc.refused.single.name, 'MacBook Air');
    expect(laptop.paired, isFalse);
    await t.tap(_key('family-kept-out-ok'));
    await settle(t);
    expect(_key('family-kept-out'), findsNothing);
  });

  testWidgets('«Watch» before the other people came: asked when they do '
      '(BUG-795)', (t) async {
    final store = FakeProfiles();
    final services = await demoServices(
      sync: FakeDeviceSync.demo(),
      preferences: MemoryPreferences(),
      profiles: store,
    );
    setSurface(t, const Size(390, 844));
    await t.pumpWidget(testApp(services, formFactor: FormFactor.phone));
    await settle(t);
    unawaited(
      openJoined(
        t.element(find.byType(Navigator).first).navigator,
        onWatch: () {},
      ),
    );
    await settle(t);
    await t.tap(_key('find-devices-watch'));
    await settle(t);
    expect(_key('profile-picker-start'), findsNothing);
    await store.createProfile(const ProfileSettings(name: 'Sam'));
    await services.arrivedForTest();
    await settle(t);
    expect(_key('profile-picker-start'), findsOneWidget);
  });

  testWidgets('the setup opened again leaves Home where it is (BUG-707)', (
    t,
  ) async {
    final services = await demoServices();
    setSurface(t, const Size(1280, 800));
    await t.pumpWidget(testApp(services));
    await settle(t);
    final nav = t.state<NavigatorState>(find.byType(Navigator).first);
    final home = find.byType(AppShell);
    expect(home, findsOneWidget);
    unawaited(openOnboarding(t.element(home)));
    await settle(t, 12);
    final setup = t.widget<OnboardingScreen>(find.byType(OnboardingScreen));
    // «Смотреть» on the page of the devices: to the first page, then done.
    nav.popUntil((r) => r.isFirst);
    setup.onFinish();
    await settle(t, 12);
    expect(find.byType(OnboardingScreen), findsNothing);
    expect(home, findsOneWidget);
    expect(t.takeException(), isNull);

    // Finished by itself, it still closes.
    unawaited(openOnboarding(t.element(home)));
    await settle(t, 12);
    t.widget<OnboardingScreen>(find.byType(OnboardingScreen)).onFinish();
    await settle(t, 12);
    expect(find.byType(OnboardingScreen), findsNothing);
    expect(home, findsOneWidget);
  });

  testWidgets('«Watch» in the setup opened from Settings goes Home (BUG-707)', (
    t,
  ) async {
    final services = await demoServices();
    setSurface(t, const Size(1280, 800));
    await t.pumpWidget(testApp(services, section: Section.settings));
    await settle(t);
    final shell = t.state<AppShellState>(find.byType(AppShell));
    for (final (watch, section) in [
      (false, Section.settings),
      (true, Section.home),
    ]) {
      expect(shell.section, Section.settings);
      unawaited(
        openOnboarding(shell.navigatorOf(Section.settings)!.overlay!.context),
      );
      await settle(t, 12);
      final setup = t.widget<OnboardingScreen>(find.byType(OnboardingScreen));
      (watch ? setup.onWatch! : setup.onFinish)();
      await settle(t, 12);
      expect(find.byType(OnboardingScreen), findsNothing);
      expect(shell.section, section);
    }
  });

  testWidgets('BUG-748: the last button of the setup opens Home, also from '
      'Settings', (t) async {
    final services = await demoServices();
    setSurface(t, const Size(1280, 800));
    await t.pumpWidget(testApp(services, section: Section.settings));
    await settle(t);
    final shell = t.state<AppShellState>(find.byType(AppShell));
    unawaited(
      openOnboarding(
        shell.navigatorOf(Section.settings)!.overlay!.context,
        step: OnboardingStep.done,
      ),
    );
    await settle(t, 12);
    await t.tap(find.byKey(const ValueKey('onboarding-next')));
    await settle(t, 12);
    expect(find.byType(OnboardingScreen), findsNothing);
    expect(shell.section, Section.home);
  });

  testWidgets('several new devices are one window (BUG-706)', (t) async {
    final (:pc, laptop: _) = _home();
    final services = await _services(pc);
    pc.fresh.addAll([
      for (final (id, name, kind) in const [
        ('a', 'Phone', SyncDeviceKind.phone),
        ('b', 'Tablet', SyncDeviceKind.tablet),
        ('c', 'Laptop', SyncDeviceKind.desktop),
      ])
        NewFamilyDevice(
          deviceId: id,
          name: name,
          kind: kind,
          letInBy: id == 'a' ? 'TV' : null,
        ),
    ]);
    setSurface(t, const Size(1280, 800));
    await t.pumpWidget(testApp(services));
    await settle(t);
    expect(find.text(en.familyJoinedNewsMany(3)), findsOneWidget);
    // On the screen is told: a restart does not bring it again.
    expect(pc.fresh, isEmpty);
    for (final name in ['Phone', 'Tablet', 'Laptop']) {
      expect(find.text(name), findsOneWidget);
    }
    expect(find.text(en.familyJoinedNewsBy('TV')), findsOneWidget);
    await capture(t, 'bug-706-news-desktop');
    // One of them is a stranger; the others stay.
    await t.tap(_key('family-not-me-b'));
    await settle(t);
    await t.tap(_key('family-new-device-remove'));
    await settle(t);
    expect(find.text('Tablet'), findsNothing);
    expect(find.text('Phone'), findsOneWidget);
    await t.tap(_key('family-new-device-ok'));
    await settle(t);
    expect(pc.fresh, isEmpty);
    expect(_key('family-new-devices'), findsNothing);
    expect(_key('family-new-device'), findsNothing);
  });

  testWidgets('a device let in elsewhere is told of once', (t) async {
    final (:pc, laptop: _) = _home();
    final services = await _services(pc);
    pc.fresh.addAll(const [
      NewFamilyDevice(
        deviceId: 'a',
        name: 'Phone',
        kind: SyncDeviceKind.phone,
        letInBy: 'TV',
      ),
    ]);
    setSurface(t, const Size(1280, 800));
    await t.pumpWidget(testApp(services));
    await settle(t);
    expect(find.text(en.familyJoinedNews('Phone')), findsOneWidget);
    // On the screen is told: a restart does not bring it again.
    expect(pc.fresh, isEmpty);
    expect(find.text(en.familyJoinedNewsBy('TV')), findsOneWidget);
    await capture(t, 'sub-043-news-desktop');
    await t.tap(_key('family-new-device-ok'));
    await settle(t);
    // Another one later; this one is a stranger.
    pc.comes(
      const NewFamilyDevice(
        deviceId: 'b',
        name: 'Tablet',
        kind: SyncDeviceKind.tablet,
        // The account itself (BUG-723): not a device of that name.
        letInBy: 'Kinolune+',
      ),
    );
    await settle(t);
    expect(find.text(en.familyJoinedNews('Tablet')), findsOneWidget);
    expect(find.text(en.familyJoinedNewsAccount), findsOneWidget);
    await t.tap(_key('family-new-device-not-me'));
    await settle(t);
    await t.tap(_key('family-new-device-remove'));
    await settle(t);
    expect(pc.fresh, isEmpty);
    expect(_key('family-new-device'), findsNothing);
  });

  testWidgets('news that came out of sight waits for the app', (t) async {
    final (:pc, laptop: _) = _home();
    final services = await _services(pc);
    setSurface(t, const Size(1280, 800));
    await t.pumpWidget(testApp(services));
    await settle(t);
    addTearDown(
      () => t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
    );
    t.binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    pc.comes(
      const NewFamilyDevice(
        deviceId: 'a',
        name: 'Phone',
        kind: SyncDeviceKind.phone,
      ),
    );
    await t.pump(const Duration(seconds: 1));
    // Nobody has seen it.
    expect(pc.fresh, hasLength(1));
    t.binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(t);
    expect(find.text(en.familyJoinedNews('Phone')), findsOneWidget);
    expect(pc.fresh, isEmpty);
  });

  testWidgets('a source the others removed goes here, or stays', (t) async {
    final pc = FakeDeviceSync.demo();
    final services = await _services(pc);
    final ids = <String>[];
    // The second name is the app's own, kept in Ukrainian (BUG-484).
    final uk = lookupAppLocalizations(const Locale('uk'));
    for (final name in ['NAS', uk.filesStorageDevice]) {
      final s = await services.sourceManager.create(
        SourceDraft(type: SourceType.smb, name: name, address: 'smb://x/$name'),
      );
      ids.add(s.id);
      pc.left.add((sourceId: s.id, name: name));
    }
    await services.refreshSources();
    setSurface(t, const Size(1280, 900));
    await t.pumpWidget(testApp(services));
    await settle(t);
    expect(find.text(en.familyLeftSource('NAS')), findsOneWidget);
    await capture(t, 'sub-043-left-desktop');
    await showClearOfBar(t, _key('home-left-keep'));
    await t.tap(_key('home-left-keep'));
    await settle(t);
    expect(pc.kept, [ids.first]);
    expect(
      find.text(en.familyLeftSource(en.filesStorageDevice)),
      findsOneWidget,
    );
    await showClearOfBar(t, _key('home-left-remove'));
    await t.tap(_key('home-left-remove'));
    pc.left.clear();
    await settle(t);
    expect(services.managedSource(ids.last), isNull);
    expect(services.managedSource(ids.first), isNotNull);
    expect(find.byKey(const ValueKey('home-left-source')), findsNothing);
  });

  testWidgets('cloud sync that went on by itself is said with a switch', (
    t,
  ) async {
    for (final (news, off) in [
      (CloudNews.turnedOn, false),
      (CloudNews.ask, false),
      (CloudNews.turnedOn, true),
    ]) {
      final sync = FakeDeviceSync.demo()..cloudNews = news;
      final prefs = MemoryPreferences();
      final c = _cloud(sync, prefs);
      await c.load();
      expect(c.news, news);
      // Asked about, nothing is sent yet.
      expect(sync.cloud.enabled, news == CloudNews.turnedOn);
      final services = await _services(sync);
      setSurface(t, const Size(390, 844));
      await t.pumpWidget(
        Services(
          services: services,
          child: FormFactorScope(
            formFactor: FormFactor.phone,
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: ListenableBuilder(
                  listenable: c,
                  builder: (_, _) => c.news == CloudNews.none
                      ? const SizedBox()
                      : CloudNewsCard(cloud: c),
                ),
              ),
            ),
          ),
        ),
      );
      await settle(t);
      expect(find.text(en.cloudNewsTitle), findsOneWidget);
      await t.tap(off ? find.byType(FormSwitch) : _key('cloud-news-ok'));
      await settle(t);
      expect(_key('cloud-news'), findsNothing);
      expect(c.state.enabled, !off);
      expect(prefs.values[Preferences.cloudNewsUnread], isNull);
      c.dispose();
      await t.pumpWidget(const SizedBox());
    }
  });

  testWidgets('signed out, the card goes; what is not known is not promised '
      '(BUG-757)', (t) async {
    final sync = FakeDeviceSync.demo()
      ..cloudNews = CloudNews.turnedOn
      ..accountSteps = [AccountStep.removed];
    String? account = 'acc-1';
    final c = CloudSyncController(
      sync: sync,
      accountId: () => account,
      syncToken: () async => 'svc',
      baseUrl: () => Uri.parse('https://api.example.org'),
      allowed: () => true,
    );
    await c.load();
    expect(c.news, CloudNews.turnedOn);
    expect((c.keys, c.noKeys), (false, false));
    final services = await _services(sync);
    await t.pumpWidget(
      Services(
        services: services,
        child: FormFactorScope(
          formFactor: FormFactor.phone,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(body: CloudNewsCard(cloud: c)),
          ),
        ),
      ),
    );
    await settle(t);
    expect(find.text(en.cloudNewsTitle), findsOneWidget);
    expect(find.text(en.cloudNewsBody), findsNothing);
    account = null;
    expect(c.news, CloudNews.none);
    await t.pumpWidget(const SizedBox());
    c.dispose();
  });

  test('what was not read is said after the next start', () async {
    final prefs = MemoryPreferences();
    final sync = FakeDeviceSync.demo()..cloudNews = CloudNews.turnedOn;
    final first = _cloud(sync, prefs);
    await first.load();
    first.dispose();
    final second = _cloud(sync, prefs);
    await second.load();
    expect(second.news, CloudNews.turnedOn);
    await second.newsRead();
    second.dispose();
    final third = _cloud(sync, prefs);
    await third.load();
    expect(third.news, CloudNews.none);
    third.dispose();
  });

  test('without Kinolune+ or an account nothing goes on or out', () async {
    final sync = FakeDeviceSync.demo()..cloudNews = CloudNews.turnedOn;
    final posted = <String>[];
    var allowed = false;
    String? account = 'acc-1';
    final c = CloudSyncController(
      sync: sync,
      accountId: () => account,
      syncToken: () async => 'svc',
      baseUrl: () => Uri.parse('https://api.example.org'),
      allowed: () => allowed,
      postJoin: (body) async => posted.add(body),
    );
    addTearDown(c.dispose);
    await c.load();
    expect(sync.cloudAsked, isEmpty);
    sync.sendJoinAway('{"frame":{}}');
    await pumpEventQueue();
    expect(posted, isEmpty);
    allowed = true;
    sync.sendJoinAway('{"frame":{"step":"ask"}}');
    await pumpEventQueue();
    expect(posted, ['{"frame":{"step":"ask"}}']);
    account = null;
    sync.sendJoinAway('{"frame":{}}');
    await pumpEventQueue();
    expect(posted, hasLength(1));
  });

  test('the stream is open without a family only while it looks', () async {
    final sync = FakeDeviceSync(id: 'new', name: 'New');
    final opened = <String?>[];
    late StreamController<CloudEvent> stream;
    final c = CloudSyncController(
      sync: sync,
      accountId: () => 'acc-1',
      syncToken: () async => 'svc',
      baseUrl: () => Uri.parse('https://api.example.org'),
      postJoin: (_) async {},
      events: ({peer}) {
        opened.add(peer);
        return (stream = StreamController<CloudEvent>()).stream;
      },
    );
    addTearDown(c.dispose);
    await c.load();
    expect(sync.accountId, 'acc-1');
    expect(opened, isEmpty);
    c.searching = true;
    expect(opened, ['new']);
    final lines = SyncEventLines()..take('event: join');
    stream.add(lines.take('data: {"frame":{}}')!);
    await pumpEventQueue();
    expect(sync.joinFrames, ['{"frame":{}}']);
    c.searching = false;
    expect(stream.hasListener, isFalse);
  });

  test('the other devices are signed out, this one stays', () async {
    final backend = _Backend();
    final c = await _signedIn(backend);
    // Without its own id it would sign itself out: nothing happens.
    expect(await c.signOutOthers(), isFalse);
    expect(backend.removed, isEmpty);
  });

  test('a system notification only behind other windows, once', () async {
    final (:pc, :laptop) = _home();
    var front = true, adult = true;
    final told = <String>[];
    final notices = JoinNotices(
      sync: pc,
      inFront: () => front,
      mayTell: () => adult,
      showRequest: (r) async => told.add('ask ${r.name}'),
      showNews: (d) async => told.add('new ${d.name}'),
    )..start();
    addTearDown(notices.stop);
    Future<void> ask() async {
      await laptop.joinAsk(pc.offeredFamilyId);
      await pumpEventQueue();
    }

    await ask();
    front = false;
    adult = false;
    await ask();
    expect(told, isEmpty);
    adult = true;
    await ask();
    pc.emitJoinRequests();
    await pumpEventQueue();
    expect(told, ['ask MacBook Air']);
    // It ran out, the device asks anew (BUG-652).
    await ask();
    expect(told, ['ask MacBook Air', 'ask MacBook Air']);
  });

  // ------------------------------------------- languages, large text

  for (final locale in ['ru', 'uk', 'en-XA']) {
    for (final (name, form, size) in _screens) {
      testWidgets('$locale $name: every state fits', (t) async {
        final (:pc, :laptop) = _home();
        pc.elsewhere = true;
        final services = await _services(laptop, locale: locale);
        setSurface(t, size);
        t.platformDispatcher.textScaleFactorTestValue = form == FormFactor.tv
            ? 1.3
            : 2;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        await _open(
          t,
          services,
          await _signedIn(_Backend(plus: true)),
          form: form,
        );
        expect(_key('find-devices-confirm'), findsOneWidget);
        expect(t.takeException(), isNull);
        await t.ensureVisible(_key('find-devices-yes'));
        await t.tap(_key('find-devices-yes'));
        await settle(t);
        expect(_key('find-devices-asking'), findsOneWidget);
        await pc.joinAllow(pc.requests.single.id);
        await settle(t);
        expect(_key('find-devices-done'), findsOneWidget);
        expect(t.takeException(), isNull);
      });
    }
  }
}

CloudSyncController _cloud(FakeDeviceSync sync, MemoryPreferences prefs) =>
    CloudSyncController(
      sync: sync,
      accountId: () => 'acc-1',
      syncToken: () async => 'svc',
      baseUrl: () => Uri.parse('https://api.example.org'),
      preferences: prefs,
    );

const _order =
    'moon anchor key sun star cloud umbrella lightning flower '
    'tree paw sailboat plane car bicycle train rocket cake '
    'cup pizza icecream burger fish egg house castle watch '
    'camera piano note headphones book brush scissors wrench hammer '
    'bulb flame drop snowflake mountains padlock envelope chair bed '
    'bath backpack diamond heart trophy ball die puzzle robot '
    'rabbit beetle flag hanger scales piggybank globe hourglass bell '
    'tractor';

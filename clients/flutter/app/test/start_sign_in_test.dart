// SPDX-License-Identifier: MPL-2.0
//
// BUG-488: Apple and Google come first on the first run and on a Home
// without films; the ways without an account stand below them.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/account/account_screen.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/sync/find_devices.dart';
import 'package:kinolune/widgets/kinolune_plus.dart';
import 'package:material_ui/material_ui.dart';

import 'support/sign_in_backend.dart';
import 'support/test_app.dart';

const _screens = [
  ('phone', FormFactor.phone, Size(390, 844)),
  ('phone-small', FormFactor.phone, Size(375, 667)),
  ('desktop', FormFactor.desktop, Size(1280, 800)),
  ('desktop-small', FormFactor.desktop, Size(900, 600)),
];

Finder _key(String key) => find.byKey(ValueKey(key));

Future<AccountController> _start(
  WidgetTester t,
  FormFactor form,
  Size size, {
  required bool firstRun,
  bool signedIn = false,
  FakeSyncLan? lan,
  SignInBackend? backend,
}) async {
  debugKinolunePlusLaunched = true;
  addTearDown(() => debugKinolunePlusLaunched = null);
  final account = AccountController(
    backend: backend ?? (SignInBackend()..done = signedIn),
    store: MemorySecureStore(),
    entitlements: MemoryEntitlements(),
  );
  if (signedIn) {
    await t.runAsync(
      () => account.signIn(AccountProvider.google, (_) async => true),
    );
    while (account.phase != AccountPhase.signedIn) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
    }
  }
  debugSharedAccount = account;
  addTearDown(() => debugSharedAccount = null);
  final services = await demoServices(
    empty: true,
    sync: FakeDeviceSync(id: 'new', name: 'New', lan: lan),
    preferences: MemoryPreferences(),
  );
  if (!firstRun) await services.completeOnboarding();
  setSurface(t, size);
  await t.pumpWidget(testApp(services, formFactor: form));
  await settle(t, 40);
  return account;
}

Future<void> _pressed(WidgetTester t, AccountController account) async {
  await t.ensureVisible(_key('account-sign-in-google'));
  await t.tap(_key('account-sign-in-google'));
  await settle(t, 10);
  // No second page with the same two buttons: the sign-in has begun.
  expect(find.byType(AccountScreen), findsOneWidget);
  expect(account.phase, isNot(AccountPhase.signedOut));
  expect(_key('account-signed-out'), findsNothing);
  await t.pumpWidget(const SizedBox());
  account.dispose();
  await settle(t, 2);
}

void main() {
  setUpAll(loadAppFonts);

  for (final (name, form, size) in _screens) {
    testWidgets('$name: the first run begins with Apple and Google', (t) async {
      final account = await _start(t, form, size, firstRun: true);
      final apple = t.getRect(_key('account-sign-in-apple'));
      final google = t.getRect(_key('account-sign-in-google'));
      final without = t.getRect(_key('onboarding-next'));
      expect(google.bottom, lessThan(apple.top));
      expect(apple.bottom, lessThan(without.top));
      expect(without.bottom, lessThanOrEqualTo(size.height));
      expect(find.text('Continue without an account'), findsOneWidget);
      expect(_key('onboarding-have-devices'), findsNothing);
      expect(t.takeException(), isNull);
      await capture(t, 'start-first-run-$name');
      await _pressed(t, account);
    });

    testWidgets('$name: so does a Home without films', (t) async {
      final account = await _start(t, form, size, firstRun: false);
      final apple = t.getRect(_key('account-sign-in-apple'));
      final google = t.getRect(_key('account-sign-in-google'));
      final add = t.getRect(_key('home-add-source'));
      expect(google.bottom, lessThan(apple.top));
      expect(apple.bottom, lessThan(add.top));
      expect(apple.bottom, lessThan(size.height));
      expect(find.text('Without an account'), findsOneWidget);
      expect(_key('home-find-sources'), findsOneWidget);
      expect(t.takeException(), isNull);
      await capture(t, 'start-home-$name');
      await _pressed(t, account);
    });
  }

  for (final (name, form, size) in _screens) {
    // BUG-493: an iPhone keeps the sign-in when the app is removed.
    testWidgets('$name: signed in already, the first button leads on', (
      t,
    ) async {
      final account = await _start(
        t,
        form,
        size,
        firstRun: true,
        signedIn: true,
      );
      final mine = t.getRect(_key('onboarding-my-devices'));
      final next = t.getRect(_key('onboarding-next'));
      expect(find.text('mia.lindholm@example.org'), findsOneWidget);
      expect(mine.top, lessThanOrEqualTo(next.top));
      expect(next.bottom, lessThanOrEqualTo(size.height));
      expect(_key('account-sign-in-google'), findsNothing);
      expect(_key('onboarding-have-devices'), findsNothing);
      expect(t.takeException(), isNull);
      await capture(t, 'start-known-$name');
      await t.tap(_key('onboarding-my-devices'));
      await settle(t, 10);
      expect(find.byType(FindDevicesPage), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      account.dispose();
      await settle(t, 2);
    });
  }

  // SUB-051: the first page is not shown again to whoever signed in.
  for (final (name, form, size) in _screens) {
    testWidgets('$name: nobody else has the account, the films are next', (
      t,
    ) async {
      for (final created in [true, false]) {
        final account = await _start(
          t,
          form,
          size,
          firstRun: true,
          backend: SignInBackend()
            ..done = true
            ..created = created,
        );
        await t.ensureVisible(_key('account-sign-in-google'));
        await t.tap(_key('account-sign-in-google'));
        await settle(t, 10);
        // A test has no browser to open.
        if (account.phase != AccountPhase.signedIn) {
          final ok = await t.runAsync(
            () => account.signIn(AccountProvider.google, (_) async => true),
          );
          expect(ok, isTrue);
        }
        await settle(t, 40);
        if (!created) {
          expect(find.byType(FindDevicesPage), findsOneWidget);
          await t.ensureVisible(_key('find-devices-skip'));
          await t.tap(_key('find-devices-skip'));
          await settle(t, 20);
        }
        expect(find.byType(FindDevicesPage), findsNothing);
        expect(find.byType(AccountScreen), findsNothing);
        expect(_key('onboarding-my-devices'), findsNothing);
        expect(find.text('Where are your movies?'), findsOneWidget);
        await t.pumpWidget(const SizedBox());
        account.dispose();
        await settle(t, 2);
      }
    });
  }

  // BUG-495: the page changes under the card when it is let in.
  for (final (name, form, size) in _screens) {
    testWidgets('$name: let in from the first page, the films are next', (
      t,
    ) async {
      final lan = FakeSyncLan();
      final phone = FakeDeviceSync(id: 'phone', name: 'Pixel', lan: lan);
      final account = await _start(t, form, size, firstRun: true, lan: lan);
      expect(_key('account-sign-in-google'), findsOneWidget);
      final join = _key('family-join-${phone.offeredFamilyId}');
      await t.ensureVisible(join);
      await settle(t);
      await t.tap(join);
      await settle(t);
      await phone.joinAllow(phone.requests.single.id);
      await settle(t, 20);
      expect(_key('find-devices-done'), findsOneWidget);
      expect(t.takeException(), isNull);
      await capture(t, 'start-let-in-$name');
      await t.tap(_key('find-devices-watch'));
      await settle(t, 20);
      expect(_key('onboarding-next'), findsNothing);
      expect(_key('find-devices-done'), findsNothing);
      await t.pumpWidget(const SizedBox());
      account.dispose();
      await settle(t, 2);
    });
  }

  testWidgets('a TV keeps its own pages', (t) async {
    final account = await _start(
      t,
      FormFactor.tv,
      const Size(960, 540),
      firstRun: false,
    );
    expect(_key('home-sign-in'), findsNothing);
    expect(_key('home-add-source'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    account.dispose();
    await settle(t, 2);
  });
}

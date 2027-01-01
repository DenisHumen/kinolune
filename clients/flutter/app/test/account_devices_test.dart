// SPDX-License-Identifier: MPL-2.0
//
// BUG-410: «Мои устройства» of the Kinolune account. This device first and
// marked, a lost one signed out after a question, everything at once with
// this device too; without the internet nothing changes and it is said.

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/account/account_devices_screen.dart';
import 'package:kinolune/account/account_screen.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart' show demoServices, loadAppFonts, setSurface;

final _now = DateTime(2026, 12, 29, 12);
final _account = CloudAccount.fromJson(const {
  'id': 'acc-1',
  'email': 'anna@example.org',
});

class _Backend
    implements AccountBackend, AccountDevicesSource, AccountSessionsSource {
  final calls = <String>[];
  String? fail;
  List<AccountDevice> list = [
    AccountDevice(
      id: 'phone',
      platform: 'android',
      lastSeen: _now.subtract(const Duration(days: 3)),
    ),
    AccountDevice(id: 'me', platform: 'windows', lastSeen: _now),
    const AccountDevice(id: 'old'),
  ];

  void _maybeFail() {
    if (fail case final code?) throw AccountException(code);
  }

  @override
  Future<List<AccountDevice>> accountDevices(String token) async {
    _maybeFail();
    return list;
  }

  @override
  Future<List<String>> devices(String token) async => [
    for (final d in list) d.id,
  ];

  @override
  Future<void> removeDevice(String token, String id) async {
    _maybeFail();
    calls.add('remove $id');
    list = [...list.where((d) => d.id != id)];
  }

  @override
  Future<void> signOutEverywhere(String token) async {
    _maybeFail();
    calls.add('everywhere');
  }

  @override
  Future<CloudAccount> account(String token) async => _account;

  @override
  Future<AccountSubscription> subscription(
    String token, {
    RequestProver? prove,
  }) async => AccountSubscription.none;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUpAll(loadAppFonts);
  final l = lookupAppLocalizations(const Locale('en'));
  late _Backend backend;
  late AccountController controller;

  Finder key(String k) => find.byKey(ValueKey(k));

  setUp(() async {
    backend = _Backend();
    final store = MemorySecureStore();
    await store.write(
      AccountController.sessionKey,
      jsonEncode({
        'token': 't',
        'account': _account.toJson(),
        'device_id': 'me',
      }),
    );
    controller = AccountController(
      backend: backend,
      store: store,
      entitlements: MemoryEntitlements(),
    );
    await controller.restore();
  });

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> open(
    WidgetTester t, {
    bool tv = false,
    AppServices? services,
  }) async {
    tv
        ? setSurface(t, const Size(1920, 1080), dpr: 1)
        : setSurface(t, const Size(390, 844), dpr: 2);
    final app = MaterialApp(
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: kLocalizationsDelegates,
      builder: (context, child) => FormFactorScope(
        formFactor: tv ? FormFactor.tv : FormFactor.phone,
        child: child!,
      ),
      home: const Scaffold(body: Text('before')),
    );
    await t.pumpWidget(
      services == null ? app : Services(services: services, child: app),
    );
    t
        .state<NavigatorState>(find.byType(Navigator))
        .push(
          MaterialPageRoute<void>(
            builder: (_) =>
                AccountDevicesScreen(controller: controller, now: () => _now),
          ),
        );
    await settle(t);
  }

  testWidgets('this device first, what each is and when it was seen', (
    t,
  ) async {
    await open(t);
    expect(find.text('Windows'), findsOneWidget);
    expect(find.text(l.accountDevicesThis), findsOneWidget);
    expect(find.text('Android'), findsOneWidget);
    expect(find.textContaining(l.sourcesAgoDays(3)), findsOneWidget);
    expect(find.text(l.accountDevicesUnknown), findsOneWidget);
    expect(
      t.getTopLeft(find.text('Windows')).dy,
      lessThan(t.getTopLeft(find.text('Android')).dy),
    );
    expect(key('account-device-out-me'), findsNothing);
  });

  testWidgets('this device is called by its own name', (t) async {
    final sync = FakeDeviceSync.demo();
    await open(t, services: await demoServices(sync: sync));
    expect(find.text(sync.name), findsOneWidget);
    expect(find.text('Windows'), findsNothing);
    expect(find.text('Android'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a lost phone: a question, then it is gone', (t) async {
    await open(t);
    await t.tap(key('account-device-out-phone'));
    await settle(t);
    expect(find.text(l.accountDevicesSignOutTitle('Android')), findsOneWidget);
    expect(backend.calls, isEmpty);
    await t.tap(key('account-device-confirm'));
    await settle(t);
    expect(backend.calls, ['remove phone']);
    expect(find.text('Android'), findsNothing);
    expect(controller.phase, AccountPhase.signedIn);
  });

  testWidgets('no internet: it is said and nothing changes', (t) async {
    await open(t);
    backend.fail = 'network';
    await t.tap(key('account-device-out-phone'));
    await settle(t);
    await t.tap(key('account-device-confirm'));
    await settle(t);
    expect(find.text(l.accountDevicesSignOutFailed), findsOneWidget);
    expect(find.text('Android'), findsOneWidget);
    ScaffoldMessenger.of(t.element(find.text('Android'))).clearSnackBars();
    await settle(t);
    await t.ensureVisible(key('account-everywhere'));
    await t.tap(key('account-everywhere'));
    await settle(t);
    await t.tap(key('account-everywhere-confirm'));
    await settle(t);
    expect(find.text(l.accountEverywhereFailed), findsOneWidget);
    expect(controller.phase, AccountPhase.signedIn);
  });

  testWidgets('the list not read: a way to try again', (t) async {
    backend.fail = 'network';
    await open(t);
    expect(find.text(l.accountDevicesFailed), findsOneWidget);
    backend.fail = null;
    await t.tap(key('account-devices-retry'));
    await settle(t);
    expect(find.text('Android'), findsOneWidget);
  });

  testWidgets('everywhere: this device too, and the page closes', (t) async {
    await open(t);
    await t.ensureVisible(key('account-everywhere'));
    await t.tap(key('account-everywhere'));
    await settle(t);
    await t.tap(key('account-everywhere-confirm'));
    await settle(t);
    expect(backend.calls, ['everywhere']);
    expect(controller.phase, AccountPhase.signedOut);
    expect(find.text('before'), findsOneWidget);
  });

  testWidgets('the sign-in ended elsewhere: the page closes', (t) async {
    await open(t);
    backend.fail = 'unauthorized';
    await t.tap(key('account-device-out-phone'));
    await settle(t);
    await t.tap(key('account-device-confirm'));
    await settle(t);
    expect(controller.phase, AccountPhase.signedOut);
    expect(find.text('before'), findsOneWidget);
  });

  testWidgets('tv: OK on a row asks', (t) async {
    await open(t, tv: true);
    Focus.of(t.element(find.text('Android'))).requestFocus();
    await settle(t);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(t);
    expect(find.text(l.accountDevicesSignOutTitle('Android')), findsOneWidget);
  });

  testWidgets('the page of the account leads there', (t) async {
    setSurface(t, const Size(390, 844), dpr: 2);
    await t.pumpWidget(
      MaterialApp(
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: kLocalizationsDelegates,
        home: AccountScreen(
          controller: controller,
          openUrl: (_) async => true,
          saveExport: (_, _) async => true,
        ),
      ),
    );
    await settle(t);
    await t.ensureVisible(key('account-devices'));
    await t.tap(key('account-devices'));
    await settle(t);
    expect(key('account-devices-page'), findsOneWidget);
  });
}

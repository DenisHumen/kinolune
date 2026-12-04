// SPDX-License-Identifier: MPL-2.0
//
// SUB-010: the account client against a fake backend on loopback — browser
// sign-in, subscription status into Entitlements, offline restore, export,
// sign out and account deletion.
//   flutter test test/account_backend_test.dart

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/services/secure_store.dart';

import 'support/fake_account_backend.dart';

void main() {
  late FakeAccountServer server;
  late MemorySecureStore store;
  late MemoryEntitlements entitlements;
  late List<Uri> opened;

  Future<bool> open(Uri url) async {
    opened.add(url);
    return true;
  }

  AccountController controller({AccountBackend? backend}) => AccountController(
    backend: backend ?? HttpAccountBackend(server.baseUrl),
    store: store,
    entitlements: entitlements,
  );

  setUp(() async {
    server = await FakeAccountServer.start();
    store = MemorySecureStore();
    entitlements = MemoryEntitlements();
    opened = [];
  });

  tearDown(() => server.close());

  test('only HTTPS or loopback may carry account tokens', () {
    expect(
      HttpAccountBackend.isAllowedBase(Uri.parse('https://a.example/')),
      isTrue,
    );
    expect(
      HttpAccountBackend.isAllowedBase(Uri.parse('http://127.0.0.1:9/')),
      isTrue,
    );
    expect(
      HttpAccountBackend.isAllowedBase(Uri.parse('http://localhost/')),
      isTrue,
    );
    expect(
      HttpAccountBackend.isAllowedBase(Uri.parse('http://a.example/')),
      isFalse,
    );
    expect(HttpAccountBackend.isAllowedBase(Uri.parse('')), isFalse);
  });

  test('without a backend URL accounts are unavailable', () {
    final c = AccountController(
      backend: null,
      store: store,
      entitlements: entitlements,
    );
    expect(c.phase, AccountPhase.unavailable);
  });

  test('browser sign-in, subscription into Entitlements, sign out', () async {
    final until = DateTime.now()
        .add(const Duration(days: 30))
        .millisecondsSinceEpoch;
    server.entitlement = {'plan': 'plus', 'until_ms': until};
    final c = controller();
    expect(c.phase, AccountPhase.signedOut);
    expect(await c.signIn(AccountProvider.google, open), isTrue);
    expect(
      opened.single.toString(),
      'https://accounts.example.org/sign-in/req-1',
    );
    expect(c.phase, AccountPhase.signedIn);
    expect(c.account!.label, 'viewer@example.org');
    expect(c.account!.provider, AccountProvider.google);
    expect(c.subscription.status, SubscriptionStatus.active);
    expect(c.subscription.expiresAtMs, until);
    // `plus` is the whole plan: every feature Entitlements knows.
    expect(c.allowedFeatures, entitlements.plan);
    expect(
      server.requests,
      containsAllInOrder([
        'POST v1/auth/google/browser',
        'POST v1/auth/browser/poll',
        'POST v1/auth/browser/poll',
        'GET v1/account',
        'GET v1/entitlement',
      ]),
    );
    final saved = jsonDecode((await store.read(AccountController.sessionKey))!);
    expect(saved['token'], FakeAccountServer.token);
    // The signed entitlement token is kept for offline checks (SUB-032).
    expect(saved['subscription']['token'], 'kl1.fake-entitlement');

    await c.signOut();
    expect(c.phase, AccountPhase.signedOut);
    expect(c.allowedFeatures, isEmpty);
    expect(await store.read(AccountController.sessionKey), isNull);
    expect(server.requests.last, 'POST v1/auth/logout');
  });

  test('the start brings the confirmation code for the sign-in page', () async {
    final backend = HttpAccountBackend(server.baseUrl);
    final r = await backend.startBrowserSignIn(AccountProvider.google);
    expect(r.userCode, 'BCDF-GHJK');
    expect(r.url.toString(), isNot(contains('BCDF')));
    // Anything but a short plain code never reaches the screen; without
    // one the sign-in still starts.
    for (final odd in <Object?>[
      null,
      '',
      42,
      '<b>BCDF</b>',
      'bcdf-ghjk',
      'BCDF-GHJK-LMNP-QRST',
      'BCDF GHJK',
    ]) {
      server.userCode = odd;
      final r = await backend.startBrowserSignIn(AccountProvider.apple);
      expect(r.userCode, isNull, reason: '$odd');
    }
  });

  test('a cancelled browser sign-in reports denied', () async {
    server.deny = true;
    final c = controller();
    expect(await c.signIn(AccountProvider.apple, open), isFalse);
    expect(c.phase, AccountPhase.signedOut);
    expect(c.error, 'denied');
  });

  test('no subscription grants nothing; an expired one neither', () async {
    final c = controller();
    await c.signIn(AccountProvider.google, open);
    expect(c.subscription.status, SubscriptionStatus.none);
    expect(c.allowedFeatures, isEmpty);

    server.entitlement = {'plan': 'plus', 'until_ms': 1};
    await c.refresh();
    expect(c.subscription.status, SubscriptionStatus.active);
    // The period ended long ago: Entitlements allows nothing.
    expect(c.allowedFeatures, isEmpty);

    server.entitlement = {'plan': 'free'};
    await c.refresh();
    expect(c.subscription.status, SubscriptionStatus.none);
    expect(c.allowedFeatures, isEmpty);
  });

  test('offline restore keeps the last grant until it expires', () async {
    server.entitlement = {
      'plan': 'plus',
      'until_ms': DateTime.now()
          .add(const Duration(days: 3))
          .millisecondsSinceEpoch,
    };
    await controller().signIn(AccountProvider.google, open);
    final base = server.baseUrl;
    await server.close();

    entitlements = MemoryEntitlements();
    final c = controller(backend: HttpAccountBackend(base));
    await c.restore();
    expect(c.phase, AccountPhase.signedIn);
    expect(c.offline, isTrue);
    expect(c.error, 'network');
    expect(c.allowedFeatures, entitlements.plan);
  });

  test('an ended session signs out locally', () async {
    final c = controller();
    await c.signIn(AccountProvider.google, open);
    server.tokens.clear();
    await c.refresh();
    expect(c.phase, AccountPhase.signedOut);
    expect(c.error, 'unauthorized');
    expect(await store.read(AccountController.sessionKey), isNull);
  });

  test('export returns the backend JSON', () async {
    final c = controller();
    await c.signIn(AccountProvider.google, open);
    final bytes = await c.exportData();
    final j = jsonDecode(utf8.decode(bytes!)) as Map;
    expect((j['account'] as Map)['account_id'], 'acc-1');
  });

  test('delete removes the account on the backend and resets', () async {
    server.entitlement = {'plan': 'plus'};
    server.storeSubscriptionContinues = true;
    final c = controller();
    await c.signIn(AccountProvider.google, open);
    expect(c.allowedFeatures, entitlements.plan);
    expect(await c.deleteAccount(), isTrue);
    expect(server.deleted, isTrue);
    expect(c.storeSubscriptionMayContinue, isTrue);
    expect(c.phase, AccountPhase.signedOut);
    expect(c.allowedFeatures, isEmpty);
    expect(await store.read(AccountController.sessionKey), isNull);
  });

  test('delete fails, and keeps the session, when offline', () async {
    final c = controller();
    await c.signIn(AccountProvider.google, open);
    await server.close();
    expect(await c.deleteAccount(), isFalse);
    expect(c.error, 'network');
    expect(c.phase, AccountPhase.signedIn);
  });

  test('native identity token sign-in', () async {
    final c = controller();
    expect(
      await c.signInWithIdToken(
        AccountProvider.apple,
        'fake-id-token',
      ), // gitleaks:allow
      isTrue,
    );
    expect(server.requests.first, 'POST v1/auth/apple');
    expect(c.phase, AccountPhase.signedIn);
    // The e-mail and provider come from `GET v1/account`.
    expect(c.account!.label, 'viewer@example.org');
  });

  test('malformed answers are server errors, not crashes', () {
    expect(
      () => CloudAccount.fromWire(const {'identities': []}),
      throwsA(isA<AccountException>()),
    );
    final a = CloudAccount.fromWire(const {
      'account_id': 'a',
      'identities': [],
    }, fallback: AccountProvider.apple);
    expect(a.provider, AccountProvider.apple);
    expect(a.label, 'a');
    final free = AccountSubscription.fromWire(const {'plan': 'free'});
    expect(free.status.entitles, isFalse);
    expect(free.expiresAtMs, isNull);
  });
}

// SPDX-License-Identifier: MPL-2.0
//
// SUB-033: the device key of the cloud account against a fake backend on
// loopback — registration with a proof by the new key, the entitlement
// bound to the device, a removed device, a refused proof that does not sign
// the user out, the purchase reference and claims, service tokens and a
// signed paid request.
//   flutter test test/account_device_test.dart

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:pa_purchases/pa_purchases.dart';

import 'support/fake_account_backend.dart';
import 'support/fake_device_keys.dart';

void main() {
  late FakeAccountServer server;
  late MemorySecureStore store;
  late MemoryEntitlements entitlements;
  late FakeDeviceKeys keys;

  Future<bool> open(Uri url) async => true;

  AccountController controller({
    FakeDeviceKeys? deviceKeys,
    Duration keyAgain = const Duration(seconds: 1),
    Duration askAgain = const Duration(seconds: 2),
  }) => AccountController(
    keyAgain: keyAgain,
    askAgain: askAgain,
    backend: HttpAccountBackend(server.baseUrl),
    store: store,
    entitlements: entitlements,
    deviceKeys: deviceKeys ?? keys,
    platform: 'android',
  );

  Future<AccountController> signedIn() async {
    final c = controller();
    expect(await c.signIn(AccountProvider.google, open), isTrue);
    return c;
  }

  setUp(() async {
    server = await FakeAccountServer.start();
    server.pendingPolls = 0;
    store = MemorySecureStore();
    entitlements = MemoryEntitlements();
    keys = FakeDeviceKeys();
  });

  tearDown(() => server.close());

  test('sign-in registers the device key with a proof by that key', () async {
    final c = await signedIn();
    expect(keys.keys, {'acc-1': 'pub-1'});
    expect(server.devices, {'pub-1': 'dev-1'});
    expect(c.deviceId, 'dev-1');
    expect(c.deviceError, isNull);
    // The entitlement token is fetched with the device proof (bound).
    expect(server.boundEntitlements, [true]);
    // The device survives a restart without a new registration.
    final saved = jsonDecode((await store.read(AccountController.sessionKey))!);
    expect(saved['device_id'], 'dev-1');
    final again = controller();
    await again.restore();
    expect(again.deviceId, 'dev-1');
    expect(server.requests.where((r) => r == 'POST v1/devices'), hasLength(1));
    expect(server.boundEntitlements, [true, true]);
    // Every proof was used once.
    expect(server.proofs.toSet(), hasLength(server.proofs.length));
  });

  test('a ban takes the paid features away and keeps the session', () async {
    server.entitlement = {'plan': 'plus', 'until_ms': 4102444800000};
    final c = await signedIn();
    expect(c.cloudAllowed, isTrue);
    server.ban = {'reason': 'fraud', 'since_ms': 1, 'until_ms': null};
    await c.refresh();
    expect(c.phase, AccountPhase.signedIn);
    expect(c.account?.ban?.reason, 'fraud');
    expect(c.allowedFeatures, isEmpty);
    expect(c.cloudAllowed, isFalse);
    expect(c.error, isNull, reason: 'the ban itself says it');
    // Lifted: everything is back.
    server.ban = null;
    await c.refresh();
    expect(c.cloudAllowed, isTrue);
  });

  test('a push address is registered (the backend answers 204)', () async {
    final c = await signedIn();
    await c.pushTarget('unifiedpush', 'https://push.example.org/a');
    expect(server.pushTargets, {'unifiedpush https://push.example.org/a'});
  });

  test('signing out takes the push address back first (BUG-267)', () async {
    final c = await signedIn();
    const address = 'https://push.example.org/a';
    await c.pushTarget('unifiedpush', address);
    c.beforeSignOut = () => c.pushTarget('unifiedpush', address, remove: true);
    await c.signOut();
    expect(server.pushTargets, isEmpty);
    expect(c.phase, AccountPhase.signedOut);
    // A refusal does not keep the user signed in.
    expect(await c.signIn(AccountProvider.google, open), isTrue);
    c.beforeSignOut = () async => throw const AccountException('server');
    await c.signOut();
    expect(c.phase, AccountPhase.signedOut);
  });

  test('two callers at once ask for one service token', () async {
    server.entitlement = {'plan': 'plus'};
    final c = await signedIn();
    final t = await Future.wait([
      c.serviceToken('sync'),
      c.serviceToken('sync'),
    ]);
    expect(t.first.token, t.last.token);
    expect(server.serviceTokens, hasLength(1));
  });

  test('the cloud stays readable for a while after Kinolune+', () async {
    server.entitlement = {'plan': 'free', 'read_only': true};
    final c = await signedIn();
    expect(c.allowedFeatures, isEmpty);
    expect(c.cloudAllowed, isTrue);
    final again = controller();
    await again.restore();
    expect(again.subscription.cloudReadOnly, isTrue);
  });

  test('a taken key is replaced once and registered again', () async {
    keys.keys['acc-1'] = 'pub-old';
    server.takenKeys.add('pub-old');
    final c = await signedIn();
    expect(keys.calls, containsAllInOrder(['ensure', 'rotate']));
    expect(c.deviceId, isNotNull);
    expect(server.devices.keys, [keys.keys['acc-1']]);
  });

  test('the device limit leaves the account working without a key', () async {
    server.deviceLimit = 0;
    server.entitlement = {
      'plan': 'plus',
      'until_ms': DateTime.now()
          .add(const Duration(days: 30))
          .millisecondsSinceEpoch,
    };
    final c = await signedIn();
    expect(c.phase, AccountPhase.signedIn);
    expect(c.deviceId, isNull);
    expect(c.deviceError, 'device_limit');
    expect(c.subscription.status, SubscriptionStatus.active);
    expect(server.boundEntitlements, [false]);
    expect(
      () => c.serviceToken('relay'),
      throwsA(
        isA<AccountException>().having((e) => e.code, 'code', 'not_configured'),
      ),
    );
  });

  test('a secret store failure leaves the account working', () async {
    keys.failWith = 'locked';
    final c = await signedIn();
    expect(c.phase, AccountPhase.signedIn);
    expect(c.deviceError, 'locked');
    expect(server.devices, isEmpty);
  });

  // BUG-704: a fast backend answers before the store of the keys is open.
  test('a key store that opens late is asked again after a start', () async {
    await signedIn();
    keys.failWith = 'unavailable';
    final again = controller(keyAgain: const Duration(milliseconds: 20));
    addTearDown(again.dispose);
    await again.restore();
    expect(again.deviceId, isNull);
    expect(server.boundEntitlements.last, isFalse);
    keys.failWith = null;
    while (!server.boundEntitlements.last) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(again.deviceId, 'dev-1');
    expect(again.deviceError, isNull);
  });

  // BUG-801: the period ends while the app is open, the renewed one goes on.
  test('the end of a paid period is asked about', () async {
    final c = await signedIn();
    addTearDown(c.dispose);
    int end(Duration d) => DateTime.now().add(d).millisecondsSinceEpoch;
    server.entitlement = {
      'plan': 'plus',
      'until_ms': end(const Duration(milliseconds: 300)),
    };
    await c.refresh();
    expect(c.cloudAllowed, isTrue);
    final requests = server.requests.length;
    server.entitlement = {'plan': 'plus', 'until_ms': 4102444800000};
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(server.requests, hasLength(requests));
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(server.requests.length, greaterThan(requests));
    expect(c.subscription.expiresAtMs, 4102444800000);
    // And then it is quiet.
    final after = server.requests.length;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(server.requests, hasLength(after));
  });

  test('back in the app after the period ended: asked at once', () async {
    final c = await signedIn();
    addTearDown(c.dispose);
    server.entitlement = {
      'plan': 'plus',
      'until_ms': DateTime.now()
          .add(const Duration(milliseconds: 200))
          .millisecondsSinceEpoch,
    };
    await c.refresh();
    server.entitlement = {'plan': 'plus', 'until_ms': 4102444800000};
    await c.refreshIfOlder(const Duration(minutes: 15));
    expect(c.subscription.expiresAtMs, isNot(4102444800000));
    await Future<void>.delayed(const Duration(milliseconds: 250));
    await c.refreshIfOlder(const Duration(minutes: 15));
    expect(c.subscription.expiresAtMs, 4102444800000);
  });

  // BUG-727: one lost request must not leave the phone without Kinolune+.
  group('a request lost right after the sign-in', () {
    const plus = {'plan': 'plus', 'until_ms': 4102444800000};

    int asked(String call) => server.requests.where((r) => r == call).length;

    Future<void> ready(AccountController c) async {
      final end = DateTime.now().add(const Duration(seconds: 5));
      while (c.busy || !c.cloudAllowed || c.deviceId == null) {
        if (DateTime.now().isAfter(end)) fail('nothing asked again');
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(c.error, isNull);
      expect(c.deviceError, isNull);
    }

    for (final call in [
      'GET v1/account',
      'POST v1/devices',
      'GET v1/entitlement',
    ]) {
      test('$call is made again by itself', () async {
        server
          ..entitlement = plus
          ..lost[call] = 2;
        final c = controller(askAgain: const Duration(milliseconds: 10));
        addTearDown(c.dispose);
        expect(await c.signIn(AccountProvider.google, open), isTrue);
        await ready(c);
        // And then it is quiet.
        final requests = server.requests.length;
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(server.requests, hasLength(requests));
      });

      test('$call is made again with a new network', () async {
        server
          ..entitlement = plus
          ..lost[call] = 1;
        final c = controller(askAgain: const Duration(hours: 1));
        addTearDown(c.dispose);
        expect(await c.signIn(AccountProvider.google, open), isTrue);
        c.onNetwork();
        await ready(c);
        // Nothing is missing now: a network that changes asks nothing.
        final requests = server.requests.length;
        c.onNetwork();
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(server.requests, hasLength(requests));
      });
    }

    test('an unregistered device is no fresh answer', () async {
      server
        ..entitlement = plus
        ..lost['POST v1/devices'] = 1;
      final c = controller(askAgain: const Duration(hours: 1));
      addTearDown(c.dispose);
      expect(await c.signIn(AccountProvider.google, open), isTrue);
      expect(c.deviceId, isNull);
      await c.refreshIfOlder(const Duration(minutes: 15));
      await ready(c);
    });

    test('a refusal is not asked again, a sign-out ends it', () async {
      server.deviceLimit = 0;
      final full = controller(askAgain: const Duration(milliseconds: 5));
      addTearDown(full.dispose);
      expect(await full.signIn(AccountProvider.google, open), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(asked('POST v1/devices'), 1);

      server.lost['GET v1/account'] = 1;
      await full.refresh();
      expect(full.offline, isTrue);
      await full.signOut();
      final requests = server.requests.length;
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(server.requests, hasLength(requests));
    });
  });

  test('a device removed elsewhere gets a new key on refresh', () async {
    final c = await signedIn();
    server.revokedKeys.add('pub-1');
    await c.refresh();
    expect(c.phase, AccountPhase.signedIn);
    expect(keys.keys['acc-1'], 'pub-2');
    expect(server.devices.keys, containsAll(['pub-1', 'pub-2']));
    expect(c.deviceId, server.devices['pub-2']);
    expect(server.boundEntitlements.last, isTrue);
  });

  test('a refused proof never signs the user out', () async {
    final c = await signedIn();
    server.rejectProofs = true;
    await c.refresh();
    expect(c.phase, AccountPhase.signedIn);
    expect(c.error, isNull);
    // Fell back to an unbound entitlement token.
    expect(server.boundEntitlements.last, isFalse);
    expect(await store.read(AccountController.sessionKey), isNotNull);
  });

  test('purchase binding uses the purchase reference, not the id', () async {
    final c = controller();
    expect(c.purchaseBinding, isNull);
    await c.signIn(AccountProvider.google, open);
    expect(
      c.purchaseBinding,
      const PurchaseBinding(
        accountId: 'acc-1',
        purchaseRef: '6f1c2b9e-0d4a-4c1e-9b7a-1f2e3d4c5b6a',
      ),
    );
    await c.signOut();
    expect(c.purchaseBinding, isNull);

    // A backend that names no reference: nothing to bind with.
    server.purchaseRef = null;
    final d = controller();
    await d.signIn(AccountProvider.google, open);
    expect(d.purchaseBinding, isNull);
  });

  test('a claim goes to the backend and refreshes the status', () async {
    final c = await signedIn();
    server.entitlement = {'plan': 'plus', 'until_ms': null};
    final claim = await c.claimPurchase(
      const StoreReceipt.appStore('2000000123456789'),
    );
    expect(claim?.applied, isTrue);
    expect(server.claims, [
      {'source': 'apple', 'id': '2000000123456789'},
    ]);
    expect(c.subscription.status, SubscriptionStatus.active);

    server.claimStatus = 'refused';
    final refused = await c.claimPurchase(
      const StoreReceipt.googlePlay('purchase-token'),
    );
    expect(refused?.applied, isFalse);
    // The account has Kinolune+ all the same: nothing to say.
    expect(c.purchaseNotLinked, isFalse);
  });

  test('a refused purchase is told until it is bound (BUG-732)', () async {
    final c = await signedIn();
    server
      ..claimStatus = 'refused'
      ..claimReason = 'bound to another account';
    await c.claimPurchase(const StoreReceipt.appStoreSigned('a.b.c'));
    expect(c.purchaseNotLinked, isTrue);
    await c.refresh();
    expect(c.purchaseNotLinked, isTrue);
    await c.signOut();
    expect(c.purchaseNotLinked, isFalse);

    await c.signIn(AccountProvider.google, open);
    await c.claimPurchase(const StoreReceipt.appStoreSigned('a.b.c'));
    expect(c.purchaseNotLinked, isTrue);
    server
      ..claimStatus = 'applied'
      ..claimReason = null;
    await c.claimPurchase(const StoreReceipt.appStoreSigned('a.b.c'));
    expect(c.purchaseNotLinked, isFalse);
  });

  test('every sign-in registers the device key for its new session', () async {
    final c = await signedIn();
    expect(server.sessionKeys, {FakeAccountServer.token: 'pub-1'});
    // Signing in again on the same device (here with a native sheet's
    // identity token) is a new session: it enrolls the same key again and
    // gets the same device back.
    final nonce = AccountController.newSignInNonce();
    expect(nonce, hasLength(43));
    expect(AccountController.newSignInNonce(), isNot(nonce));
    expect(
      await c.signInWithIdToken(
        AccountProvider.google,
        'id-token-1', // gitleaks:allow
        nonce: nonce,
      ),
      isTrue,
    );
    expect(server.requests.where((r) => r == 'POST v1/devices'), hasLength(2));
    expect(server.sessionKeys.values, ['pub-1', 'pub-1']);
    expect(server.devices, {'pub-1': 'dev-1'});
    expect(c.deviceId, 'dev-1');
    expect(server.boundEntitlements.last, isTrue);
    // After signing out the next sign-in registers again too.
    await c.signOut();
    expect(await c.signIn(AccountProvider.google, open), isTrue);
    expect(server.requests.where((r) => r == 'POST v1/devices'), hasLength(3));
  });

  test('an identity token is sent once: a reused one fails locally', () async {
    final c = controller();
    const idToken = 'id-token-once'; // gitleaks:allow
    expect(await c.signInWithIdToken(AccountProvider.apple, idToken), isTrue);
    await c.signOut();
    final sent = server.requests.length;
    expect(await c.signInWithIdToken(AccountProvider.apple, idToken), isFalse);
    expect(c.error, 'id_token_reused');
    expect(c.phase, AccountPhase.signedOut);
    expect(server.requests, hasLength(sent));
    // The backend refuses a repeated token as well (another app instance).
    final other = controller();
    expect(
      await other.signInWithIdToken(AccountProvider.apple, idToken),
      isFalse,
    );
    expect(other.error, 'unauthorized');
    // A fresh token from the sheet works.
    expect(
      await c.signInWithIdToken(AccountProvider.apple, 'id-token-new'),
      isTrue,
    );
  });

  test('a session bound to another key still gets the status', () async {
    final c = await signedIn();
    // The key was replaced locally after the registration: this session
    // belongs to the old one and refuses the new registration.
    keys.keys['acc-1'] = 'pub-9';
    await c.refresh();
    expect(c.phase, AccountPhase.signedIn);
    expect(c.deviceError, 'session_device_bound');
    expect(c.error, isNull);
  });

  test(
    'a claim that waits for the store notification refreshes later',
    () async {
      final c = AccountController(
        backend: HttpAccountBackend(server.baseUrl),
        store: store,
        entitlements: entitlements,
        deviceKeys: keys,
        platform: 'ios',
        claimFollowUp: const Duration(milliseconds: 50),
      );
      expect(await c.signIn(AccountProvider.apple, open), isTrue);
      server.claimStatus = 'refused';
      server.claimReason = 'signed transaction required';
      final claim = await c.claimPurchase(
        const StoreReceipt.appStore('2000000123456789'),
      );
      expect(claim?.applied, isFalse);
      expect(claim?.awaitsStoreNotification, isTrue);
      // RevenueCat's webhook binds the purchase meanwhile.
      server.entitlement = {'plan': 'plus', 'until_ms': null};
      expect(c.subscription.status, isNot(SubscriptionStatus.active));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(c.subscription.status, SubscriptionStatus.active);
      // A signed transaction goes as is (same source, the backend tells).
      server.claimStatus = 'applied';
      server.claimReason = null;
      await c.claimPurchase(const StoreReceipt.appStoreSigned('a.b.c'));
      expect(server.claims.last, {'source': 'apple', 'id': 'a.b.c'});
      c.dispose();
    },
  );

  test('a claim without an account does nothing', () async {
    final c = controller();
    expect(await c.claimPurchase(const StoreReceipt.appStore('1')), isNull);
    expect(server.claims, isEmpty);
  });

  test('service tokens and paid requests carry the device proof', () async {
    server.entitlement = {'plan': 'plus', 'until_ms': null};
    final c = await signedIn();
    final t = await c.serviceToken('relay');
    expect(t.audience, 'relay');
    // Reused while valid.
    expect(await c.serviceToken('relay'), same(t));
    expect(server.serviceTokens, hasLength(1));

    final res = await c.paidRequest(
      'relay',
      method: 'POST',
      path: 'v1/relay/session',
      body: utf8.encode('{}'),
    );
    // The fake gate let it through; the service itself is not built yet.
    expect(res.status, 501);
    expect(jsonDecode(utf8.decode(res.body))['error'], 'service_not_ready');

    // Without Kinolune+ there is no service token.
    server.entitlement = {'plan': 'free'};
    expect(
      () => c.serviceToken('sync'),
      throwsA(
        isA<AccountException>().having((e) => e.code, 'code', 'plus_required'),
      ),
    );
  });

  test('deleting the account forgets the device key', () async {
    final c = await signedIn();
    expect(await c.deleteAccount(), isTrue);
    expect(keys.keys, isEmpty);
    expect(keys.calls, contains('forget'));
  });

  test('signing out keeps the key for the next sign-in', () async {
    final c = await signedIn();
    await c.signOut();
    expect(keys.keys, {'acc-1': 'pub-1'});
    expect(c.deviceId, isNull);
    await c.signIn(AccountProvider.google, open);
    // The same key, registered again (the backend treats it as the same
    // device).
    expect(server.devices, {'pub-1': 'dev-1'});
    expect(c.deviceId, 'dev-1');
  });

  test('backend error codes map to named exceptions', () async {
    final backend = HttpAccountBackend(server.baseUrl);
    server.tokens.add(FakeAccountServer.token);
    Future<String> prove({
      required String method,
      required String path,
      required List<int> body,
      String? token,
    }) async => 'not-a-proof';
    expect(
      () => backend.registerDevice(
        FakeAccountServer.token,
        publicKey: 'pub-x',
        prove: prove,
      ),
      throwsA(
        isA<AccountException>().having((e) => e.code, 'code', 'proof_rejected'),
      ),
    );
  });
}

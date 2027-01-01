// SPDX-License-Identifier: MPL-2.0
//
// BUG-259: the cloud account over a keychain that is locked at the start or
// at a write. The session is unknown then, not absent.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/services/secure_store.dart';

import 'support/fake_account_backend.dart';
import 'support/locking_secure_store.dart';

void main() {
  late FakeAccountServer server;
  late LockingSecureStore store;

  AccountController controller() => AccountController(
    backend: HttpAccountBackend(server.baseUrl),
    store: store,
    entitlements: MemoryEntitlements(),
  );

  Future<bool> signIn(AccountController c) =>
      c.signIn(AccountProvider.google, (_) async => true);

  setUp(() async {
    server = await FakeAccountServer.start();
    server.pendingPolls = 0;
    store = LockingSecureStore();
  });

  tearDown(() => server.close());

  test('started on a locked iPhone: signed in once in front', () async {
    expect(await signIn(controller()), isTrue);
    final kept = store.values[AccountController.sessionKey];
    expect(kept, isNotNull);

    store.locked = true;
    final c = controller();
    await c.restore();
    expect(c.phase, AccountPhase.signedOut);
    expect(store.values[AccountController.sessionKey], kept);
    var known = false;
    unawaited(c.restored().then((_) => known = true));

    // Whoever waits for the session is not told "no account".
    await pumpEventQueue();
    expect(known, isFalse);

    store.locked = false;
    await Future.wait([c.cameToFront(), c.cameToFront()]);
    await pumpEventQueue();
    expect(known, isTrue);
    expect(c.phase, AccountPhase.signedIn);
    expect(c.account?.id, 'acc-1');
    expect(c.error, isNull);
  });

  // BUG-494: a busy device just started; nobody opens the app anew.
  test('a keychain that was too slow is asked again by itself', () async {
    expect(await signIn(controller()), isTrue);
    final slow = _SlowStore(store.values, timeouts: 2);
    final c = AccountController(
      backend: HttpAccountBackend(server.baseUrl),
      store: slow,
      entitlements: MemoryEntitlements(),
      readAgain: const Duration(milliseconds: 40),
    );
    addTearDown(c.dispose);
    await c.restore();
    expect(c.phase, AccountPhase.signedOut);
    // It holds nobody up meanwhile.
    await c.restored();
    while (c.phase != AccountPhase.signedIn) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    // The session is asked about at the server, too.
    await c.restored();
    expect(slow.timeouts, 0);
    expect(c.error, isNull);
  });

  test('a keychain that refuses in front does not hold the waiters', () async {
    store.locked = true;
    final c = controller();
    await c.restore();
    await c.cameToFront();
    await c.restored();
    expect(c.phase, AccountPhase.signedOut);
    // And the next time still asks.
    store.locked = false;
    final other = controller();
    await signIn(other);
    await c.cameToFront();
    expect(c.phase, AccountPhase.signedIn);
  });

  test('a failure that is no lock holds nobody', () async {
    // It can come with the app in front: no return to the front follows.
    expect(await signIn(controller()), isTrue);
    store
      ..locked = true
      ..code = 'timeout';
    final c = controller();
    await c.restore();
    await c.restored();
    expect(c.phase, AccountPhase.signedOut);
    store.locked = false;
    await c.cameToFront();
    expect(c.phase, AccountPhase.signedIn);
  });

  // BUG-494: Deny on a Mac.
  test('a denied session is asked for again only by Sign in', () async {
    expect(await signIn(controller()), isTrue);
    store
      ..locked = true
      ..code = 'denied';
    final c = controller();
    await c.restore();
    await c.restored();
    expect(c.phase, AccountPhase.signedOut);
    final asked = store.refused;
    await c.cameToFront();
    expect(store.refused, asked);

    // The account is still there: no second way through the browser.
    store.locked = false;
    await c.cameToFront();
    expect(c.phase, AccountPhase.signedOut);
    final starts = server.requests.length;
    expect(
      await c.signIn(
        AccountProvider.google,
        (_) async => fail('opened the browser'),
      ),
      isTrue,
    );
    expect(c.account?.id, 'acc-1');
    expect(server.requests.length, greaterThan(starts));
  });

  // BUG-494: the person types the password of the keychain for a while.
  test('Sign in waits for the open question of the keychain', () async {
    expect(await signIn(controller()), isTrue);
    final slow = _SlowStore(store.values, timeouts: 0)..code = 'denied';
    final c = AccountController(
      backend: HttpAccountBackend(server.baseUrl),
      store: slow,
      entitlements: MemoryEntitlements(),
    );
    addTearDown(c.dispose);
    slow.timeouts = 1;
    await c.restore();
    expect(c.phase, AccountPhase.signedOut);

    slow
      ..code = 'timeout'
      ..timeouts = 2;
    Future<bool> press() => c.signIn(
      AccountProvider.google,
      (_) async => fail('opened the browser'),
    );
    final first = press();
    expect(c.busy, isTrue);
    expect(await Future.wait([first, press()]), [true, true]);
    expect(slow.timeouts, 0);
    expect(c.account?.id, 'acc-1');
    expect(c.busy, isFalse);
  });

  test('Deny while Sign in waits: on to the browser', () async {
    final slow = _SlowStore(store.values, timeouts: 1);
    final c = AccountController(
      backend: HttpAccountBackend(server.baseUrl),
      store: slow,
      entitlements: MemoryEntitlements(),
    );
    addTearDown(c.dispose);
    await c.restore();
    slow
      ..code = 'denied'
      ..timeouts = 1;
    var opened = 0;
    final done = await c.signIn(AccountProvider.google, (_) async {
      opened++;
      return true;
    });
    expect(done, isTrue);
    expect(opened, 1);
  });

  test('a denied write is not tried again by itself', () async {
    final c = controller();
    store
      ..locked = true
      ..code = 'denied';
    expect(await signIn(c), isTrue);
    expect(c.error, 'not_saved');
    final asked = store.refused;
    await c.refresh();
    await c.cameToFront();
    expect(store.refused, asked);
    expect(c.notSaved, isTrue);
    expect(c.error, 'not_saved');
    // The person's own step asks.
    store.locked = false;
    await c.signOut();
    expect(c.notSaved, isFalse);
  });

  test('a sign-in that is not saved says so and is saved later', () async {
    final c = controller();
    store.locked = true;
    expect(await signIn(c), isTrue);
    expect(c.phase, AccountPhase.signedIn);
    expect(c.notSaved, isTrue);
    expect(c.error, 'not_saved');
    expect(store.values, isEmpty);

    store.locked = false;
    await c.cameToFront();
    expect(c.notSaved, isFalse);
    expect(c.error, isNull);
    final next = controller();
    await next.restore();
    expect(next.phase, AccountPhase.signedIn);
  });

  test('a refresh on a locked iPhone keeps the saved session', () async {
    final c = controller();
    await signIn(c);
    final kept = store.values[AccountController.sessionKey];
    store.locked = true;
    await c.refresh();
    expect(c.error, isNull, reason: 'the same sign-in is still there');
    expect(c.notSaved, isFalse);
    expect(store.values[AccountController.sessionKey], kept);
  });

  test('a sign-out that is not saved is finished later', () async {
    final c = controller();
    await signIn(c);
    store.locked = true;
    await c.signOut();
    expect(c.phase, AccountPhase.signedOut);
    expect(c.notSaved, isTrue);
    store.locked = false;
    await c.cameToFront();
    expect(store.values, isEmpty);
    expect(c.notSaved, isFalse);
  });
}

/// Does not answer in time for the first [timeouts] reads.
class _SlowStore extends MemorySecureStore {
  _SlowStore(this.kept, {required this.timeouts});

  final Map<String, String> kept;
  int timeouts;
  String code = 'timeout';

  @override
  Future<String?> read(String key) async {
    if (timeouts > 0) {
      timeouts--;
      throw SecureStoreException(code);
    }
    return kept[key];
  }
}

// SPDX-License-Identifier: MPL-2.0
//
// SUB-040: signing in against a backend on loopback — it says which ways it
// takes, a way is off, the connection is lost, the app is ended while the
// person is in the browser.
//   flutter test test/sign_in_flow_test.dart

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/account/sign_in_ways.dart';
import 'package:kinolune/services/secure_store.dart';

import 'support/fake_account_backend.dart';

const _apple = AccountProvider.apple;
const _google = AccountProvider.google;

void main() {
  late FakeAccountServer server;
  late MemorySecureStore store;

  AccountController controller() => AccountController(
    backend: HttpAccountBackend(server.baseUrl),
    store: store,
    entitlements: MemoryEntitlements(),
  );

  setUp(() async {
    server = await FakeAccountServer.start()
      ..offered = ['google'];
    store = MemorySecureStore();
  });

  tearDown(() => server.close());

  test('Apple becomes a button without a new release', () async {
    final c = controller();
    await c.loadSignInWays();
    expect(c.signInWays.last, const SignInWay(_apple, SignInWayState.soon));
    server.offered = ['apple', 'google', 'carrier-pigeon'];
    await c.loadSignInWays();
    expect(c.signInWays.every((w) => w.ready), isTrue);
    expect(c.signInWays, hasLength(2));
    // No answer now: what was known stays.
    await server.close();
    await c.loadSignInWays();
    expect(c.signInWays.every((w) => w.ready), isTrue);
  });

  test('an older backend does not know the question', () async {
    server.offered = null;
    final c = controller();
    await c.loadSignInWays();
    expect(c.signInWays.first, const SignInWay(_google, SignInWayState.ready));
    expect(c.signInWays.last, const SignInWay(_apple, SignInWayState.soon));
    expect(await c.signIn(_google, (_) async => true), isTrue);
  });

  test('a way that is off says so', () async {
    server.offered = [];
    final c = controller();
    expect(await c.signIn(_google, (_) async => true), isFalse);
    expect(c.error, 'provider_disabled');
    expect(c.phase, AccountPhase.signedOut);
  });

  test('a lost connection does not end the sign-in', () async {
    // The browser covers the app, the server restarts, too many at once.
    server
      ..failedPolls.addAll([0, 503])
      ..pendingPolls = 0;
    final c = controller();
    final seen = <bool>[];
    c.addListener(() => seen.add(c.reconnecting));
    expect(await c.signIn(_google, (_) async => true), isTrue);
    expect(seen, contains(true));
    expect(c.reconnecting, isFalse);
    expect(c.phase, AccountPhase.signedIn);
  });

  test('a refusal still ends it at once', () async {
    server.deny = true;
    final c = controller();
    expect(await c.signIn(_google, (_) async => true), isFalse);
    expect(c.error, 'denied');
    expect(await store.read(AccountController.pendingKey), isNull);
  });

  test('the app ended while the person was in the browser', () async {
    server.pendingPolls = 1 << 30;
    final before = controller();
    final browser = Completer<void>();
    unawaited(
      before.signIn(_google, (_) async {
        browser.complete();
        return true;
      }),
    );
    await browser.future;
    final code = before.pendingCode;
    before.dispose(); // Android took the process.

    final after = controller();
    await after.restore();
    expect(after.phase, AccountPhase.waitingForBrowser);
    expect(after.pendingCode, code);
    // Whoever waits for the saved session is not held up by it.
    await after.restored();
    final done = Completer<void>();
    after.addListener(() {
      if (after.phase == AccountPhase.signedIn && !after.busy) {
        if (!done.isCompleted) done.complete();
      }
    });
    server.pendingPolls = 0;
    await done.future;
    expect(await store.read(AccountController.pendingKey), isNull);
    expect(await store.read(AccountController.sessionKey), isNotNull);
  });

  test('a cancelled sign-in does not come back', () async {
    server.pendingPolls = 1 << 30;
    final c = controller();
    final browser = Completer<void>();
    final over = c.signIn(_google, (_) async {
      browser.complete();
      return true;
    });
    await browser.future;
    c.cancelSignIn();
    expect(await over, isFalse);
    await pumpEventQueue();
    final next = controller();
    await next.restore();
    expect(next.phase, AccountPhase.signedOut);
  });

  test('an old or broken note is thrown away', () async {
    for (final note in [
      '{"request_id":"req-1","provider":"google","interval_ms":0,'
          '"url":"https://accounts.example.org/x","until_ms":1}',
      '{"request_id":1}',
      'nonsense',
    ]) {
      await store.write(AccountController.pendingKey, note);
      final c = controller();
      await c.restore();
      expect(c.phase, AccountPhase.signedOut);
      expect(await store.read(AccountController.pendingKey), isNull);
    }
  });
}

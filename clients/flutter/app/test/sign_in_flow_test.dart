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
import 'package:kinolune/flavor.dart';
import 'package:kinolune/services/secure_store.dart';

import 'support/fake_account_backend.dart';

const _apple = AccountProvider.apple;
const _google = AccountProvider.google;

/// While the backend takes Google only: a store build shows nothing that does
/// not work yet (PKG-013).
final onlyGoogle = [
  const SignInWay(_google, SignInWayState.ready),
  if (AppFlavor.isFull) const SignInWay(_apple, SignInWayState.soon),
];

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
    expect(c.signInWays, onlyGoogle);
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
    expect(c.signInWays, onlyGoogle);
    expect(await c.signIn(_google, (_) async => true), isTrue);
  });

  test('the page in the browser speaks the language of the app', () async {
    final c = controller();
    Uri? plain, asked;
    await c.signIn(_google, (url) async {
      plain = url;
      return true;
    });
    final d = AccountController(
      backend: HttpAccountBackend(server.baseUrl),
      store: MemorySecureStore(),
      entitlements: MemoryEntitlements(),
    );
    await d.signIn(_google, language: 'uk', (url) async {
      asked = url;
      // A TV draws it as a code for the phone: the same page.
      expect(d.pendingUrl, url);
      return true;
    });
    expect(plain!.queryParameters, isNot(contains('hl')));
    expect(asked!.queryParameters['hl'], 'uk');
    expect(d.phase, AccountPhase.signedIn);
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

  test('the answer with the session is lost on the way', () async {
    server
      ..pendingPolls = 0
      ..lostAnswers = 1;
    final c = controller();
    expect(await c.signIn(_google, (_) async => true), isTrue);
    expect(c.phase, AccountPhase.signedIn);
    expect(server.tokens, hasLength(1));
  });

  test('back after the deadline, before the network is', () async {
    server
      ..expiresInS = 0
      ..pendingPolls = 0
      ..failedPolls.add(0);
    final c = controller();
    expect(await c.signIn(_google, (_) async => true), isTrue);
  });

  test('ended behind the browser and opened again late', () async {
    String note(String id) {
      final until = DateTime.now().subtract(const Duration(minutes: 5));
      return '{"request_id":"$id","provider":"google","interval_ms":0,'
          '"url":"https://accounts.example.org/x",'
          '"until_ms":${until.millisecondsSinceEpoch}}';
    }

    Future<AccountController> opened(String id) async {
      await store.write(AccountController.pendingKey, note(id));
      final c = controller();
      await c.restore();
      while (c.phase == AccountPhase.waitingForBrowser || c.busy) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      return c;
    }

    server.pendingPolls = 0;
    expect((await opened('req-1')).phase, AccountPhase.signedIn);
    // Not finished in the browser: nothing to say about it any more.
    await store.write(AccountController.sessionKey, null);
    final c = await opened('req-gone');
    expect(c.phase, AccountPhase.signedOut);
    expect(c.error, isNull);
  });

  test('a late answer for the last account changes nothing', () async {
    for (final ended in [false, true]) {
      store = MemorySecureStore();
      final backend = _Two();
      final entitlements = MemoryEntitlements();
      final c = AccountController(
        backend: backend,
        store: store,
        entitlements: entitlements,
      );
      expect(await c.signIn(_google, (_) async => true), isTrue);
      final held = backend.held = Completer<void>();
      final late = c.refresh();
      await c.signOut();
      expect(c.busy, isFalse);
      backend.held = null;
      expect(await c.signIn(_google, (_) async => true), isTrue);
      expect(c.account!.id, 'acc-b');
      backend.endedA = ended;
      held.complete();
      await late;
      expect(c.phase, AccountPhase.signedIn);
      expect(c.account!.id, 'acc-b');
      expect(c.error, isNull);
      expect(c.allowedFeatures, isEmpty, reason: 'only acc-a has Kinolune+');
      final kept = await store.read(AccountController.sessionKey);
      expect(kept, allOf(contains('tok-b'), isNot(contains('acc-a'))));
    }
  });

  test('nothing is called deleted when the session had ended', () async {
    final c = controller();
    expect(await c.signIn(_google, (_) async => true), isTrue);
    server.tokens.clear();
    expect(await c.deleteAccount(), isFalse);
    expect(server.deleted, isFalse);
    expect(c.error, 'unauthorized');
    expect(c.phase, AccountPhase.signedOut);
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

/// Two accounts, one after the other: `acc-a` with Kinolune+, then `acc-b`.
class _Two implements AccountBackend {
  var _next = 0;

  /// Holds the answers of `account` asked from now on.
  Completer<void>? held;
  bool endedA = false;

  CloudAccount _of(String token) => CloudAccount.fromJson({
    'id': token == 'tok-a' ? 'acc-a' : 'acc-b',
    'email': '$token@example.org',
  });

  @override
  Future<BrowserSignIn> startBrowserSignIn(AccountProvider provider) async =>
      BrowserSignIn(
        requestId: 'r',
        provider: provider,
        url: Uri.parse('https://accounts.example.org/x'),
        interval: Duration.zero,
      );

  @override
  Future<AccountSession?> pollBrowserSignIn(BrowserSignIn request) async {
    final token = _next++ == 0 ? 'tok-a' : 'tok-b';
    return AccountSession(token: token, account: _of(token));
  }

  @override
  Future<CloudAccount> account(String token) async {
    await held?.future;
    if (token == 'tok-a' && endedA) {
      throw const AccountException('unauthorized');
    }
    return _of(token);
  }

  @override
  Future<AccountSubscription> subscription(
    String token, {
    RequestProver? prove,
  }) async => token == 'tok-a'
      ? const AccountSubscription(status: SubscriptionStatus.active)
      : AccountSubscription.none;

  @override
  Future<void> signOut(String token) async {}

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

// SPDX-License-Identifier: MPL-2.0
//
// SUB-040: signing in from the first release with accounts — which ways are
// shown, what happens when a way is off, the connection is lost or the app
// is ended while the person is in the browser, and what the screen says.
//   flutter test test/sign_in_ways_test.dart

import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/account/account_screen.dart';
import 'package:kinolune/account/sign_in_ways.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/widgets/kinolune_plus.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_account_backend.dart';

const _apple = AccountProvider.apple;
const _google = AccountProvider.google;
const _ready = SignInWayState.ready;
const _soon = SignInWayState.soon;

List<SignInWay> _ways(
  Set<AccountProvider>? offered, {
  bool appleDevice = false,
  bool appleStore = false,
}) => signInWaysFor(offered, appleDevice: appleDevice, appleStore: appleStore);

/// Answers only what the sign-in screen asks.
class _Quiet implements AccountBackend, SignInProvidersSource {
  Set<AccountProvider>? offered = {_google};

  @override
  Future<Set<AccountProvider>?> signInProviders() async => offered;

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  group('which ways are shown', () {
    const googleAndSoon = [
      SignInWay(_google, _ready),
      SignInWay(_apple, _soon),
    ];

    test('Google works and Apple stands beside it', () {
      expect(_ways({_google}), googleAndSoon);
      // Not asked yet, no answer, or an older backend.
      expect(_ways(null), googleAndSoon);
      expect(_ways({_google}, appleDevice: true), googleAndSoon);
    });

    test('the day the backend offers Apple it is a button', () {
      expect(_ways({_apple, _google}), const [
        SignInWay(_google, _ready),
        SignInWay(_apple, _ready),
      ]);
      expect(_ways({_apple, _google}, appleDevice: true), const [
        SignInWay(_apple, _ready),
        SignInWay(_google, _ready),
      ]);
      expect(_ways({_apple}), const [SignInWay(_apple, _ready)]);
    });

    test('App Store builds never show "Soon"', () {
      expect(_ways({_google}, appleDevice: true, appleStore: true), const [
        SignInWay(_google, _ready),
      ]);
    });

    test('a backend with no way at all leaves no empty screen', () {
      expect(_ways({}), googleAndSoon);
    });
  });

  group('against a backend', () {
    late FakeAccountServer server;
    late MemorySecureStore store;

    AccountController controller() => AccountController(
      backend: HttpAccountBackend(server.baseUrl),
      store: store,
      entitlements: MemoryEntitlements(),
    );

    setUp(() async {
      server = await FakeAccountServer.start();
      store = MemorySecureStore();
    });

    tearDown(() => server.close());

    test('Apple becomes a button without a new release', () async {
      final c = controller();
      await c.loadSignInWays();
      expect(c.signInWays.last, const SignInWay(_apple, _soon));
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
      expect(c.signInWays.first, const SignInWay(_google, _ready));
      expect(c.signInWays.last, const SignInWay(_apple, _soon));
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
  });

  group('the screen', () {
    tearDown(() => debugKinolunePlusLaunched = null);

    for (final locale in ['ru', 'uk', 'en']) {
      testWidgets('$locale: both ways, nothing to buy, "Soon" is spoken', (
        t,
      ) async {
        final backend = _Quiet();
        final c = AccountController(
          backend: backend,
          store: MemorySecureStore(),
          entitlements: MemoryEntitlements(),
        );
        final l = lookupAppLocalizations(Locale(locale));
        final semantics = t.ensureSemantics();
        await t.pumpWidget(
          MaterialApp(
            locale: Locale(locale),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: kLocalizationsDelegates,
            home: AccountScreen(controller: c),
          ),
        );
        await t.pump();
        final apple = find.byKey(const ValueKey('account-sign-in-apple'));
        expect(find.text(l.accountSignInGoogle), findsOneWidget);
        expect(find.text(l.accountSignInSoon), findsOneWidget);
        final node = t.getSemantics(
          find.bySemanticsLabel(
            l.accountSignInSoonSpoken(l.accountSignInApple),
          ),
        );
        expect(node.flagsCollection.isEnabled, Tristate.isFalse);
        // Pressed all the same: nothing happens.
        await t.tap(apple, warnIfMissed: false);
        await t.pump();
        expect(c.phase, AccountPhase.signedOut);
        expect(c.busy, isFalse);
        // What a free account gives; no subscription to dream about.
        expect(find.text(l.accountFreeGives), findsOneWidget);
        expect(find.byKey(const ValueKey('account-privacy')), findsOneWidget);
        expect(find.byKey(const ValueKey('account-subscribe')), findsNothing);

        backend.offered = {_apple, _google};
        await c.loadSignInWays();
        await t.pump();
        expect(find.text(l.accountSignInSoon), findsNothing);
        semantics.dispose();
      });
    }

    test('every failure of a sign-in has words of its own', () {
      final l = lookupAppLocalizations(const Locale('ru'));
      final said = {
        for (final code in [
          'network',
          'denied',
          'expired',
          'unauthorized',
          'provider_disabled',
          'rate_limited',
          'server',
        ])
          signInErrorText(l, code),
      };
      expect(said, hasLength(7));
    });
  });
}

// SPDX-License-Identifier: MPL-2.0
//
// SUB-040: which ways to sign in are shown and what the screen says about
// them. The way to the backend: sign_in_flow_test.dart.
//   flutter test test/sign_in_ways_test.dart

import 'dart:ui' show Tristate;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/account/account_screen.dart';
import 'package:kinolune/account/sign_in_ways.dart';
import 'package:kinolune/flavor.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/widgets/kinolune_plus.dart';
import 'package:material_ui/material_ui.dart';

const _apple = AccountProvider.apple;
const _google = AccountProvider.google;
const _ready = SignInWayState.ready;
const _soon = SignInWayState.soon;

List<SignInWay> _ways(
  Set<AccountProvider>? offered, {
  bool appleDevice = false,
  bool store = false,
}) => signInWaysFor(offered, appleDevice: appleDevice, store: store);

/// Answers only what the sign-in screen asks.
class _Quiet implements AccountBackend, SignInProvidersSource {
  Set<AccountProvider>? offered = {_google};

  /// Why the answer does not come.
  AccountException? lost;

  @override
  Future<Set<AccountProvider>?> signInProviders() async =>
      lost == null ? offered : throw lost!;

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

    test('store builds never show "Soon"', () {
      expect(_ways({_google}, appleDevice: true, store: true), const [
        SignInWay(_google, _ready),
      ]);
    });

    test('a lost answer does not take Apple away on its own device '
        '(BUG-794)', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const both = [SignInWay(_apple, _ready), SignInWay(_google, _ready)];
      final onlyGoogle = _ways(
        {_google},
        appleDevice: true,
        store: !AppFlavor.isFull,
      );
      for (final answer in [
        {_google},
        null, // A backend that is too old to know the question.
      ]) {
        final backend = _Quiet()..lost = const AccountException('network');
        final c = AccountController(
          backend: backend,
          store: MemorySecureStore(),
          entitlements: MemoryEntitlements(),
        );
        await c.loadSignInWays();
        expect(c.signInWays, both);
        var told = 0;
        c.addListener(() => told++);
        backend
          ..lost = null
          ..offered = answer;
        await c.loadSignInWays();
        expect(c.signInWays, onlyGoogle);
        expect(told, 1);
        // What was answered once stays.
        backend.lost = const AccountException('network');
        await c.loadSignInWays();
        expect(c.signInWays, onlyGoogle);
      }
    });

    test('a backend with no way at all leaves no empty screen', () {
      expect(_ways({}), googleAndSoon);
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
        if (AppFlavor.isFull) {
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
        } else {
          // PKG-013: a store takes no button without use and no promises.
          expect(apple, findsNothing);
          expect(find.text(l.accountSignInSoon), findsNothing);
        }
        expect(c.phase, AccountPhase.signedOut);
        expect(c.busy, isFalse);
        // What a free account gives; no subscription to dream about.
        expect(
          find.text(
            AppFlavor.isFull ? l.accountPageForSoon : l.accountPageForNow,
          ),
          findsOneWidget,
        );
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

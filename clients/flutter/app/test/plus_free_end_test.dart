// SPDX-License-Identifier: MPL-2.0
//
// SUB-028: the end of free Kinolune+ — a week before and on the last day
// the app offers to subscribe, once each, and never to somebody it does not
// concern.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/billing/plus_checkout.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/plus/plus_free_end.dart';
import 'package:kinolune/plus/plus_store.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/kinolune_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_purchases/pa_purchases.dart';

import 'support/test_app.dart';

final _ru = lookupAppLocalizations(const Locale('ru'));
final _later = find.byKey(const ValueKey('plus-free-end-later'));
Finder _card(PlusFreeEndStage s) =>
    find.byKey(ValueKey('home-plus-free-end-${s.name}'));
final _any = find.byWidgetPredicate(
  (w) => switch (w.key) {
    final ValueKey<String> k => k.value.startsWith('home-plus-free-end-'),
    _ => false,
  },
);

/// Signs in at once; everything else of a backend is not asked here.
class _Backend implements AccountBackend {
  AccountSubscription sub = AccountSubscription.none;
  AccountBan? ban;

  @override
  Future<BrowserSignIn> startBrowserSignIn(AccountProvider p) async =>
      BrowserSignIn(
        requestId: 'r',
        url: Uri.parse('https://accounts.example.org/r'),
        interval: Duration.zero,
      );

  CloudAccount get _account => CloudAccount(
    id: 'acc-1',
    provider: AccountProvider.google,
    email: 'anna@example.org',
    ban: ban,
  );

  @override
  Future<AccountSession?> pollBrowserSignIn(BrowserSignIn r) async =>
      AccountSession(token: 't', account: _account);

  @override
  Future<CloudAccount> account(String token) async => _account;

  @override
  Future<AccountSubscription> subscription(
    String token, {
    RequestProver? prove,
  }) async => sub;

  @override
  Object? noSuchMethod(Invocation i) =>
      throw const AccountException('not_configured');
}

/// What `GET v1/entitlement` answers for a gift that ends at [end].
AccountSubscription _gift(DateTime? end, {bool plus = true}) =>
    AccountSubscription.fromWire({
      'token': 'kl2.x',
      'plan': plus ? 'plus' : 'free',
      'until_ms': plus ? end?.millisecondsSinceEpoch : null,
      'read_only': !plus,
      'exp_ms': 1,
      'free_until_ms': end?.millisecondsSinceEpoch,
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final end = DateTime(2027, 1, 20, 15);

  test('a week before, on the last day, a week after, no other time', () {
    PlusFreeEndStage? at(DateTime now) => plusFreeEndStage(end, now);
    expect(at(DateTime(2027, 1, 13, 14, 59)), isNull);
    expect(at(DateTime(2027, 1, 13, 15)), PlusFreeEndStage.soon);
    expect(at(DateTime(2027, 1, 19, 23, 59)), PlusFreeEndStage.soon);
    expect(at(DateTime(2027, 1, 20)), PlusFreeEndStage.today);
    expect(at(DateTime(2027, 1, 20, 14, 59)), PlusFreeEndStage.today);
    expect(at(end), PlusFreeEndStage.over);
    expect(at(DateTime(2027, 1, 27, 14, 59)), PlusFreeEndStage.over);
    expect(at(DateTime(2027, 1, 27, 15)), isNull);
  });

  test('the end is kept with the session; an older backend names none', () {
    final sub = _gift(end);
    expect(sub.freeUntilMs, end.millisecondsSinceEpoch);
    expect(
      AccountSubscription.fromJson(sub.toJson()).freeUntilMs,
      end.millisecondsSinceEpoch,
    );
    final old = AccountSubscription.fromWire({'plan': 'plus', 'until_ms': 5});
    expect(old.freeUntilMs, isNull);
    expect(old.toJson(), isNot(contains('free_until_ms')));
  });

  group('the card', () {
    late _Backend backend;
    late AccountController account;
    late MemoryPreferences prefs;
    late DateTime now;

    setUp(() async {
      debugKinolunePlusLaunched = true;
      // Sold where the build can: the store's paywall or the site.
      plusCheckoutLinkIssuer = () async => null;
      debugPlusBillingFactory = FakePurchaseBackend.new;
      backend = _Backend()..sub = _gift(end);
      account = AccountController(
        backend: backend,
        store: MemorySecureStore(),
        entitlements: MemoryEntitlements(),
      );
      debugSharedAccount = account;
      prefs = MemoryPreferences();
      now = DateTime(2027, 1, 15, 20);
      plusFreeEndClock = () => now;
    });

    tearDown(() {
      debugKinolunePlusLaunched = null;
      plusCheckoutLinkIssuer = null;
      debugPlusBillingFactory = null;
      debugSharedAccount = null;
      plusFreeEndClock = DateTime.now;
    });

    Future<void> show(
      WidgetTester t, {
      bool signedIn = true,
      FormFactor formFactor = FormFactor.desktop,
      bool empty = false,
      Section section = Section.home,
    }) async {
      if (signedIn) {
        account.phase == AccountPhase.signedIn
            ? await account.refresh()
            : await account.signIn(AccountProvider.google, (_) async => true);
        expect(account.phase, AccountPhase.signedIn);
        expect(account.subscription.freeUntilMs, backend.sub.freeUntilMs);
      }
      final s = await demoServices(empty: empty, preferences: prefs);
      s.locale.value = const Locale('ru');
      await s.completeOnboarding();
      await t.pumpWidget(testApp(s, formFactor: formFactor, section: section));
      await settle(t, 8);
    }

    Future<void> press(WidgetTester t, Finder f) async {
      // In the middle: the top of the page lies under the bar.
      Scrollable.ensureVisible(t.element(f), alignment: 0.5);
      await settle(t, 4);
      await t.tap(f);
    }

    Future<void> close(WidgetTester t) async {
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    }

    testWidgets('tells the day, sells nothing by itself, comes once', (
      t,
    ) async {
      setSurface(t, const Size(1280, 800));
      await show(t);
      expect(_card(PlusFreeEndStage.soon), findsOneWidget);
      expect(find.text('Бесплатная подписка — до 20 января'), findsOneWidget);
      expect(find.text(_ru.plusFreeEndBody), findsOneWidget);
      final buy = [
        const ValueKey('kinolune-plus-open'),
        const ValueKey('kinolune-plus-get'),
      ].map((k) => find.byKey(k).evaluate().length);
      expect(buy.reduce((a, b) => a + b), 1, reason: 'one way to subscribe');

      await press(t, _later);
      await settle(t, 2);
      expect(_any, findsNothing);
      await close(t);

      // Not again the next day; but on the last day, and once.
      now = DateTime(2027, 1, 16);
      await show(t);
      expect(_any, findsNothing);
      await close(t);
      now = DateTime(2027, 1, 20, 9);
      await show(t);
      expect(_card(PlusFreeEndStage.today), findsOneWidget);
      expect(find.text(_ru.plusFreeEndToday), findsOneWidget);
      await press(t, _later);
      await settle(t, 2);
      await close(t);
      now = DateTime(2027, 1, 20, 18);
      backend.sub = _gift(end, plus: false);
      await show(t);
      expect(_any, findsNothing, reason: 'the last day was told');
      await close(t);

      // Another code later: another end.
      final next = DateTime(2027, 3, 20, 15);
      backend.sub = _gift(next);
      now = DateTime(2027, 3, 18);
      await show(t);
      expect(_card(PlusFreeEndStage.soon), findsOneWidget);
      await close(t);
    });

    testWidgets('opened first after the end, says that it is over', (t) async {
      setSurface(t, const Size(1280, 800));
      backend.sub = _gift(end, plus: false);
      now = DateTime(2027, 1, 22);
      await show(t);
      expect(_card(PlusFreeEndStage.over), findsOneWidget);
      expect(find.text(_ru.plusFreeEndOverBody), findsOneWidget);
      await close(t);
    });

    testWidgets('bought meanwhile: the card goes away', (t) async {
      setSurface(t, const Size(1280, 800));
      await show(t);
      expect(_card(PlusFreeEndStage.soon), findsOneWidget);
      backend.sub = AccountSubscription.fromWire({
        'plan': 'plus',
        'until_ms': end.add(const Duration(days: 30)).millisecondsSinceEpoch,
        'free_until_ms': null,
      });
      await account.refresh();
      await settle(t, 2);
      expect(_any, findsNothing);
      await close(t);
    });

    // BUG-498: «Get Kinolune+» stood under a blocked account.
    testWidgets('a blocked account is sold nothing in Settings', (t) async {
      setSurface(t, const Size(1280, 800));
      final buy = find.byWidgetPredicate(
        (w) =>
            w.key == const ValueKey('kinolune-plus-open') ||
            w.key == const ValueKey('kinolune-plus-get'),
      );
      backend
        ..sub = AccountSubscription.none
        ..ban = const AccountBan(reason: 'spam');
      await show(t, section: Section.settings);
      expect(find.text(_ru.accountBannedTitle), findsOneWidget);
      expect(buy, findsNothing);
      backend.ban = null;
      await account.refresh();
      await settle(t, 2);
      expect(find.text(_ru.accountBannedTitle), findsNothing);
      expect(buy, findsOneWidget);
      await close(t);
    });

    testWidgets('nobody else sees it', (t) async {
      setSurface(t, const Size(1280, 800));
      // Signed out.
      await show(t, signedIn: false);
      expect(_any, findsNothing);
      await close(t);
      // A subscriber.
      backend.sub = AccountSubscription.fromWire({
        'plan': 'plus',
        'until_ms': end.millisecondsSinceEpoch,
      });
      await show(t);
      expect(_any, findsNothing);
      await close(t);
      // Nothing is on sale.
      backend.sub = _gift(end);
      debugKinolunePlusLaunched = false;
      await show(t);
      expect(_any, findsNothing);
      await close(t);
      // Nowhere to buy in this build.
      debugKinolunePlusLaunched = true;
      plusCheckoutLinkIssuer = null;
      debugPlusBillingFactory = () => null;
      await show(t);
      expect(_any, findsNothing);
      await close(t);
    });

    for (final (name, ff, size, empty) in [
      ('desktop', FormFactor.desktop, const Size(1280, 800), false),
      ('phone, empty library', FormFactor.phone, const Size(390, 844), true),
      ('TV', FormFactor.tv, const Size(960, 540), false),
    ]) {
      testWidgets('it is on Home ($name)', (t) async {
        setSurface(t, size, dpr: ff == FormFactor.phone ? 2 : 1);
        await show(t, formFactor: ff, empty: empty);
        expect(_any, findsOneWidget);
        expect(t.takeException(), isNull);
        await close(t);
      });
    }
  });
}

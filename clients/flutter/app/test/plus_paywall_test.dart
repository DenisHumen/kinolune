// SPDX-License-Identifier: MPL-2.0
//
// SUB-016: the Kinolune+ paywall over fake store backends — plans with the
// store's prices and the trial, buy, cancel, pending, errors, «Восстановить
// покупки», terms and privacy links, the store's renewal terms, the result
// in PlusEntitlements and the token exchange with an account; the account
// row only in store builds after the launch (ADR-0208, hidden until M13).
//   flutter test test/plus_paywall_test.dart
//   flutter test --dart-define=KINOLUNE_FLAVOR=full test/plus_paywall_test.dart

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/account/account_entry.dart';
import 'package:kinolune/branding.dart';
import 'package:kinolune/flavor.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/plus/plus_entitlements.dart';
import 'package:kinolune/plus/plus_paywall.dart';
import 'package:kinolune/plus/plus_purchase_controller.dart';
import 'package:kinolune/plus/plus_store.dart';
import 'package:kinolune/services/external_links.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:kinolune/widgets/glass_pill.dart';
import 'package:kinolune/widgets/kinolune_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_purchases/pa_purchases.dart';

import 'support/test_app.dart';

final ru = lookupAppLocalizations(const Locale('ru'));
final now = DateTime(2026, 12, 3, 12);

Finder _key(String k) => find.byKey(ValueKey(k));

Widget _app(Widget home, {FormFactor form = FormFactor.phone}) =>
    FormFactorScope(
      formFactor: form,
      child: MaterialApp(
        locale: const Locale('ru'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: kLocalizationsDelegates,
        home: home,
      ),
    );

String _text(WidgetTester t, String key) => t
    .widget<Text>(
      find
          .descendant(
            of: _key(key),
            matching: find.byType(Text),
            matchRoot: true,
          )
          .first,
    )
    .data!;

/// A signed-in account with the subscription [now].
class _Signed extends AccountController {
  _Signed(this.now)
    : super(
        backend: null,
        store: MemorySecureStore(),
        entitlements: MemoryEntitlements(),
      );

  AccountSubscription now;
  int refreshed = 0;

  @override
  bool purchaseNotLinked = false;

  @override
  AccountPhase get phase => AccountPhase.signedIn;

  @override
  AccountSubscription get subscription => now;

  @override
  Future<void> refresh() async => refreshed++;
}

/// A store with a window of its own for the subscription (SUB-049).
class _Managed extends FakePurchaseBackend implements ManagedSubscription {
  _Managed({required super.clock});

  int opened = 0;
  bool opens = true;

  @override
  Future<bool> manage() async {
    opened++;
    // Cancelled there: the store says so only when it is asked.
    if (opens) quietly((await status()).renewing(false));
    return opens;
  }
}

void main() {
  setUpAll(loadAppFonts);
  late FakePurchaseBackend store;
  late PlusEntitlements ents;

  setUp(() {
    store = FakePurchaseBackend(clock: () => now);
    ents = PlusEntitlements(clock: () => now);
  });

  Future<PlusPurchaseController> open(
    WidgetTester t, {
    EntitlementTokenExchange? exchange,
    PlusAccount? account,
  }) async {
    t.view.physicalSize = const Size(800, 1600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final c = PlusPurchaseController(
      backend: store,
      entitlements: ents,
      exchange: exchange,
      account: () => account,
    );
    await t.pumpWidget(_app(PlusPaywall(controller: c)));
    await t.pumpAndSettle();
    return c;
  }

  // iPhone SE under the bar of the app: the button was behind the bar
  // (BUG-456). What the subscription gives is under it, whole.
  testWidgets('the smallest phone: the price and the button come first', (
    t,
  ) async {
    t.view.physicalSize = const Size(375, 571);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      _app(
        PlusPaywall(
          controller: PlusPurchaseController(
            backend: store,
            entitlements: ents,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final buy = t.getRect(_key('plus-paywall-buy'));
    expect(buy.bottom, lessThanOrEqualTo(571));
    expect(
      t.getRect(find.text(ru.plusPaywallFeatureRemote)).top,
      greaterThan(buy.bottom),
    );
    expect(find.text(ru.plusPaywallFeaturePushHow), findsOneWidget);
  });

  // Everything it gives lives on our servers: bought without an account, it
  // must say what is still to do (PKG-013).
  testWidgets('bought without an account: one step left, to sign in', (
    t,
  ) async {
    t.view.physicalSize = const Size(430, 932);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    var asked = 0;
    final account = AccountController(
      backend: null,
      store: MemorySecureStore(),
      entitlements: MemoryEntitlements(),
    );
    addTearDown(account.dispose);
    await t.pumpWidget(
      _app(
        PlusPaywall(
          controller: PlusPurchaseController(
            backend: store,
            entitlements: ents,
          ),
          account: account,
          onSignIn: () => asked++,
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(_key('plus-paywall-sign-in'), findsNothing, reason: 'not before');
    await t.ensureVisible(_key('plus-paywall-buy'));
    await t.tap(_key('plus-paywall-buy'));
    await t.pumpAndSettle();
    expect(find.text(ru.plusPaywallSignInWhy), findsOneWidget);
    await t.ensureVisible(_key('plus-paywall-sign-in'));
    await t.tap(_key('plus-paywall-sign-in'));
    expect(asked, 1);
    expect(t.takeException(), isNull);
  });

  testWidgets('plans with store prices and the trial; annual preselected', (
    t,
  ) async {
    await open(t);
    expect(_key('plus-paywall'), findsOneWidget);
    expect(find.text(kPlusName), findsOneWidget);
    expect(find.text(ru.plusPaywallFree), findsOneWidget);
    expect(_key('plus-paywall-plan-monthly'), findsOneWidget);
    expect(_key('plus-paywall-plan-annual'), findsOneWidget);
    final month = ru.plusPaywallTrialMonths(1);
    expect(find.text(ru.plusPaywallTrialFree(month)), findsNWidgets(2));
    final prices = [
      find.text(ru.plusPaywallPerMonth(r'$1.99')),
      find.text(ru.plusPaywallPerYear(r'$19.99')),
    ];
    // A price is never broken from its period, and both plans have their
    // lines at the same height (DSN-054).
    for (final p in prices) {
      expect(t.widget<Text>(p).data, isNot(contains(' ')));
    }
    expect(
      t.getTopLeft(prices.first).dy,
      moreOrLessEquals(t.getTopLeft(prices.last).dy, epsilon: 1),
    );
    // A screen reader hears the whole terms at once.
    expect(
      t.widget<KFocusable>(_key('plus-paywall-plan-monthly')).semanticLabel,
      contains(
        ru.plusPaywallTrialThen(month, ru.plusPaywallPerMonth(r'$1.99')),
      ),
    );
    expect(
      t.widget<KFocusable>(_key('plus-paywall-plan-annual')).selected,
      isTrue,
    );
    expect(_text(t, 'plus-paywall-buy'), ru.plusPaywallStartTrial);
    // Apple 3.1.2: renewal terms, the trial note, terms and privacy.
    expect(
      _text(t, 'plus-paywall-legal'),
      '${ru.plusPaywallLegalAppStore} ${ru.plusPaywallLegalTrial}',
    );
    expect(_key('plus-paywall-restore'), findsOneWidget);
    expect(_key('plus-paywall-terms'), findsOneWidget);
    expect(_key('plus-paywall-privacy'), findsOneWidget);
  });

  for (final (form, size) in [
    (FormFactor.phone, const Size(393, 852)),
    (FormFactor.desktop, const Size(1280, 900)),
    (FormFactor.tv, const Size(1280, 720)),
  ]) {
    testWidgets('the look: no Material cards (${form.name})', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final c = PlusPurchaseController(backend: store, entitlements: ents);
      await t.pumpWidget(
        RepaintBoundary(
          key: screenshotKey,
          child: FormFactorScope(
            formFactor: form,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              locale: const Locale('ru'),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: kLocalizationsDelegates,
              theme: buildKinoluneTheme(form),
              home: PlusPaywall(controller: c),
            ),
          ),
        ),
      );
      await settle(t);
      expect(t.takeException(), isNull);
      expect(find.byType(Card), findsNothing);
      expect(find.byType(ListTile), findsNothing);
      await capture(t, 'plus-${form.name}');
      if (form == FormFactor.tv) {
        // The remote reaches a plan and picks it.
        var steps = 0;
        bool onMonthly() {
          var found = false;
          FocusManager.instance.primaryFocus?.context?.visitAncestorElements((
            e,
          ) {
            found = e.widget.key == const ValueKey('plus-paywall-plan-monthly');
            return !found;
          });
          return found;
        }

        while (!onMonthly() && steps++ < 6) {
          await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
          await settle(t);
        }
        expect(onMonthly(), isTrue);
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await settle(t);
        expect(
          t.widget<KFocusable>(_key('plus-paywall-plan-monthly')).selected,
          isTrue,
        );
      }
    });
  }

  testWidgets('buying the chosen plan turns Kinolune+ on', (t) async {
    await open(t);
    await t.tap(_key('plus-paywall-plan-monthly'));
    await t.pump();
    expect(
      t.widget<KFocusable>(_key('plus-paywall-plan-monthly')).selected,
      isTrue,
    );
    await t.tap(_key('plus-paywall-buy'));
    await t.pumpAndSettle();
    expect(store.calls, contains('buy:$kTestMonthlyProductId'));
    expect(_text(t, 'plus-paywall-notice'), ru.plusPaywallPurchased);
    expect(_key('plus-paywall-status'), findsOneWidget);
    expect(
      find.textContaining(ru.plusPaywallActiveTrial('').trim()),
      findsOneWidget,
    );
    expect(_key('plus-paywall-buy'), findsNothing);
    expect(_key('plus-paywall-plan-monthly'), findsNothing);
    expect(ents.value.source, PlusGrantSource.store);
    for (final f in kPlusFeatures) {
      expect(ents.allows(f), isTrue, reason: f);
    }
  });

  testWidgets('the buy button is disabled while the store works', (t) async {
    store.buyGate = Completer<void>();
    await open(t);
    await t.tap(_key('plus-paywall-buy'));
    await t.pump();
    expect(t.widget<KButton>(_key('plus-paywall-buy')).onPressed, isNull);
    expect(t.widget<FilterPill>(_key('plus-paywall-restore')).onTap, isNull);
    store.buyGate!.complete();
    await t.pumpAndSettle();
    expect(_text(t, 'plus-paywall-notice'), ru.plusPaywallPurchased);
  });

  testWidgets('cancel says nothing; pending says it waits', (t) async {
    await open(t);
    store.nextBuy = const PurchaseCancelled();
    await t.tap(_key('plus-paywall-buy'));
    await t.pumpAndSettle();
    expect(_key('plus-paywall-notice'), findsNothing);
    expect(ents.allows('cloud_sync'), isFalse);

    store.nextBuy = const PurchasePending();
    await t.tap(_key('plus-paywall-buy'));
    await t.pumpAndSettle();
    expect(_text(t, 'plus-paywall-notice'), ru.plusPaywallPending);
    expect(ents.allows('cloud_sync'), isFalse);

    // Ask to Buy approved later: the store reports it by itself.
    store.emit(PlusStatus(active: true, expiresAt: DateTime(2027)));
    await t.pumpAndSettle();
    expect(_key('plus-paywall-status'), findsOneWidget);
    expect(ents.allows('cloud_sync'), isTrue);
    expect(_text(t, 'plus-paywall-notice'), ru.plusPaywallPurchased);
  });

  testWidgets('after the end the free month is not promised again', (t) async {
    await open(t);
    await t.tap(_key('plus-paywall-buy'));
    await t.pumpAndSettle();
    store.setPlans([
      for (final p in kFakePlans)
        PlusPlan(id: p.id, period: p.period, price: p.price),
    ]);
    store.emit(PlusStatus.none);
    await t.pumpAndSettle();
    expect(_key('plus-paywall-notice'), findsNothing);
    expect(find.text(ru.plusPaywallStartTrial), findsNothing);
  });

  testWidgets('the end is seen after coming back to the app', (t) async {
    await open(t);
    await t.tap(_key('plus-paywall-buy'));
    await t.pumpAndSettle();
    expect(_key('plus-paywall-status'), findsOneWidget);
    // The store says nothing by itself when a period is over.
    store.expire();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(_key('plus-paywall-status'), findsNothing);
    expect(_key('plus-paywall-buy'), findsOneWidget);
  });

  testWidgets('cancelled in the window of the store: said at once', (t) async {
    final links = <Uri>[];
    final prev = openExternalLink;
    openExternalLink = (uri) async {
      links.add(uri);
      return true;
    };
    addTearDown(() => openExternalLink = prev);
    final managed = _Managed(clock: () => now);
    store = managed;
    final until = DateTime(2027, 1, 3);
    store.emit(
      PlusStatus(
        active: true,
        expiresAt: until,
        inTrial: true,
        willRenew: true,
      ),
    );
    await open(t);
    expect(find.textContaining('Бесплатный период до'), findsOneWidget);
    await t.tap(_key('plus-paywall-manage'));
    await t.pumpAndSettle();
    expect(managed.opened, 1);
    expect(links, isEmpty);
    expect(find.textContaining('Не продлится, действует до'), findsOneWidget);
    // Where it cannot open, the page of the store.
    managed.opens = false;
    await t.tap(_key('plus-paywall-manage'));
    await t.pumpAndSettle();
    expect(links.single.host, 'apps.apple.com');
  });

  testWidgets('a store late with the end is asked again', (t) async {
    final until = DateTime.now().add(const Duration(minutes: 5));
    store.emit(PlusStatus(active: true, expiresAt: until, willRenew: false));
    await open(t);
    expect(_key('plus-paywall-status'), findsOneWidget);
    // The end: the store still answers with what it knew.
    await t.pump(const Duration(minutes: 5, seconds: 2));
    expect(_key('plus-paywall-status'), findsOneWidget);
    store.expire();
    await t.pump(const Duration(seconds: 10));
    await t.pumpAndSettle();
    expect(_key('plus-paywall-status'), findsNothing);
    expect(_key('plus-paywall-buy'), findsOneWidget);
  });

  testWidgets('store errors are explained', (t) async {
    await open(t);
    for (final (kind, text) in [
      (PurchaseErrorKind.network, ru.plusPaywallErrorNetwork),
      (PurchaseErrorKind.notAllowed, ru.plusPaywallErrorNotAllowed),
      (PurchaseErrorKind.alreadyOwned, ru.plusPaywallErrorAlreadyOwned),
      (PurchaseErrorKind.productUnavailable, ru.plusPaywallErrorUnavailable),
      (PurchaseErrorKind.storeProblem, ru.plusPaywallErrorStore),
      (PurchaseErrorKind.unknown, ru.plusPaywallErrorUnknown),
    ]) {
      store.nextBuy = PurchaseFailed(PurchaseException(kind));
      await t.tap(_key('plus-paywall-buy'));
      await t.pumpAndSettle();
      expect(_text(t, 'plus-paywall-notice'), text, reason: kind.name);
    }
    expect(ents.value.source, PlusGrantSource.none);
  });

  testWidgets('restore: found, nothing, failed', (t) async {
    await open(t);
    await t.tap(_key('plus-paywall-restore'));
    await t.pumpAndSettle();
    expect(_text(t, 'plus-paywall-notice'), ru.plusPaywallNothingToRestore);

    store.restoreError = const PurchaseException(PurchaseErrorKind.network);
    await t.tap(_key('plus-paywall-restore'));
    await t.pumpAndSettle();
    expect(_text(t, 'plus-paywall-notice'), ru.plusPaywallErrorNetwork);

    store.restoreFinds = PlusStatus(
      active: true,
      expiresAt: DateTime(2027, 6),
      willRenew: true,
    );
    await t.tap(_key('plus-paywall-restore'));
    await t.pumpAndSettle();
    expect(_text(t, 'plus-paywall-notice'), ru.plusPaywallRestored);
    expect(_key('plus-paywall-status'), findsOneWidget);
    expect(ents.allows('push'), isTrue);
  });

  group('the account has it from another store', () {
    final later = DateTime.now().add(const Duration(days: 40));

    Future<_Signed> show(
      WidgetTester t,
      AccountSubscription s, {
      bool notLinked = false,
    }) async {
      t.view.physicalSize = const Size(430, 932);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final account = _Signed(s)..purchaseNotLinked = notLinked;
      addTearDown(account.dispose);
      await t.pumpWidget(
        _app(
          PlusPaywall(
            controller: PlusPurchaseController(
              backend: store,
              entitlements: ents,
            ),
            account: account,
            onSignIn: () {},
          ),
        ),
      );
      await t.pumpAndSettle();
      return account;
    }

    AccountSubscription bought({int? freeUntilMs, DateTime? until}) =>
        AccountSubscription(
          status: SubscriptionStatus.active,
          expiresAtMs: (until ?? later).millisecondsSinceEpoch,
          freeUntilMs: freeUntilMs,
        );

    testWidgets('it is not sold a second time', (t) async {
      final account = await show(t, bought());
      expect(_key('plus-paywall-elsewhere'), findsOneWidget);
      expect(_key('plus-paywall-status'), findsOneWidget);
      expect(_key('plus-paywall-buy'), findsNothing);
      expect(_key('plus-paywall-plan-annual'), findsNothing);
      expect(_key('plus-paywall-restore'), findsOneWidget);
      // The account was asked again before anything could be bought.
      expect(account.refreshed, 1);
      // Without a network too.
      await t.pumpWidget(const SizedBox());
      store.plansError = const PurchaseException(PurchaseErrorKind.network);
      await show(t, bought());
      expect(_key('plus-paywall-elsewhere'), findsOneWidget);
    });

    testWidgets('the store has it, but not for this account (BUG-732)', (
      t,
    ) async {
      store.emit(PlusStatus(active: true, expiresAt: later, willRenew: true));
      await show(t, AccountSubscription.none, notLinked: true);
      expect(_key('plus-paywall-not-linked'), findsOneWidget);
      await t.ensureVisible(_key('plus-paywall-restore'));
      await t.tap(_key('plus-paywall-restore'));
      await t.pumpAndSettle();
      // Not «Покупки восстановлены»: the account got nothing.
      expect(_key('plus-paywall-notice'), findsNothing);
      expect(_key('plus-paywall-not-linked'), findsOneWidget);
    });

    testWidgets('a gift and one that is over can be bought', (t) async {
      await show(t, bought(freeUntilMs: later.millisecondsSinceEpoch));
      expect(_key('plus-paywall-buy'), findsOneWidget);
      // BUG-720: and it is said that there is one, and until when.
      expect(_key('plus-paywall-status'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await show(t, bought(until: DateTime(2026)));
      expect(_key('plus-paywall-buy'), findsOneWidget);
      expect(_key('plus-paywall-status'), findsNothing);
    });

    testWidgets('refunded here: the prices, whatever the account still says', (
      t,
    ) async {
      store.emit(PlusStatus(active: true, expiresAt: later, willRenew: true));
      await show(t, bought());
      expect(_key('plus-paywall-elsewhere'), findsNothing);
      expect(_key('plus-paywall-manage'), findsOneWidget);
      store.emit(PlusStatus.none);
      await t.pumpAndSettle();
      expect(_key('plus-paywall-buy'), findsOneWidget);
    });
  });

  testWidgets('an empty list of the store can be asked for again', (t) async {
    store.setPlans(const []);
    await open(t);
    expect(_key('plus-paywall-no-plans'), findsOneWidget);
    store.setPlans(kFakePlans);
    await t.tap(_key('plus-paywall-retry'));
    await t.pumpAndSettle();
    expect(_key('plus-paywall-no-plans'), findsNothing);
    expect(_key('plus-paywall-buy'), findsOneWidget);
    expect(_key('plus-paywall-manage'), findsNothing);
  });

  testWidgets('without a network a subscriber sees the subscription', (
    t,
  ) async {
    store.emit(
      PlusStatus(active: true, expiresAt: DateTime(2027, 6), willRenew: true),
    );
    store.plansError = const PurchaseException(PurchaseErrorKind.network);
    await open(t);
    expect(_key('plus-paywall-load-error'), findsNothing);
    expect(_key('plus-paywall-status'), findsOneWidget);
    // The one place where it can be cancelled.
    expect(_key('plus-paywall-manage'), findsOneWidget);
  });

  testWidgets('a fault while loading says nothing of a purchase', (t) async {
    store.plansError = const PurchaseException(PurchaseErrorKind.unknown);
    await open(t);
    expect(_text(t, 'plus-paywall-load-error'), ru.plusPaywallLoadError);
  });

  testWidgets('plans that fail to load: error, retry; none on sale', (t) async {
    store.plansError = const PurchaseException(PurchaseErrorKind.network);
    await open(t);
    expect(
      _text(t, 'plus-paywall-load-error'),
      '${ru.plusPaywallLoadError} ${ru.plusPaywallErrorNetwork}',
    );
    // Restore and the links stay reachable without plans.
    expect(_key('plus-paywall-restore'), findsOneWidget);
    expect(_key('plus-paywall-terms'), findsOneWidget);
    expect(_key('plus-paywall-buy'), findsNothing);

    store.setPlans(const []);
    await t.tap(_key('plus-paywall-retry'));
    await t.pumpAndSettle();
    expect(_key('plus-paywall-no-plans'), findsOneWidget);
    expect(_key('plus-paywall-buy'), findsNothing);
    expect(_key('plus-paywall-legal'), findsNothing);
  });

  testWidgets('Google Play: its renewal terms; a plan without a trial', (
    t,
  ) async {
    store = FakePurchaseBackend(store: BillingStore.playStore)
      ..setPlans(const [
        PlusPlan(
          id: kTestMonthlyProductId,
          period: PlanPeriod.monthly,
          price: '79,99 ₴',
        ),
      ]);
    await open(t);
    // One piece: the sign of the currency stays with its number.
    expect(find.text(ru.plusPaywallPerMonth('79,99\u00A0₴')), findsOneWidget);
    expect(_text(t, 'plus-paywall-buy'), ru.plusPaywallSubscribe);
    expect(_text(t, 'plus-paywall-legal'), ru.plusPaywallLegalPlayStore);
  });

  testWidgets('terms and privacy open their pages', (t) async {
    final opened = <Uri>[];
    final prev = openExternalLink;
    openExternalLink = (u) async {
      opened.add(u);
      return true;
    };
    addTearDown(() => openExternalLink = prev);
    await open(t);
    await t.tap(_key('plus-paywall-terms'));
    await t.tap(_key('plus-paywall-privacy'));
    expect(opened, [plusTermsUrl('ru'), privacyPolicyUrl('ru')]);
  });

  testWidgets('with an account the purchase is traded for our token', (
    t,
  ) async {
    final backend = FakeTokenExchange(clock: () => now);
    await open(t, exchange: backend, account: (id: 'acct-7', session: 's-1'));
    await t.tap(_key('plus-paywall-buy'));
    await t.pumpAndSettle();
    expect(store.calls, contains('proof:acct-7'));
    final (session, proof) = backend.requests.single;
    expect(session, 's-1');
    expect(proof.appUserId, 'acct-7');
    expect(ents.value.source, PlusGrantSource.backend);
    expect(ents.value.token?.token, 'fake-token-for-acct-7');
    // The backend's grant outlives the store's view on this device.
    store.emit(PlusStatus.none);
    await t.pumpAndSettle();
    expect(ents.value.source, PlusGrantSource.backend);
  });

  testWidgets('a failed exchange keeps the store grant', (t) async {
    final backend = FakeTokenExchange(clock: () => now)
      ..nextError = const TokenExchangeException(TokenExchangeError.network);
    final c = await open(
      t,
      exchange: backend,
      account: (id: 'acct-7', session: 's-1'),
    );
    await t.tap(_key('plus-paywall-buy'));
    await t.pumpAndSettle();
    expect(ents.value.source, PlusGrantSource.store);
    expect(c.exchangeError, TokenExchangeError.network);
    expect(_text(t, 'plus-paywall-notice'), ru.plusPaywallPurchased);
  });

  group('PlusEntitlements', () {
    test('a store grant ends with its period', () {
      var clock = now;
      final e = PlusEntitlements(clock: () => clock)
        ..applyStore(PlusStatus(active: true, expiresAt: DateTime(2027)));
      expect(e.allows('ai'), isTrue);
      expect(e.allows('playback'), isFalse);
      clock = DateTime(2027, 1, 2);
      expect(e.allows('ai'), isFalse);
      e.applyStore(PlusStatus.none);
      expect(e.value.source, PlusGrantSource.none);
    });

    test('the token wins over the store and lives until its grace end', () {
      var clock = now;
      final e = PlusEntitlements(clock: () => clock)
        ..applyToken(
          EntitlementToken(
            token: 't',
            plan: 'plus',
            expiresAt: now.add(const Duration(days: 1)),
            graceUntil: now.add(const Duration(days: 8)),
          ),
        )
        ..applyStore(PlusStatus.none);
      expect(e.value.source, PlusGrantSource.backend);
      clock = now.add(const Duration(days: 3));
      expect(e.allows('cloud_sync'), isTrue);
      clock = now.add(const Duration(days: 9));
      expect(e.allows('cloud_sync'), isFalse);
      e.clear();
      expect(e.value.source, PlusGrantSource.none);
    });
  });

  group('account row (hidden until the launch, store builds only)', () {
    tearDown(() {
      debugKinolunePlusLaunched = null;
      debugPlusBillingFactory = null;
    });

    Future<void> pumpSlot(WidgetTester t) async {
      await t.pumpWidget(_app(const Scaffold(body: KinolunePlusAccountSlot())));
      await t.pumpAndSettle();
    }

    testWidgets('before the launch nothing, even with store billing', (
      t,
    ) async {
      debugPlusBillingFactory = () => store;
      await pumpSlot(t);
      expect(_key('kinolune-plus-account'), findsNothing);
      expect(_key('kinolune-plus-open'), findsNothing);
    });

    testWidgets('after the launch without store billing: only the badge', (
      t,
    ) async {
      debugKinolunePlusLaunched = true;
      debugPlusBillingFactory = () => null;
      await pumpSlot(t);
      expect(_key('kinolune-plus-account'), findsOneWidget);
      expect(_key('kinolune-plus-open'), findsNothing);
    });

    testWidgets(
      'after the launch: the button opens the paywall in store builds',
      (t) async {
        debugKinolunePlusLaunched = true;
        debugPlusBillingFactory = () => store;
        await pumpSlot(t);
        if (AppFlavor.isFull) {
          // ADR-0208: full builds never offer store purchases.
          expect(_key('kinolune-plus-open'), findsNothing);
          return;
        }
        // The account is free: no badge on its row (DSN-054).
        expect(_key('kinolune-plus-badge'), findsNothing);
        expect(
          find.descendant(
            of: _key('kinolune-plus-open'),
            matching: find.text(ru.plusCheckoutGet(kPlusName)),
          ),
          findsOneWidget,
        );
        await t.tap(_key('kinolune-plus-open'));
        await t.pumpAndSettle();
        expect(_key('plus-paywall'), findsOneWidget);
        expect(_key('plus-paywall-plan-annual'), findsOneWidget);
      },
    );

    testWidgets('one card: the account, under it the subscription (DSN-076)', (
      t,
    ) async {
      if (AppFlavor.isFull) return;
      debugKinolunePlusLaunched = true;
      debugPlusBillingFactory = () => store;
      addTearDown(plusEntitlements.clear);
      await pumpSlot(t);
      final row = _key('kinolune-plus-open');
      Finder within(String s) =>
          find.descendant(of: row, matching: find.text(s));
      expect(
        find.ancestor(of: row, matching: find.byType(AccountCard)),
        findsOneWidget,
      );
      expect(find.byType(KButton), findsNothing);
      // What it gives; for who has it, until when.
      expect(within(ru.plusPaywallFeatureRemote), findsOneWidget);
      plusEntitlements.applyStore(
        PlusStatus(active: true, expiresAt: DateTime(2099, 2, 3)),
      );
      await t.pumpAndSettle();
      expect(within(kPlusName), findsOneWidget);
      final until = ru.plusPaywallActive('|').split('|').first;
      expect(
        find.descendant(
          of: row,
          matching: find.textContaining(RegExp('^$until.*2099')),
        ),
        findsOneWidget,
      );
    });

    testWidgets('the prices stay when the page is built again (SUB-016)', (
      t,
    ) async {
      if (AppFlavor.isFull) return;
      debugKinolunePlusLaunched = true;
      debugPlusBillingFactory = FakePurchaseBackend.new;
      await pumpSlot(t);
      await t.tap(_key('kinolune-plus-open'));
      await t.pumpAndSettle();
      expect(_key('plus-paywall-plan-annual'), findsOneWidget);
      // Turning the phone or another theme builds every route anew.
      await pumpSlot(t);
      expect(_key('plus-paywall-plan-annual'), findsOneWidget);
      await t.ensureVisible(_key('plus-paywall-buy'));
      await t.tap(_key('plus-paywall-buy'));
      await t.pumpAndSettle();
      expect(_text(t, 'plus-paywall-notice'), ru.plusPaywallPurchased);
    });

    test('from the start the store status feeds the entitlements', () async {
      addTearDown(debugResetPlusStore);
      final until = DateTime.now().add(const Duration(days: 30));
      final s = FakePurchaseBackend(
        status: PlusStatus(
          active: true,
          expiresAt: until,
          willRenew: true,
          productId: kTestMonthlyProductId,
        ),
      );
      debugPlusBillingFactory = () => s;
      await startPlusStoreSync();
      expect(plusEntitlements.value.source, PlusGrantSource.store);
      expect(plusEntitlements.allows('cloud_sync'), isTrue);
      // An expiry or a refund the store reports by itself.
      s.emit(PlusStatus.none);
      await Future<void>.delayed(Duration.zero);
      expect(plusEntitlements.allows('cloud_sync'), isFalse);
    });

    // BUG-455: the store says nothing about the end by itself.
    testWidgets('the end is noticed with no paywall open', (t) async {
      addTearDown(debugResetPlusStore);
      final s = FakePurchaseBackend(
        status: PlusStatus(
          active: true,
          expiresAt: DateTime.now().add(const Duration(minutes: 5)),
          willRenew: false,
          productId: kTestMonthlyProductId,
        ),
      );
      debugPlusBillingFactory = () => s;
      await startPlusStoreSync();
      var told = 0;
      void onChange() => told++;
      plusEntitlements.addListener(onChange);
      s.expire();
      await t.pump(const Duration(minutes: 4));
      expect(plusEntitlements.value.source, PlusGrantSource.store);
      await t.pump(const Duration(minutes: 2));
      expect(plusEntitlements.value.source, PlusGrantSource.none);
      expect(told, 1);
      plusEntitlements.removeListener(onChange);
    });

    testWidgets('back in the app the store is asked again', (t) async {
      addTearDown(debugResetPlusStore);
      final s = FakePurchaseBackend(
        status: PlusStatus(
          active: true,
          expiresAt: DateTime.now().add(const Duration(days: 30)),
          willRenew: true,
          productId: kTestMonthlyProductId,
        ),
      );
      debugPlusBillingFactory = () => s;
      await startPlusStoreSync();
      s.expire();
      t.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump();
      expect(plusEntitlements.value.source, PlusGrantSource.none);
    });

    test('without store billing there is nothing to sync', () async {
      addTearDown(debugResetPlusStore);
      debugPlusBillingFactory = () => null;
      await startPlusStoreSync();
      expect(plusEntitlements.value.source, PlusGrantSource.none);
    });

    test('a full build has no store billing of its own', () {
      if (!AppFlavor.isFull) return;
      expect(plusBilling(), isNull);
    });
  });
}

// SPDX-License-Identifier: MPL-2.0

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:in_app_purchase_storekit/store_kit_2_wrappers.dart';
import 'package:pa_purchases/pa_purchases.dart';
import 'package:pa_store_billing/pa_store_billing.dart';
import 'package:pa_store_billing/src/store_kit.dart';
import 'package:pa_store_billing/src/store_kit_backend.dart' show statusOf;

const _account = '6f1c2b9e-0d4a-4c1e-9b7a-1f2e3d4c5b6a';
final _ends = DateTime.utc(2027, 1, 31, 12);

SK2Product _product(
  String id,
  String price, {
  SK2SubscriptionOfferPaymentMode mode =
      SK2SubscriptionOfferPaymentMode.freeTrial,
}) => SK2Product(
  id: id,
  displayName: 'Kinolune+',
  displayPrice: price,
  description: '',
  price: 1.99,
  type: SK2ProductType.autoRenewable,
  priceLocale: SK2PriceLocale(currencyCode: 'USD', currencySymbol: r'$'),
  subscription: SK2SubscriptionInfo(
    subscriptionGroupID: '1',
    subscriptionPeriod: const SK2SubscriptionPeriod(
      value: 1,
      unit: SK2SubscriptionPeriodUnit.month,
    ),
    promotionalOffers: [
      SK2SubscriptionOffer(
        price: 0,
        type: SK2SubscriptionOfferType.introductory,
        period: const SK2SubscriptionPeriod(
          value: 1,
          unit: SK2SubscriptionPeriodUnit.month,
        ),
        periodCount: 1,
        paymentMode: mode,
      ),
    ],
  ),
);

SignedTransaction _signed({
  String id = '2000000000000001',
  String product = PlusProducts.monthly,
  DateTime? ends,
  bool trial = false,
  bool refunded = false,
}) => SignedTransaction(
  id: id,
  productId: product,
  jws: 'signed.$id.sig',
  json: jsonEncode({
    'transactionId': id,
    'productId': product,
    'expiresDate': (ends ?? _ends).millisecondsSinceEpoch,
    if (trial) 'offerDiscountType': 'FREE_TRIAL',
    if (refunded) 'revocationDate': 1,
  }),
);

class _Kit implements StoreKit {
  List<SK2Product> sold = [
    _product(PlusProducts.annual, r'$19.99'),
    _product(PlusProducts.monthly, r'$1.99'),
  ];
  bool eligible = true, pays = true;
  Object result = SheetResult.bought;
  SignedTransaction? brings = _signed(trial: true);
  List<SignedTransaction> has = [];
  final finished = <String>[], sheets = <(String, String?)>[];
  PlatformException? syncError, productsError;
  final news = StreamController<void>.broadcast();

  @override
  Future<List<SK2Product>> products(List<String> ids) async {
    if (productsError case final e?) throw e;
    return sold;
  }

  @override
  Future<bool> trialEligible(String productId) async => eligible;

  @override
  Future<SheetResult> purchase(String productId, {String? account}) async {
    sheets.add((productId, account));
    if (result case final PlatformException e) throw e;
    if (result == SheetResult.bought && brings != null) has = [...has, brings!];
    return result as SheetResult;
  }

  @override
  Future<List<SignedTransaction>> entitlements() async => has;

  @override
  Future<List<SignedTransaction>> unfinished() async => [
    for (final t in has)
      if (!finished.contains(t.id)) t,
  ];

  @override
  Future<void> finish(SignedTransaction t) async => finished.add(t.id);

  @override
  Future<void> sync() async {
    if (syncError case final e?) throw e;
  }

  @override
  Future<bool> canPay() async => pays;

  bool? renews;
  String? managed;
  final asked = <String>[];

  @override
  Future<bool?> willRenew(String productId) async {
    asked.add(productId);
    return renews;
  }

  @override
  Future<bool> manage(String? productId) async {
    managed = productId;
    return true;
  }

  @override
  Stream<void> get updates => news.stream;
}

void main() {
  late _Kit kit;
  late StoreKitBackend store;
  setUp(() => store = StoreKitBackend(kit = _Kit()));

  test('only on Apple devices, and without any key', () {
    PurchaseBackend? on(TargetPlatform p, {bool web = false}) =>
        createStoreBillingFor(p, const StoreBillingConfig(), web: web);
    expect(on(TargetPlatform.iOS), isA<StoreKitBackend>());
    expect(on(TargetPlatform.macOS), isA<StoreKitBackend>());
    for (final p in [
      TargetPlatform.android,
      TargetPlatform.windows,
      TargetPlatform.linux,
    ]) {
      expect(on(p), isNull, reason: p.name);
    }
    expect(on(TargetPlatform.iOS, web: true), isNull);
  });

  test('the plans: the price of the store, the month first', () async {
    final plans = await store.plans();
    expect(plans.map((p) => p.period), PlanPeriod.values);
    expect(plans.map((p) => p.price), [r'$1.99', r'$19.99']);
    expect(plans.map((p) => p.freeTrial), everyElement(FreeTrial.oneMonth));
  });

  test('no trial is promised to who had it, nor a discount as one', () async {
    kit.eligible = false;
    expect((await store.plans()).map((p) => p.freeTrial), [null, null]);
    kit
      ..eligible = true
      ..sold = [
        _product(
          PlusProducts.monthly,
          r'$1.99',
          mode: SK2SubscriptionOfferPaymentMode.payAsYouGo,
        ),
      ];
    expect((await store.plans()).single.freeTrial, isNull);
  });

  test('whether Apple renews it is asked only with a subscription', () async {
    expect((await store.status()).willRenew, isNull);
    expect(kit.asked, isEmpty);
    kit.has = [_signed()];
    for (final renews in [true, false, null]) {
      kit.renews = renews;
      expect((await store.status()).willRenew, renews);
    }
    expect(kit.asked.toSet(), {(await store.status()).productId});
    expect(await store.manage(), isTrue);
    expect(kit.managed, kit.has.single.productId);
  });

  test('a purchase names the account and brings what Apple signed', () async {
    final plan = (await store.plans()).first;
    await store.bindAccount(
      const PurchaseBinding(accountId: 'acc', purchaseRef: _account),
    );
    final done = await store.buy(plan) as PurchaseCompleted;
    expect(kit.sheets, [(PlusProducts.monthly, _account)]);
    expect(done.status.active, isTrue);
    expect(done.status.inTrial, isTrue);
    expect(done.status.expiresAt, _ends);
    expect(
      done.receipt,
      const StoreReceipt.appStoreSigned('signed.2000000000000001.sig'),
    );
    expect(kit.finished, ['2000000000000001']);
  });

  test('closed, waiting, not allowed, failed: each is itself', () async {
    final plan = (await store.plans()).first;
    kit.result = SheetResult.cancelled;
    expect(await store.buy(plan), isA<PurchaseCancelled>());
    kit.result = PlatformException(code: 'userCancelled', message: 'x');
    expect(await store.buy(plan), isA<PurchaseCancelled>());
    kit.result = SheetResult.pending;
    expect(await store.buy(plan), isA<PurchasePending>());

    Future<PurchaseErrorKind> failed(Object result) async {
      kit.result = result;
      return (await store.buy(plan) as PurchaseFailed).error.kind;
    }

    expect(
      await failed(SheetResult.unverified),
      PurchaseErrorKind.storeProblem,
    );
    for (final (said, kind) in [
      ('networkError(Error Domain=…)', PurchaseErrorKind.network),
      ('purchaseNotAllowed', PurchaseErrorKind.notAllowed),
      ('productUnavailable', PurchaseErrorKind.productUnavailable),
      ('notAvailableInStorefront', PurchaseErrorKind.productUnavailable),
      ('something else', PurchaseErrorKind.unknown),
    ]) {
      expect(
        await failed(PlatformException(code: said, message: 'StoreKit')),
        kind == PurchaseErrorKind.unknown
            ? PurchaseErrorKind.storeProblem
            : kind,
        reason: said,
      );
    }
    expect(kit.finished, isEmpty);
    kit
      ..pays = false
      ..sheets.clear();
    expect(await failed(SheetResult.bought), PurchaseErrorKind.notAllowed);
    expect(kit.sheets, isEmpty, reason: 'no sheet that cannot end well');
  });

  test('nothing on sale: no plans, and no word about the account', () async {
    kit.productsError = PlatformException(code: 'storekit_no_response');
    expect(await store.plans(), isEmpty);
  });

  test('a plan that is not sold here is said as such', () async {
    kit.productsError = PlatformException(
      code: 'storekit2_products_error',
      message: 'notAvailableInStorefront',
    );
    await expectLater(
      store.plans(),
      throwsA(
        isA<PurchaseException>().having(
          (e) => e.kind,
          'kind',
          PurchaseErrorKind.productUnavailable,
        ),
      ),
    );
  });

  test(
    'the status: the one that lasts longest, never a refunded one',
    () async {
      expect(await store.status(), PlusStatus.none);
      kit.has = [
        _signed(refunded: true),
        _signed(id: '2', product: 'somebody.else'),
      ];
      expect(await store.status(), PlusStatus.none);
      final year = _ends.add(const Duration(days: 365));
      kit.has = [
        _signed(id: '3'),
        _signed(id: '4', product: PlusProducts.annual, ends: year),
      ];
      final s = await store.status();
      expect((s.productId, s.expiresAt), (PlusProducts.annual, year));
      expect(await store.receipts(), hasLength(2));
    },
  );

  test('a transaction that cannot be read is still a subscription', () {
    const t = SignedTransaction(
      id: '1',
      productId: PlusProducts.monthly,
      json: 'not json',
      jws: 'x',
    );
    expect(statusOf(t)?.active, isTrue);
  });

  test('restore: a closed sign-in is not an error, no network is', () async {
    kit
      ..has = [_signed()]
      ..syncError = PlatformException(code: 'userCancelled');
    expect((await store.restore()).active, isTrue);
    kit.syncError = PlatformException(code: 'networkError(…)');
    await expectLater(store.restore(), throwsA(isA<PurchaseException>()));
  });

  test('a renewal or an approval tells itself, and is finished', () async {
    final said = <PlusStatus>[];
    final sub = store.statusChanges.listen(said.add);
    await pumpEventQueue();
    expect(said, isEmpty);
    kit
      ..has = [_signed(id: '9')]
      ..news.add(null);
    await pumpEventQueue();
    expect(said.single.active, isTrue);
    expect(kit.finished, ['9']);
    await sub.cancel();
  });
}

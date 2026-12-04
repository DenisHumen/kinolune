// SPDX-License-Identifier: MPL-2.0

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_purchases/pa_purchases.dart';
import 'package:pa_store_billing/pa_store_billing.dart';
import 'package:pa_store_billing/src/mapping.dart';
import 'package:purchases_flutter/purchases_flutter.dart' as rc;

rc.EntitlementInfo _entitlement({
  bool active = true,
  rc.PeriodType type = rc.PeriodType.normal,
  String? expires = '2027-01-03T12:00:00Z',
}) => rc.EntitlementInfo(
  'plus',
  active,
  true,
  '2026-12-03T12:00:00Z',
  '2026-12-03T12:00:00Z',
  kTestMonthlyProductId,
  true,
  periodType: type,
  expirationDate: expires,
);

PlatformException _error(rc.PurchasesErrorCode code) =>
    PlatformException(code: '${code.index}', message: code.name);

void main() {
  test('the same factory signature as the default variant', () {
    const StoreBillingFactory factory = createStoreBilling;
    expect(factory, isNotNull);
    expect(storeBillingVariant, 'revenuecat');
  });

  test('a store per platform, none without a key or a store', () {
    const keys = StoreBillingConfig(
      appleApiKey: 'appl_test', // gitleaks:allow
      googleApiKey: 'goog_test', // gitleaks:allow
    );
    expect(
      createStoreBillingFor(TargetPlatform.iOS, keys)?.store,
      BillingStore.appStore,
    );
    expect(
      createStoreBillingFor(TargetPlatform.macOS, keys)?.store,
      BillingStore.appStore,
    );
    expect(
      createStoreBillingFor(TargetPlatform.android, keys)?.store,
      BillingStore.playStore,
    );
    expect(createStoreBillingFor(TargetPlatform.linux, keys), isNull);
    expect(createStoreBillingFor(TargetPlatform.windows, keys), isNull);
    expect(createStoreBillingFor(TargetPlatform.iOS, keys, web: true), isNull);
    expect(
      createStoreBillingFor(TargetPlatform.android, const StoreBillingConfig()),
      isNull,
    );
  });

  test('entitlement → status', () {
    expect(statusOfEntitlement(null), PlusStatus.none);
    expect(statusOfEntitlement(_entitlement(active: false)), PlusStatus.none);
    final trial = statusOfEntitlement(_entitlement(type: rc.PeriodType.trial));
    expect(trial.active, isTrue);
    expect(trial.inTrial, isTrue);
    expect(trial.willRenew, isTrue);
    expect(trial.expiresAt, DateTime.utc(2027, 1, 3, 12));
    expect(trial.productId, kTestMonthlyProductId);
    expect(statusOfEntitlement(_entitlement()).inTrial, isFalse);
  });

  test('cancel and pending are outcomes, the rest are errors', () {
    expect(
      outcomeOfError(_error(rc.PurchasesErrorCode.purchaseCancelledError)),
      isA<PurchaseCancelled>(),
    );
    expect(
      outcomeOfError(_error(rc.PurchasesErrorCode.paymentPendingError)),
      isA<PurchasePending>(),
    );
    final failed =
        outcomeOfError(_error(rc.PurchasesErrorCode.networkError))
            as PurchaseFailed;
    expect(failed.error.kind, PurchaseErrorKind.network);
  });

  test('error kinds', () {
    final cases = {
      rc.PurchasesErrorCode.offlineConnectionError: PurchaseErrorKind.network,
      rc.PurchasesErrorCode.purchaseNotAllowedError:
          PurchaseErrorKind.notAllowed,
      rc.PurchasesErrorCode.productNotAvailableForPurchaseError:
          PurchaseErrorKind.productUnavailable,
      rc.PurchasesErrorCode.productAlreadyPurchasedError:
          PurchaseErrorKind.alreadyOwned,
      rc.PurchasesErrorCode.storeProblemError: PurchaseErrorKind.storeProblem,
      rc.PurchasesErrorCode.unknownError: PurchaseErrorKind.unknown,
    };
    for (final MapEntry(:key, :value) in cases.entries) {
      expect(errorKindOf(key), value, reason: key.name);
      expect(exceptionOf(_error(key)).kind, value, reason: key.name);
    }
  });

  test('free intro offer → trial; paid or ineligible → none', () {
    const free = rc.IntroductoryPrice(
      0,
      r'$0.00',
      'P1M',
      1,
      rc.PeriodUnit.month,
      1,
    );
    const paid = rc.IntroductoryPrice(
      0.99,
      r'$0.99',
      'P1M',
      1,
      rc.PeriodUnit.month,
      1,
    );
    rc.StoreProduct product(rc.IntroductoryPrice? intro) => rc.StoreProduct(
      kTestMonthlyProductId,
      'Kinolune+',
      'Kinolune+ monthly',
      1.99,
      r'$1.99',
      'USD',
      introductoryPrice: intro,
    );
    expect(trialOf(product(free)), FreeTrial.oneMonth);
    expect(trialOf(product(free), iosEligible: false), isNull);
    expect(trialOf(product(paid)), isNull);
    expect(trialOf(product(null)), isNull);
  });

  test('only App Store transactions become claim receipts (SUB-033)', () {
    expect(
      receiptOf(BillingStore.appStore, '2000000123456789'),
      const StoreReceipt.appStore('2000000123456789'),
    );
    expect(receiptOf(BillingStore.appStore, ''), isNull);
    expect(receiptOf(BillingStore.playStore, 'GPA.1234-5678'), isNull);
  });
}

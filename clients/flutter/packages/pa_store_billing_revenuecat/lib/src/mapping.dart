// SPDX-License-Identifier: MPL-2.0
//
// SUB-016: RevenueCat models → the store-neutral pa_purchases models. Pure
// functions, tested without a store.

import 'package:flutter/services.dart' show PlatformException;
import 'package:pa_purchases/pa_purchases.dart';
import 'package:purchases_flutter/purchases_flutter.dart' as rc;

/// The trial a product offers on this device, or null.
///
/// App Store: the introductory price when it is free and [iosEligible]
/// (StoreKit tells whether this Apple ID may still get it). Google Play:
/// the default option's free phase; Play only offers the options this user
/// is eligible for.
FreeTrial? trialOf(rc.StoreProduct product, {bool iosEligible = true}) {
  final intro = product.introductoryPrice;
  if (intro != null && intro.price == 0 && iosEligible) {
    final unit = trialUnitOf(intro.periodUnit);
    if (unit != null && intro.periodNumberOfUnits > 0) {
      return FreeTrial(intro.periodNumberOfUnits, unit);
    }
  }
  final free = product.defaultOption?.freePhase?.billingPeriod;
  if (free != null) {
    final unit = trialUnitOf(free.unit);
    if (unit != null && free.value > 0) return FreeTrial(free.value, unit);
  }
  return null;
}

TrialUnit? trialUnitOf(rc.PeriodUnit unit) => switch (unit) {
  rc.PeriodUnit.day => TrialUnit.day,
  rc.PeriodUnit.week => TrialUnit.week,
  rc.PeriodUnit.month => TrialUnit.month,
  rc.PeriodUnit.year => TrialUnit.year,
  rc.PeriodUnit.unknown => null,
};

/// The Kinolune+ status in RevenueCat's customer info.
PlusStatus statusOf(rc.CustomerInfo info, String entitlementId) =>
    statusOfEntitlement(info.entitlements.active[entitlementId]);

PlusStatus statusOfEntitlement(rc.EntitlementInfo? e) {
  if (e == null || !e.isActive) return PlusStatus.none;
  final expires = e.expirationDate;
  return PlusStatus(
    active: true,
    expiresAt: expires == null ? null : DateTime.tryParse(expires),
    inTrial: e.periodType == rc.PeriodType.trial,
    willRenew: e.willRenew,
    productId: e.productIdentifier,
  );
}

/// What a RevenueCat error means for the paywall.
PurchaseErrorKind errorKindOf(rc.PurchasesErrorCode code) => switch (code) {
  rc.PurchasesErrorCode.networkError ||
  rc.PurchasesErrorCode.offlineConnectionError ||
  rc.PurchasesErrorCode.productRequestTimeout => PurchaseErrorKind.network,
  rc.PurchasesErrorCode.purchaseNotAllowedError ||
  rc.PurchasesErrorCode.insufficientPermissionsError =>
    PurchaseErrorKind.notAllowed,
  rc.PurchasesErrorCode.productNotAvailableForPurchaseError ||
  rc.PurchasesErrorCode.ineligibleError => PurchaseErrorKind.productUnavailable,
  rc.PurchasesErrorCode.productAlreadyPurchasedError ||
  rc.PurchasesErrorCode.receiptAlreadyInUseError ||
  rc.PurchasesErrorCode.receiptInUseByOtherSubscriberError =>
    PurchaseErrorKind.alreadyOwned,
  rc.PurchasesErrorCode.storeProblemError ||
  rc.PurchasesErrorCode.configurationError ||
  rc.PurchasesErrorCode.invalidCredentialsError ||
  rc.PurchasesErrorCode.apiEndpointBlocked => PurchaseErrorKind.storeProblem,
  _ => PurchaseErrorKind.unknown,
};

/// A failed SDK call as [PurchaseException].
PurchaseException exceptionOf(PlatformException e) => PurchaseException(
  errorKindOf(rc.PurchasesErrorHelper.getErrorCode(e)),
  e.message,
);

/// How a failed purchase ended: cancelled and pending are not errors.
PurchaseOutcome outcomeOfError(PlatformException e) {
  final code = rc.PurchasesErrorHelper.getErrorCode(e);
  return switch (code) {
    rc.PurchasesErrorCode.purchaseCancelledError => const PurchaseCancelled(),
    rc.PurchasesErrorCode.paymentPendingError => const PurchasePending(),
    _ => PurchaseFailed(PurchaseException(errorKindOf(code), e.message)),
  };
}

/// The store id of a RevenueCat purchase for our backend's `claim`
/// (SUB-033). On the App Store RevenueCat reports the StoreKit transaction
/// id. On Google Play its transaction id is not documented as the purchase
/// token the backend needs, so none is sent: RevenueCat's own notification
/// binds that purchase by the `app_user_id` set by `RevenueCatBackend.bindAccount`.
///
/// The signed StoreKit transaction (`jwsRepresentation`,
/// `StoreReceipt.appStoreSigned`) would bind even a purchase that names no
/// account at once, but purchases_flutter 12.1 does not expose it
/// (`StoreTransaction` has only the id, product and date). So the bare id
/// is sent: it binds when the SDK set our account id (a UUID, its
/// `app_user_id` after `logIn`) as `appAccountToken`; otherwise the backend
/// answers `refused: signed transaction required` and RevenueCat's webhook
/// binds the purchase a moment later (the app refreshes the status then).
StoreReceipt? receiptOf(BillingStore store, String transactionId) =>
    store == BillingStore.appStore && transactionId.isNotEmpty
    ? StoreReceipt.appStore(transactionId)
    : null;

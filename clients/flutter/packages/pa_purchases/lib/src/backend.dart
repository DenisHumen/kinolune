// SPDX-License-Identifier: MPL-2.0
//
// SUB-016: the seam between the paywall and a store SDK. The app talks only
// to [PurchaseBackend]; the RevenueCat implementation lives in the
// `pa_store_billing` variant that store builds link (ADR-0220), tests use
// `FakePurchaseBackend`.

import 'models.dart';

/// The store's billing for Kinolune+ on this device.
abstract interface class PurchaseBackend {
  /// Which store this is (the paywall names it in "manage in …").
  BillingStore get store;

  /// The plans on sale here, with store prices and the trial this user may
  /// still get. Throws [PurchaseException].
  Future<List<PlusPlan>> plans();

  /// The subscription as the store knows it now. Throws [PurchaseException].
  Future<PlusStatus> status();

  /// Opens the store's purchase sheet for [plan]. Never throws: failures
  /// come back as [PurchaseFailed].
  Future<PurchaseOutcome> buy(PlusPlan plan);

  /// "Restore purchases": asks the store for this user's purchases again
  /// (a new device, a reinstall). Throws [PurchaseException].
  Future<PlusStatus> restore();

  /// Status changes the store reports by itself (renewal, expiry, refund,
  /// an Ask to Buy approved later).
  Stream<PlusStatus> get statusChanges;

  /// What our backend needs to check the purchase itself (SUB-024): the
  /// store and the purchaser id. [accountId] links the store purchases to
  /// a Kinolune account first (RevenueCat `logIn`), so the backend finds
  /// them by that id. Throws [PurchaseException].
  Future<StoreProof> proof({required String accountId});
}

/// Who bought, so our backend can look the purchase up at the store or in
/// RevenueCat (never a receipt the client could forge on its own).
final class StoreProof {
  const StoreProof({required this.store, required this.appUserId});

  final BillingStore store;

  /// The purchaser id in RevenueCat (equal to the account id after
  /// [PurchaseBackend.proof] linked them).
  final String appUserId;

  @override
  bool operator ==(Object other) =>
      other is StoreProof &&
      other.store == store &&
      other.appUserId == appUserId;

  @override
  int get hashCode => Object.hash(store, appUserId);
}

/// What a store build needs to set its billing up. Keys come from the
/// build (`--dart-define`), never from the repository.
final class StoreBillingConfig {
  const StoreBillingConfig({
    this.appleApiKey = '',
    this.googleApiKey = '',
    this.entitlementId = 'plus',
  });

  /// From `--dart-define=KINOLUNE_REVENUECAT_APPLE_KEY=…` and
  /// `KINOLUNE_REVENUECAT_GOOGLE_KEY=…` (RevenueCat public SDK keys; use the
  /// sandbox/test-store ones until the owner launches Kinolune+).
  const StoreBillingConfig.fromEnvironment()
    : appleApiKey = const String.fromEnvironment(
        'KINOLUNE_REVENUECAT_APPLE_KEY',
      ),
      googleApiKey = const String.fromEnvironment(
        'KINOLUNE_REVENUECAT_GOOGLE_KEY',
      ),
      entitlementId = 'plus';

  /// RevenueCat public SDK key of the App Store app; empty = not set up.
  final String appleApiKey;

  /// RevenueCat public SDK key of the Google Play app; empty = not set up.
  final String googleApiKey;

  /// The RevenueCat entitlement that means "Kinolune+".
  final String entitlementId;
}

/// What both `pa_store_billing` variants export as `createStoreBilling`:
/// the billing of this build and platform, or null when there is none
/// (full builds, desktops without a store, a build without keys).
typedef StoreBillingFactory =
    PurchaseBackend? Function(StoreBillingConfig config);

/// Who a store purchase is for (SUB-033, ADR-0217): our backend binds a
/// purchase to an account only through the store's own fields, never on
/// the client's word.
final class PurchaseBinding {
  const PurchaseBinding({required this.accountId, required this.purchaseRef});

  /// The Kinolune account id (RevenueCat `app_user_id` via `logIn`).
  final String accountId;

  /// The account's opaque purchase reference (`purchase_ref` of
  /// `GET /v1/account`, a UUID): StoreKit `appAccountToken`, Google Play
  /// `obfuscatedAccountId`. Not the account id, so the stores never see
  /// it.
  final String purchaseRef;

  @override
  bool operator ==(Object other) =>
      other is PurchaseBinding &&
      other.accountId == accountId &&
      other.purchaseRef == purchaseRef;

  @override
  int get hashCode => Object.hash(accountId, purchaseRef);

  @override
  String toString() => 'PurchaseBinding(…)';
}

/// A [PurchaseBackend] that can tie the next purchases to a Kinolune
/// account before the store sheet opens. Optional: billing without it
/// still sells, and the backend binds such purchases only through `claim`.
abstract interface class AccountBoundPurchases {
  /// Ties the purchases from now on to [binding]: StoreKit
  /// `appAccountToken`, Play `obfuscatedAccountId`, or the purchaser id of
  /// the billing service (RevenueCat `logIn`). Throws [PurchaseException].
  Future<void> bindAccount(PurchaseBinding binding);
}

/// A [PurchaseBackend] that has the store's own signed proof of what is
/// active now. A subscription bought before the sign-in, or on another
/// device, reaches the account by it: the app claims it after a restore and
/// when somebody signs in.
abstract interface class SignedPurchases {
  /// Of the active subscriptions; empty without one. Throws
  /// [PurchaseException].
  Future<List<StoreReceipt>> receipts();
}

/// A [PurchaseBackend] whose store shows the subscription over the app,
/// where it is changed and cancelled (SUB-049).
abstract interface class ManagedSubscription {
  /// Comes back when that window is closed. False: it cannot open here, and
  /// the page of the store in a browser is the way.
  Future<bool> manage();
}

// SPDX-License-Identifier: MPL-2.0
//
// SUB-016: what the app knows about Kinolune+ plans and the user's
// subscription, independent of the store SDK behind it.

/// The billing system a [PurchaseBackend] talks to.
enum BillingStore {
  /// App Store (StoreKit 2): iPhone, iPad, Apple TV, Mac App Store.
  appStore,

  /// Google Play Billing: Android phones and Android TV.
  playStore,

  /// A fake or a local StoreKit configuration file (tests, Xcode).
  test,
}

/// How often a plan renews.
enum PlanPeriod { monthly, annual }

/// The unit of a free trial's length, as the store reports it.
enum TrialUnit { day, week, month, year }

/// A free introductory period, e.g. "1 month free".
final class FreeTrial {
  const FreeTrial(this.count, this.unit);

  /// The usual Kinolune+ trial (docs/research/04: one month).
  static const oneMonth = FreeTrial(1, TrialUnit.month);

  final int count;
  final TrialUnit unit;

  @override
  bool operator ==(Object other) =>
      other is FreeTrial && other.count == count && other.unit == unit;

  @override
  int get hashCode => Object.hash(count, unit);

  @override
  String toString() => 'FreeTrial($count ${unit.name})';
}

/// A plan the user can buy, as the store offers it on this device.
final class PlusPlan {
  const PlusPlan({
    required this.id,
    required this.period,
    required this.price,
    this.freeTrial,
  });

  /// The store's product id (opaque to the app).
  final String id;

  final PlanPeriod period;

  /// The localized price the store shows, e.g. "$1.99" or "79,99 ₴".
  /// Always from the store, never a constant of the app (Apple 3.1.2,
  /// Play policy: the user sees the price they will pay).
  final String price;

  /// The free trial this user may still get on this plan; null when the
  /// plan has none or the user already used it.
  final FreeTrial? freeTrial;

  @override
  String toString() => 'PlusPlan($id, ${period.name}, $price, $freeTrial)';
}

/// The user's Kinolune+ subscription as the store (through RevenueCat)
/// knows it on this device.
final class PlusStatus {
  const PlusStatus({
    required this.active,
    this.expiresAt,
    this.inTrial = false,
    this.willRenew,
    this.productId,
  });

  /// No subscription.
  static const none = PlusStatus(active: false);

  /// Whether Kinolune+ is active now (paid or in the free trial).
  final bool active;

  /// When the current period ends; null for no subscription.
  final DateTime? expiresAt;

  /// Whether the current period is the free trial.
  final bool inTrial;

  /// Whether the store renews it at [expiresAt]: false after a cancel, null
  /// when the store does not say.
  final bool? willRenew;

  /// The product that gives it, e.g. the monthly plan's id.
  final String? productId;

  PlusStatus renewing(bool? willRenew) => PlusStatus(
    active: active,
    expiresAt: expiresAt,
    inTrial: inTrial,
    willRenew: willRenew,
    productId: productId,
  );

  @override
  bool operator ==(Object other) =>
      other is PlusStatus &&
      other.active == active &&
      other.expiresAt == expiresAt &&
      other.inTrial == inTrial &&
      other.willRenew == willRenew &&
      other.productId == productId;

  @override
  int get hashCode =>
      Object.hash(active, expiresAt, inTrial, willRenew, productId);

  @override
  String toString() =>
      'PlusStatus(active: $active, expiresAt: $expiresAt, inTrial: $inTrial, '
      'willRenew: $willRenew, productId: $productId)';
}

/// Why a store call failed, in terms the paywall can explain.
enum PurchaseErrorKind {
  /// No connection to the store.
  network,

  /// The store itself failed or is not set up on this device (signed out,
  /// region, a broken StoreKit/Play Billing state).
  storeProblem,

  /// Purchases are not allowed here (parental controls, Screen Time,
  /// a managed device).
  notAllowed,

  /// The plan is not sold to this user or in this region.
  productUnavailable,

  /// The store says the user already owns it: restore instead.
  alreadyOwned,

  /// Anything else.
  unknown,
}

/// A failed store call.
final class PurchaseException implements Exception {
  const PurchaseException(this.kind, [this.detail]);

  final PurchaseErrorKind kind;

  /// The store's message, for logs only (not shown as is: not translated).
  final String? detail;

  @override
  String toString() =>
      'PurchaseException(${kind.name}${detail == null ? '' : ': $detail'})';
}

/// How a purchase ended.
sealed class PurchaseOutcome {
  const PurchaseOutcome();
}

/// Bought: the subscription (or its trial) is active.
final class PurchaseCompleted extends PurchaseOutcome {
  const PurchaseCompleted(this.status, {this.receipt});
  final PlusStatus status;

  /// The store's id of this purchase, when the billing knows it: the app
  /// asks our backend to check it at once (`claim`, SUB-033) instead of
  /// waiting for the store's notification.
  final StoreReceipt? receipt;
}

/// The user closed the store's sheet: nothing happened, nothing to say.
final class PurchaseCancelled extends PurchaseOutcome {
  const PurchaseCancelled();
}

/// Waiting for someone else (Ask to Buy, a slow payment method): the
/// status arrives later through [PurchaseBackend.statusChanges].
final class PurchasePending extends PurchaseOutcome {
  const PurchasePending();
}

/// The store refused or failed.
final class PurchaseFailed extends PurchaseOutcome {
  const PurchaseFailed(this.error);
  final PurchaseException error;
}

/// The store's own id of a purchase, for our backend's `claim` (SUB-033):
/// the backend asks the store about it server to server and binds it to
/// the account only if the store names this account or nobody. Never a
/// receipt the client could forge.
final class StoreReceipt {
  const StoreReceipt({required this.source, required this.id});

  /// App Store: the transaction id (StoreKit 2). The backend binds a
  /// purchase by the bare number only when the purchase names the account
  /// (`appAccountToken`); otherwise it answers `refused: signed transaction
  /// required` and the store's notification (RevenueCat) binds it later.
  const StoreReceipt.appStore(String transactionId)
    : this(source: 'apple', id: transactionId);

  /// App Store: StoreKit 2's signed transaction (`jwsRepresentation`).
  /// Only the device that holds the purchase has it, so the backend binds
  /// even a purchase that names no account (Family Sharing, a purchase
  /// made outside the app). Same `source` as [StoreReceipt.appStore]: the
  /// backend tells the two apart by shape.
  const StoreReceipt.appStoreSigned(String jwsRepresentation)
    : this(source: 'apple', id: jwsRepresentation);

  /// Google Play: the purchase token.
  const StoreReceipt.googlePlay(String purchaseToken)
    : this(source: 'google', id: purchaseToken);

  /// `apple` or `google` (the backend's names).
  final String source;
  final String id;

  @override
  bool operator ==(Object other) =>
      other is StoreReceipt && other.source == source && other.id == id;

  @override
  int get hashCode => Object.hash(source, id);

  // Never print the id: it identifies a purchase.
  @override
  String toString() => 'StoreReceipt($source)';
}

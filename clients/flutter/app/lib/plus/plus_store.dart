// SPDX-License-Identifier: MPL-2.0
//
// SUB-016 (ADR-0220): the Kinolune+ billing and entitlements of this app.
// Store builds get the store's billing from `pa_store_billing` (RevenueCat
// in store release builds, nothing in the default variant); full builds
// never ask for it (ADR-0208: no store purchases outside store builds).

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:pa_purchases/pa_purchases.dart';
import 'package:pa_store_billing/pa_store_billing.dart' as billing;

import '../account/account_controller.dart';
import '../flavor.dart';
import 'account_bound_billing.dart';
import 'plus_entitlements.dart';
import 'plus_purchase_controller.dart';
import 'plus_token.dart';

/// The app's one [PlusEntitlements].
final plusEntitlements = PlusEntitlements();

/// Test override of the store billing; null — the build's.
@visibleForTesting
PurchaseBackend? Function()? debugPlusBillingFactory;

/// Test override of our backend's token exchange; null — the build's
/// ([plusTokenExchange]: none without a backend URL and trusted keys).
@visibleForTesting
EntitlementTokenExchange? debugPlusTokenExchange;

EntitlementTokenExchange? _exchange;
bool _exchangeMade = false;

/// Our backend's token exchange of this build, or null.
EntitlementTokenExchange? plusExchange() {
  final d = debugPlusTokenExchange;
  if (d != null) return d;
  if (!_exchangeMade) {
    _exchangeMade = true;
    _exchange = plusTokenExchange();
  }
  return _exchange;
}

/// Test override of the signed-in account (SUB-010 brings accounts).
@visibleForTesting
PlusAccount? Function()? debugPlusAccount;

PurchaseBackend? _billing;
bool _billingMade = false;
StreamSubscription<PlusStatus>? _storeSync;
VoidCallback? _claims;

/// The store billing of this build, or null: full builds, desktops without
/// a store, a store build without RevenueCat keys.
PurchaseBackend? plusBilling() {
  final f = debugPlusBillingFactory;
  if (f != null) return f();
  if (AppFlavor.isFull) return null;
  if (!_billingMade) {
    _billingMade = true;
    _billing = billing.createStoreBilling(
      const StoreBillingConfig.fromEnvironment(),
    );
  }
  return _billing;
}

/// A controller for the paywall over [backend].
PlusPurchaseController plusController(PurchaseBackend backend) =>
    PlusPurchaseController(
      backend: backend,
      entitlements: plusEntitlements,
      exchange: plusExchange(),
      account: debugPlusAccount,
    );

/// Keeps [plusEntitlements] in step with the store from the app's start,
/// not only while the paywall is open: the status now, then renewals,
/// expiry, refunds and Ask to Buy approvals. Does nothing without store
/// billing (full builds, no keys). Called once after the launch (main.dart);
/// before it, the store SDK is never touched.
Future<void> startPlusStoreSync({AccountController? account}) async {
  if (_storeSync != null) return;
  final billing = plusBilling();
  if (billing == null) return;
  if (account != null) _claims = claimOnSignIn(account, billing);
  _storeSync = billing.statusChanges.listen(plusEntitlements.applyStore);
  try {
    plusEntitlements.applyStore(await billing.status());
  } on PurchaseException {
    // Offline or the store is not ready: the change stream catches up.
  }
}

/// Forgets the billing and the sync (tests).
@visibleForTesting
Future<void> debugResetPlusStore() async {
  _claims?.call();
  _claims = null;
  await _storeSync?.cancel();
  _storeSync = null;
  _billing = null;
  _billingMade = false;
  _exchange = null;
  _exchangeMade = false;
  plusEntitlements
    ..unfollowAccount()
    ..clear();
}

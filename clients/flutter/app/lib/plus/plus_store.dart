// SPDX-License-Identifier: MPL-2.0
//
// SUB-016 (ADR-0220): the Kinolune+ billing and entitlements of this app.
// Store builds get the store's billing from `pa_store_billing` (RevenueCat
// in store release builds, nothing in the default variant); full builds
// never ask for it (ADR-0208: no store purchases outside store builds).

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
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
_StoreEnd? _storeEnd;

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
  _storeEnd = _StoreEnd(billing);
  try {
    plusEntitlements.applyStore(await billing.status());
  } on PurchaseException {
    // Offline or the store is not ready: the change stream catches up.
  }
}

/// BUG-455: the store does not say that a period is over, it only answers
/// when asked. Asks at the end of the subscription, and when the app comes
/// back: a timer sleeps with the phone.
class _StoreEnd {
  _StoreEnd(this._billing) {
    plusEntitlements.addListener(_arm);
    _resumed = AppLifecycleListener(onResume: () => unawaited(_ask()));
  }

  final PurchaseBackend _billing;
  late final AppLifecycleListener _resumed;
  Timer? _timer;
  DateTime? _until;

  void _arm() {
    final g = plusEntitlements.value;
    final until = g.source == PlusGrantSource.store ? g.until : null;
    if (until == _until) return;
    _until = until;
    _timer?.cancel();
    if (until == null) return;
    // A second later: the store's clock decides, not this one.
    final left = until.difference(DateTime.now()) + const Duration(seconds: 1);
    if (!left.isNegative) _timer = Timer(left, () => unawaited(_atEnd(until)));
  }

  /// Right after the end the store may still call the subscription active:
  /// asks again for a minute, unless it is over or renewed.
  Future<void> _atEnd(DateTime until, [int asked = 1]) async {
    await _ask();
    if (_until != until || asked >= 6) return;
    _timer = Timer(
      const Duration(seconds: 10),
      () => unawaited(_atEnd(until, asked + 1)),
    );
  }

  Future<void> _ask() async {
    try {
      final s = await _billing.status();
      if (identical(_storeEnd, this)) plusEntitlements.applyStore(s);
    } on PurchaseException {
      // Offline: what is known stays, and it ends by its date.
    }
  }

  void dispose() {
    _timer?.cancel();
    _resumed.dispose();
    plusEntitlements.removeListener(_arm);
  }
}

/// Forgets the billing and the sync (tests).
@visibleForTesting
Future<void> debugResetPlusStore() async {
  _claims?.call();
  _claims = null;
  _storeEnd?.dispose();
  _storeEnd = null;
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

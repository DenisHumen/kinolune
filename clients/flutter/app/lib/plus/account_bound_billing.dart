// SPDX-License-Identifier: MPL-2.0
//
// SUB-033 (ADR-0217): store purchases tied to the Kinolune account. Before
// the store sheet opens, the billing learns who the purchase is for (the
// account's purchase reference, or RevenueCat's purchaser id); after a
// completed purchase the app asks our backend to check it with the store
// (`claim`), so the account gets Kinolune+ without waiting for the store's
// notification. The backend decides; nothing here grants anything.

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:pa_purchases/pa_purchases.dart';

import '../account/account_controller.dart';
import '../config.dart';
import '../services/app_services.dart';

/// What the billing needs from the cloud account.
abstract interface class PurchaseAccountLink {
  /// Who the next purchase is for; null without a signed-in account.
  Future<PurchaseBinding?> binding();

  /// Asks our backend to check [receipt] with the store. Never throws.
  Future<void> claim(StoreReceipt receipt);
}

/// [PurchaseAccountLink] over the app's [AccountController].
class AccountControllerLink implements PurchaseAccountLink {
  AccountControllerLink(this.controller);

  final AccountController controller;

  @override
  Future<PurchaseBinding?> binding() async {
    // A saved session is still being restored right after the start.
    await controller.restored();
    return controller.purchaseBinding;
  }

  @override
  Future<void> claim(StoreReceipt receipt) async {
    await controller.claimPurchase(receipt);
  }
}

/// A [PurchaseBackend] that binds purchases to the signed-in account and
/// claims them after they complete. Everything else goes to [inner].
class AccountBoundBilling implements PurchaseBackend, ManagedSubscription {
  AccountBoundBilling(this.inner, this.link);

  final PurchaseBackend inner;
  final PurchaseAccountLink link;
  PurchaseBinding? _bound;

  @override
  BillingStore get store => inner.store;

  @override
  Future<List<PlusPlan>> plans() => inner.plans();

  @override
  Future<PlusStatus> status() => inner.status();

  @override
  Stream<PlusStatus> get statusChanges => inner.statusChanges;

  @override
  Future<StoreProof> proof({required String accountId}) =>
      inner.proof(accountId: accountId);

  @override
  Future<bool> manage() async {
    final billing = inner;
    return billing is ManagedSubscription &&
        await (billing as ManagedSubscription).manage();
  }

  /// Tells [inner] who the purchases are for, once per account.
  Future<PurchaseBinding?> _bind() async {
    final binding = await link.binding();
    final billing = inner;
    if (binding != null &&
        binding != _bound &&
        billing is AccountBoundPurchases) {
      await (billing as AccountBoundPurchases).bindAccount(binding);
      _bound = binding;
    }
    return binding;
  }

  @override
  Future<PurchaseOutcome> buy(PlusPlan plan) async {
    final PurchaseBinding? binding;
    try {
      binding = await _bind();
    } on PurchaseException catch (e) {
      // Never sell a purchase that cannot be tied to the signed-in
      // account: it would land on nobody (or on a previous account).
      return PurchaseFailed(e);
    }
    final outcome = await inner.buy(plan);
    if (binding != null && outcome is PurchaseCompleted) {
      final receipt = outcome.receipt;
      if (receipt != null) {
        unawaited(link.claim(receipt).catchError((Object _) {}));
      }
    }
    return outcome;
  }

  @override
  Future<PlusStatus> restore() async {
    // Restored purchases go to the account that asks for them.
    final binding = await _bind();
    final status = await inner.restore();
    if (binding != null) await claimStorePurchases(inner, link);
    return status;
  }
}

/// Gives our backend what [billing] has the store's signed proof of: a
/// subscription bought before the sign-in, or restored. The backend decides
/// whose it is, so asking again does no harm. Never throws.
Future<void> claimStorePurchases(
  PurchaseBackend billing,
  PurchaseAccountLink link,
) async {
  if (billing is! SignedPurchases) return;
  try {
    for (final r in await (billing as SignedPurchases).receipts()) {
      await link.claim(r);
    }
  } on PurchaseException {
    // The next start of the app, or «Restore purchases», tries again.
  }
}

/// Watches [controller]: whoever signs in with a subscription of the store on
/// this device gets it into the account by itself. Returns what stops it.
VoidCallback claimOnSignIn(
  AccountController controller,
  PurchaseBackend billing,
) {
  final link = AccountControllerLink(controller);
  String? claimedFor;
  void look() {
    final id = controller.purchaseBinding?.accountId;
    if (id == claimedFor) return;
    claimedFor = id;
    if (id != null) unawaited(claimStorePurchases(billing, link));
  }

  controller.addListener(look);
  look();
  return () => controller.removeListener(look);
}

/// [billing] tied to the app's cloud account, or [billing] itself in a
/// build without accounts (no `KINOLUNE_ACCOUNT_URL`).
PurchaseBackend accountBoundBilling(
  BuildContext context,
  PurchaseBackend billing,
) {
  if (AppConfig.accountBackendUrl.isEmpty) return billing;
  return AccountBoundBilling(
    billing,
    AccountControllerLink(
      sharedAccountController(Services.read(context).secureStore),
    ),
  );
}

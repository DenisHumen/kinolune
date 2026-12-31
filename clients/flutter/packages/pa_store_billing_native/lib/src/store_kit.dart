// SPDX-License-Identifier: MPL-2.0
//
// SUB-016: what Kinolune+ needs of StoreKit 2, small enough to be faked in a
// test, and the same over Flutter's own plugin.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:in_app_purchase_platform_interface/in_app_purchase_platform_interface.dart';
import 'package:in_app_purchase_storekit/in_app_purchase_storekit.dart';
import 'package:in_app_purchase_storekit/store_kit_2_wrappers.dart';

/// How the purchase sheet was closed.
enum SheetResult { bought, cancelled, pending, unverified }

/// A transaction the App Store signed.
final class SignedTransaction {
  const SignedTransaction({
    required this.id,
    required this.productId,
    required this.json,
    required this.jws,
  });

  final String id;
  final String productId;

  /// What Apple signed, decoded (`JWSTransactionDecodedPayload`).
  final String json;

  /// `jwsRepresentation`: our backend checks it by itself.
  final String jws;
}

abstract interface class StoreKit {
  Future<List<SK2Product>> products(List<String> ids);

  /// Whether this Apple account may still get the introductory offer.
  Future<bool> trialEligible(String productId);

  /// Opens the sheet. [account]: StoreKit's `appAccountToken`, a UUID.
  Future<SheetResult> purchase(String productId, {String? account});

  /// What the person has a right to now: active subscriptions only.
  Future<List<SignedTransaction>> entitlements();

  Future<List<SignedTransaction>> unfinished();

  Future<void> finish(SignedTransaction t);

  /// Asks the App Store again; may show its sign-in.
  Future<void> sync();

  /// Whether this device may buy at all (Screen Time, a managed device).
  Future<bool> canPay();

  /// Whether Apple will renew [productId]; null when that is not known.
  Future<bool?> willRenew(String productId);

  /// Apple's own sheet for the subscription to [productId], over the app;
  /// comes back when it is closed. False: there is none here (a Mac).
  Future<bool> manage(String? productId);

  /// Something was bought, renewed, taken back or approved.
  Stream<void> get updates;
}

class PluginStoreKit implements StoreKit {
  const PluginStoreKit();

  static SignedTransaction _signed(SK2Transaction t) => SignedTransaction(
    id: t.id,
    productId: t.productId,
    json: t.jsonRepresentation ?? '',
    jws: t.receiptData ?? '',
  );

  @override
  Future<List<SK2Product>> products(List<String> ids) =>
      SK2Product.products(ids);

  @override
  Future<bool> trialEligible(String productId) =>
      SK2Product.isIntroductoryOfferEligible(productId);

  @override
  Future<SheetResult> purchase(String productId, {String? account}) async =>
      switch (await SK2Product.purchase(
        productId,
        options: SK2ProductPurchaseOptions(appAccountToken: account),
      )) {
        SK2ProductPurchaseResult.success => SheetResult.bought,
        SK2ProductPurchaseResult.userCancelled => SheetResult.cancelled,
        SK2ProductPurchaseResult.pending => SheetResult.pending,
        SK2ProductPurchaseResult.unverified => SheetResult.unverified,
      };

  @override
  Future<List<SignedTransaction>> entitlements() async => [
    for (final t in await SK2Transaction.currentEntitlements()) _signed(t),
  ];

  @override
  Future<List<SignedTransaction>> unfinished() async => [
    for (final t in await SK2Transaction.unfinishedTransactions()) _signed(t),
  ];

  @override
  Future<void> finish(SignedTransaction t) =>
      SK2Transaction.finish(int.parse(t.id));

  @override
  Future<void> sync() => AppStore().sync();

  @override
  Future<bool> canPay() => AppStore().canMakePayments();

  /// The native part of this package (ios/pa_store_billing).
  static const _channel = MethodChannel('app.kinolune/store_billing');

  static Future<bool?> _ask(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<bool>(method, arguments);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<bool?> willRenew(String productId) => _ask('willRenew', productId);

  @override
  Future<bool> manage(String? productId) async =>
      await _ask('manage', productId) ?? false;

  /// Flutter registers the plugin only for an app with `in_app_purchase`,
  /// which this one does not have. Once: registering again makes another
  /// stream, and the first listener would hear nothing more.
  static final InAppPurchasePlatform _plugin = () {
    InAppPurchaseStoreKitPlatform.registerPlatform();
    return InAppPurchasePlatform.instance;
  }();

  @override
  Stream<void> get updates => _plugin.purchaseStream.map((_) {});
}

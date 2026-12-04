// SPDX-License-Identifier: MPL-2.0
//
// SUB-016 (ADR-0220): Kinolune+ through RevenueCat — StoreKit 2 on Apple
// platforms, Google Play Billing on Android. The SDK is configured lazily
// on the first call, so a build that never opens the paywall never talks
// to the store.

import 'dart:async';

import 'package:flutter/services.dart' show PlatformException;
import 'package:pa_purchases/pa_purchases.dart';
import 'package:purchases_flutter/purchases_flutter.dart' as rc;

import 'mapping.dart';

class RevenueCatBackend implements PurchaseBackend, AccountBoundPurchases {
  RevenueCatBackend({
    required this.store,
    required String apiKey,
    required String entitlementId,
  }) : _apiKey = apiKey,
       _entitlementId = entitlementId;

  @override
  final BillingStore store;

  final String _apiKey;
  final String _entitlementId;
  Future<void>? _configured;

  /// The packages of the last [plans] call, by product id.
  final _packages = <String, rc.Package>{};

  StreamController<PlusStatus>? _changes;

  Future<void> _ready() => _configured ??= rc.Purchases.configure(
    rc.PurchasesConfiguration(_apiKey),
  );

  Future<T> _call<T>(Future<T> Function() body) async {
    try {
      await _ready();
      return await body();
    } on PlatformException catch (e) {
      throw exceptionOf(e);
    }
  }

  @override
  Future<List<PlusPlan>> plans() => _call(() async {
    final offering = (await rc.Purchases.getOfferings()).current;
    if (offering == null) return const <PlusPlan>[];
    final packages = <(PlanPeriod, rc.Package)>[
      if (offering.monthly case final p?) (PlanPeriod.monthly, p),
      if (offering.annual case final p?) (PlanPeriod.annual, p),
    ];
    final eligibility = store == BillingStore.appStore
        ? await rc.Purchases.checkTrialOrIntroductoryPriceEligibility([
            for (final (_, p) in packages) p.storeProduct.identifier,
          ])
        : const <String, rc.IntroEligibility>{};
    _packages.clear();
    return [
      for (final (period, p) in packages)
        _plan(period, p, eligibility[p.storeProduct.identifier]),
    ];
  });

  PlusPlan _plan(PlanPeriod period, rc.Package p, rc.IntroEligibility? e) {
    final product = p.storeProduct;
    _packages[product.identifier] = p;
    return PlusPlan(
      id: product.identifier,
      period: period,
      price: product.priceString,
      // Unknown eligibility: show the full price, not a trial the user may
      // not get (RevenueCat's advice for StoreKit).
      freeTrial: trialOf(
        product,
        iosEligible:
            e?.status ==
            rc.IntroEligibilityStatus.introEligibilityStatusEligible,
      ),
    );
  }

  @override
  Future<PlusStatus> status() => _call(
    () async => statusOf(await rc.Purchases.getCustomerInfo(), _entitlementId),
  );

  @override
  Future<PurchaseOutcome> buy(PlusPlan plan) async {
    final package = _packages[plan.id];
    if (package == null) {
      return const PurchaseFailed(
        PurchaseException(PurchaseErrorKind.productUnavailable),
      );
    }
    try {
      await _ready();
      final result = await rc.Purchases.purchase(
        rc.PurchaseParams.package(package),
      );
      return PurchaseCompleted(
        statusOf(result.customerInfo, _entitlementId),
        receipt: receiptOf(
          store,
          result.storeTransaction.transactionIdentifier,
        ),
      );
    } on PlatformException catch (e) {
      return outcomeOfError(e);
    }
  }

  @override
  Future<PlusStatus> restore() => _call(
    () async => statusOf(await rc.Purchases.restorePurchases(), _entitlementId),
  );

  @override
  Stream<PlusStatus> get statusChanges {
    final changes = _changes ??= StreamController<PlusStatus>.broadcast(
      onListen: () {
        unawaited(
          _ready().then(
            (_) => rc.Purchases.addCustomerInfoUpdateListener(_onInfo),
          ),
        );
      },
      onCancel: () => rc.Purchases.removeCustomerInfoUpdateListener(_onInfo),
    );
    return changes.stream;
  }

  void _onInfo(rc.CustomerInfo info) =>
      _changes?.add(statusOf(info, _entitlementId));

  /// RevenueCat ties purchases to its purchaser id: `logIn` with the
  /// account id makes it the RevenueCat `app_user_id` our backend looks the
  /// purchase up by (SUB-033). The purchases_flutter API has no way to set
  /// StoreKit `appAccountToken` or Play `obfuscatedAccountId` itself, so
  /// [PurchaseBinding.purchaseRef] is not used here; a purchase made before
  /// the sign-in reaches the account through `claim` or a RevenueCat
  /// transfer.
  @override
  Future<void> bindAccount(PurchaseBinding binding) => _call(() async {
    await rc.Purchases.logIn(binding.accountId);
  });

  @override
  Future<StoreProof> proof({required String accountId}) => _call(() async {
    await rc.Purchases.logIn(accountId);
    return StoreProof(store: store, appUserId: await rc.Purchases.appUserID);
  });
}

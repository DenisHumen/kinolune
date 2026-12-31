// SPDX-License-Identifier: MPL-2.0
//
// SUB-016 (ADR-0220): Kinolune+ from the App Store with no service in
// between. The purchase names the Kinolune account (`appAccountToken`), and
// our backend gets the transaction as Apple signed it, so it can check it by
// itself and bind it at once. Nothing here grants anything on the server.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart' show PlatformException;
import 'package:in_app_purchase_storekit/store_kit_2_wrappers.dart';
import 'package:pa_purchases/pa_purchases.dart';

import 'store_kit.dart';

/// The product ids of Kinolune+, the same in both stores
/// (docs/dev/store-purchases.md).
abstract final class PlusProducts {
  static const monthly = 'app.kinolune.plus.monthly'; // l10n-ignore
  static const annual = 'app.kinolune.plus.annual'; // l10n-ignore
  static const all = {monthly: PlanPeriod.monthly, annual: PlanPeriod.annual};
}

class StoreKitBackend
    implements
        PurchaseBackend,
        AccountBoundPurchases,
        SignedPurchases,
        ManagedSubscription {
  StoreKitBackend(this._kit);

  final StoreKit _kit;

  /// StoreKit's `appAccountToken` of the next purchases.
  String? _account;

  StreamController<PlusStatus>? _changes;
  StreamSubscription<void>? _updates;

  @override
  BillingStore get store => BillingStore.appStore;

  static Future<T> _call<T>(Future<T> Function() body) async {
    try {
      return await body();
    } on PlatformException catch (e) {
      throw exceptionOf(e);
    }
  }

  @override
  Future<List<PlusPlan>> plans() => _call(() async {
    final products = {for (final p in await _sold()) p.id: p};
    return [
      for (final MapEntry(key: id, value: period) in PlusProducts.all.entries)
        if (products[id] case final p?)
          PlusPlan(
            id: id,
            period: period,
            price: p.displayPrice,
            freeTrial: await _trial(p),
          ),
    ];
  });

  /// BUG-456: the plugin calls an empty answer of the App Store an error.
  /// The products are not there then; nothing is wrong with the account.
  Future<List<SK2Product>> _sold() async {
    try {
      return await _kit.products([...PlusProducts.all.keys]);
    } on PlatformException catch (e) {
      if (e.code == 'storekit_no_response') return const [];
      rethrow;
    }
  }

  /// The trial, only when this Apple account may still have it: else the
  /// price would promise what the sheet does not give.
  Future<FreeTrial?> _trial(SK2Product p) async {
    final trial = trialOf(p);
    if (trial == null) return null;
    try {
      return await _kit.trialEligible(p.id) ? trial : null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<PlusStatus> status() => _call(() async => (await _current()).$1);

  @override
  Future<bool> manage() async {
    String? product;
    try {
      product = (await _current()).$2?.productId;
    } on PlatformException {
      // The list of all subscriptions then.
    }
    return _kit.manage(product);
  }

  /// The subscription now, and the transaction that gives it.
  Future<(PlusStatus, SignedTransaction?)> _current() async {
    PlusStatus best = PlusStatus.none;
    SignedTransaction? by;
    for (final t in await _kit.entitlements()) {
      final s = statusOf(t);
      if (s == null) continue;
      final later =
          !best.active ||
          (s.expiresAt != null &&
              (best.expiresAt?.isBefore(s.expiresAt!) ?? false));
      if (later) (best, by) = (s, t);
    }
    if (by != null) best = best.renewing(await _kit.willRenew(by.productId));
    return (best, by);
  }

  @override
  Future<PurchaseOutcome> buy(PlusPlan plan) async {
    if (!PlusProducts.all.containsKey(plan.id)) {
      return const PurchaseFailed(
        PurchaseException(PurchaseErrorKind.productUnavailable),
      );
    }
    try {
      if (!await _kit.canPay()) {
        return const PurchaseFailed(
          PurchaseException(PurchaseErrorKind.notAllowed),
        );
      }
      switch (await _kit.purchase(plan.id, account: _account)) {
        case SheetResult.cancelled:
          return const PurchaseCancelled();
        case SheetResult.pending:
          return const PurchasePending();
        case SheetResult.unverified:
          return const PurchaseFailed(
            PurchaseException(PurchaseErrorKind.storeProblem, 'unverified'),
          );
        case SheetResult.bought:
          final (status, by) = await _current();
          await _finish();
          return PurchaseCompleted(
            status,
            receipt: by == null || by.jws.isEmpty
                ? null
                : StoreReceipt.appStoreSigned(by.jws),
          );
      }
    } on PlatformException catch (e) {
      return cancelled(e)
          ? const PurchaseCancelled()
          : PurchaseFailed(exceptionOf(e));
    }
  }

  /// The subscription stays in the entitlements after it, so a claim that did
  /// not reach our backend is made again from there.
  Future<void> _finish() async {
    try {
      for (final t in await _kit.unfinished()) {
        if (PlusProducts.all.containsKey(t.productId)) await _kit.finish(t);
      }
    } on PlatformException {
      // StoreKit brings it again at the next start.
    }
  }

  @override
  Future<PlusStatus> restore() async {
    try {
      await _kit.sync();
    } on PlatformException catch (e) {
      // The sign-in of the App Store was closed: what is known stays.
      if (!cancelled(e)) throw exceptionOf(e);
    }
    return status();
  }

  @override
  Future<List<StoreReceipt>> receipts() => _call(
    () async => [
      for (final t in await _kit.entitlements())
        if (t.jws.isNotEmpty && statusOf(t) != null)
          StoreReceipt.appStoreSigned(t.jws),
    ],
  );

  @override
  Stream<PlusStatus> get statusChanges {
    final changes = _changes ??= StreamController<PlusStatus>.broadcast(
      onListen: () {
        _updates = _kit.updates.listen((_) => unawaited(_tell()));
        // What was approved while the app was closed.
        unawaited(_finish());
      },
      onCancel: () => _updates?.cancel(),
    );
    return changes.stream;
  }

  Future<void> _tell() async {
    try {
      final (status, _) = await _current();
      await _finish();
      _changes?.add(status);
    } on PlatformException {
      // The next update, or the next start, tells it.
    }
  }

  @override
  Future<void> bindAccount(PurchaseBinding binding) async =>
      _account = binding.purchaseRef;

  @override
  Future<StoreProof> proof({required String accountId}) async =>
      StoreProof(store: store, appUserId: accountId);
}

/// The free introductory period of [p]; null: none, or it costs something.
FreeTrial? trialOf(SK2Product p) {
  for (final o
      in p.subscription?.promotionalOffers ?? const <SK2SubscriptionOffer>[]) {
    if (o.type != SK2SubscriptionOfferType.introductory ||
        o.paymentMode != SK2SubscriptionOfferPaymentMode.freeTrial) {
      continue;
    }
    final count = o.period.value * o.periodCount;
    if (count <= 0) continue;
    return FreeTrial(count, switch (o.period.unit) {
      SK2SubscriptionPeriodUnit.day => TrialUnit.day,
      SK2SubscriptionPeriodUnit.week => TrialUnit.week,
      SK2SubscriptionPeriodUnit.month => TrialUnit.month,
      SK2SubscriptionPeriodUnit.year => TrialUnit.year,
    });
  }
  return null;
}

/// What [t] gives; null when it is not ours or was taken back.
PlusStatus? statusOf(SignedTransaction t) {
  if (!PlusProducts.all.containsKey(t.productId)) return null;
  Map<String, dynamic> j;
  try {
    j = jsonDecode(t.json) as Map<String, dynamic>;
  } on Object {
    // StoreKit lists it, so it is active; when it ends is not known.
    j = const {};
  }
  if (j['revocationDate'] != null) return null;
  final ends = j['expiresDate'];
  return PlusStatus(
    active: true,
    expiresAt: ends is num
        ? DateTime.fromMillisecondsSinceEpoch(ends.toInt(), isUtc: true)
        : null,
    inTrial: j['offerDiscountType'] == 'FREE_TRIAL',
    productId: t.productId,
  );
}

/// StoreKit's errors come as the name of a Swift case, somewhere in the code
/// or the message: `networkError(…)`, `userCancelled`, `purchaseNotAllowed`.
bool cancelled(PlatformException e) => '${e.code} ${e.message}'.contains(
  RegExp('usercancell?ed', caseSensitive: false),
);

PurchaseException exceptionOf(PlatformException e) {
  final said = '${e.code} ${e.message} ${e.details}'.toLowerCase();
  final kind = said.contains('networkerror') || said.contains('offline')
      ? PurchaseErrorKind.network
      : said.contains('notallowed') || said.contains('notentitled')
      ? PurchaseErrorKind.notAllowed
      : said.contains('productunavailable') ||
            said.contains('notavailableinstorefront') ||
            said.contains('storekit_no_response')
      ? PurchaseErrorKind.productUnavailable
      : said.contains('storekit') || said.contains('systemerror')
      ? PurchaseErrorKind.storeProblem
      : PurchaseErrorKind.unknown;
  return PurchaseException(kind, '${e.code}: ${e.message}');
}

// SPDX-License-Identifier: MPL-2.0
//
// SUB-016: fake store and fake backend for tests and demo builds. They
// never talk to a store or the network.

import 'dart:async';

import 'backend.dart';
import 'models.dart';
import 'token_exchange.dart';

/// Test product ids, the same as in the StoreKit configuration file
/// (clients/flutter/app/macos/StoreKit/KinolunePlus.storekit) and in
/// docs/dev/store-purchases.md.
const kTestMonthlyProductId = 'app.kinolune.plus.monthly';
const kTestAnnualProductId = 'app.kinolune.plus.annual';

/// The two plans the stores offer, with test prices.
const kFakePlans = <PlusPlan>[
  PlusPlan(
    id: kTestMonthlyProductId,
    period: PlanPeriod.monthly,
    price: r'$1.99',
    freeTrial: FreeTrial.oneMonth,
  ),
  PlusPlan(
    id: kTestAnnualProductId,
    period: PlanPeriod.annual,
    price: r'$19.99',
    freeTrial: FreeTrial.oneMonth,
  ),
];

/// A store that answers from fields the test sets. Every call is recorded
/// in [calls].
class FakePurchaseBackend implements PurchaseBackend {
  FakePurchaseBackend({
    this.store = BillingStore.test,
    List<PlusPlan> plans = kFakePlans,
    PlusStatus status = PlusStatus.none,
    DateTime Function()? clock,
  }) : _plans = plans,
       _status = status,
       _clock = clock ?? DateTime.now;

  @override
  final BillingStore store;

  final DateTime Function() _clock;
  List<PlusPlan> _plans;
  PlusStatus _status;

  /// Calls in order: `plans`, `status`, `buy:<id>`, `restore`, `proof:<id>`.
  final calls = <String>[];

  /// Thrown by the next [plans] call (then cleared).
  PurchaseException? plansError;

  /// Thrown by the next [restore] call (then cleared).
  PurchaseException? restoreError;

  /// What [restore] finds; null keeps the current status.
  PlusStatus? restoreFinds;

  /// What the next [buy] returns; null = a completed purchase that starts
  /// the plan's trial (or a paid period) now.
  PurchaseOutcome? nextBuy;

  /// When set, [buy] waits for it (to test the busy state).
  Completer<void>? buyGate;

  final _changes = StreamController<PlusStatus>.broadcast();

  void setPlans(List<PlusPlan> plans) => _plans = plans;

  /// The store reports a change by itself (renewal, refund, Ask to Buy).
  void emit(PlusStatus status) {
    _status = status;
    _changes.add(status);
  }

  @override
  Future<List<PlusPlan>> plans() async {
    calls.add('plans');
    final e = plansError;
    if (e != null) {
      plansError = null;
      throw e;
    }
    return _plans;
  }

  @override
  Future<PlusStatus> status() async {
    calls.add('status');
    return _status;
  }

  @override
  Future<PurchaseOutcome> buy(PlusPlan plan) async {
    calls.add('buy:${plan.id}');
    final gate = buyGate;
    if (gate != null) await gate.future;
    final outcome = nextBuy ?? _completed(plan);
    nextBuy = null;
    if (outcome is PurchaseCompleted) _status = outcome.status;
    return outcome;
  }

  PurchaseOutcome _completed(PlusPlan plan) {
    final now = _clock();
    final trial = plan.freeTrial != null;
    final months = trial || plan.period == PlanPeriod.monthly ? 1 : 12;
    final end = DateTime(now.year, now.month + months, now.day);
    return PurchaseCompleted(
      PlusStatus(
        active: true,
        expiresAt: end,
        inTrial: trial,
        willRenew: true,
        productId: plan.id,
      ),
    );
  }

  @override
  Future<PlusStatus> restore() async {
    calls.add('restore');
    final e = restoreError;
    if (e != null) {
      restoreError = null;
      throw e;
    }
    final found = restoreFinds;
    if (found != null) _status = found;
    return _status;
  }

  @override
  Stream<PlusStatus> get statusChanges => _changes.stream;

  @override
  Future<StoreProof> proof({required String accountId}) async {
    calls.add('proof:$accountId');
    return StoreProof(store: store, appUserId: accountId);
  }

  Future<void> close() => _changes.close();
}

/// A backend that grants a token for any proof, or fails as told.
class FakeTokenExchange implements EntitlementTokenExchange {
  FakeTokenExchange({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;

  /// Every exchange: (session, proof).
  final requests = <(String, StoreProof)>[];

  /// Thrown by the next exchange (then cleared).
  TokenExchangeException? nextError;

  @override
  Future<EntitlementToken> exchange({
    required String accountSession,
    required StoreProof proof,
  }) async {
    requests.add((accountSession, proof));
    final e = nextError;
    if (e != null) {
      nextError = null;
      throw e;
    }
    final now = _clock();
    return EntitlementToken(
      token: 'fake-token-for-${proof.appUserId}',
      plan: 'plus',
      expiresAt: now.add(const Duration(days: 1)),
      graceUntil: now.add(const Duration(days: 8)),
    );
  }
}

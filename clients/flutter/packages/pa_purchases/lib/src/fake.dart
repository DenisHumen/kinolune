// SPDX-License-Identifier: MPL-2.0
//
// SUB-016: fake store and fake backend for tests and demo builds. They
// never talk to a store or the network.

import 'dart:async';
import 'dart:convert';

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

  /// Something changed that the store tells only when it is asked.
  // ignore: use_setters_to_change_properties
  void quietly(PlusStatus status) => _status = status;

  /// The period is over: the store knows it only when asked.
  void expire() => _status = PlusStatus.none;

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
      accountId: proof.appUserId,
    );
  }
}

/// A stand-in for the core's token check in tests: [issue] makes tokens
/// `fake1.<base64url(claims JSON)>` with the claims of `pa-plus-token`, and
/// [verify] reads them with the same rules (expiry, issued in the future,
/// [revoked] keys). No cryptography: never use it outside tests.
class FakeTokenVerifier implements EntitlementTokenVerifier {
  /// Tokens issued with a key id in here fail as `unknown_key`.
  final revoked = <String>{};

  /// Every verify call: (token, allowExpired).
  final calls = <(String, bool)>[];

  static const _skew = Duration(minutes: 5);

  /// A token as our backend would sign it.
  static String issue({
    required String accountId,
    bool plus = true,
    DateTime? until,
    DateTime? graceUntil,
    required DateTime issuedAt,
    required DateTime expiresAt,
    String kid = 'test',
  }) {
    final claims = {
      'sub': accountId,
      'plan': plus ? 'plus' : 'free',
      'until_ms': until?.millisecondsSinceEpoch,
      'grace_until_ms': graceUntil?.millisecondsSinceEpoch,
      'iat_ms': issuedAt.millisecondsSinceEpoch,
      'exp_ms': expiresAt.millisecondsSinceEpoch,
    };
    final body = base64Url.encode(utf8.encode(jsonEncode(claims)));
    return 'fake1.$kid.${body.replaceAll('=', '')}';
  }

  @override
  EntitlementToken verify(
    String token, {
    required DateTime now,
    bool allowExpired = false,
  }) {
    calls.add((token, allowExpired));
    final parts = token.split('.');
    if (parts.length != 3) throw const TokenVerificationException('malformed');
    if (parts[0] != 'fake1') throw const TokenVerificationException('version');
    if (revoked.contains(parts[1])) {
      throw const TokenVerificationException('unknown_key');
    }
    final Map<String, Object?> c;
    try {
      c =
          jsonDecode(
                utf8.decode(base64Url.decode(base64Url.normalize(parts[2]))),
              )
              as Map<String, Object?>;
    } on Object {
      throw const TokenVerificationException('malformed');
    }
    DateTime? at(String k) => switch (c[k]) {
      final int ms => DateTime.fromMillisecondsSinceEpoch(ms),
      _ => null,
    };
    final iat = at('iat_ms')!;
    final exp = at('exp_ms')!;
    if (!allowExpired) {
      if (iat.isAfter(now.add(_skew))) {
        throw const TokenVerificationException('not_yet_valid');
      }
      if (!now.isBefore(exp)) throw const TokenVerificationException('expired');
    }
    final plus = c['plan'] == 'plus';
    final until = at('until_ms');
    final grace = at('grace_until_ms');
    return EntitlementToken(
      token: token,
      plan: plus ? 'plus' : 'free',
      expiresAt: exp,
      until: until,
      graceUntil: grace,
      accountId: c['sub'] as String?,
      lifetime: plus && until == null && grace == null,
    );
  }
}

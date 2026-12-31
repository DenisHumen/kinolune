// SPDX-License-Identifier: MPL-2.0
//
// SUB-033: store purchases tied to the cloud account — the billing learns
// the account before the store sheet opens, a completed purchase is
// claimed with our backend, a purchase that cannot be tied is not sold.
//   flutter test test/account_bound_billing_test.dart

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/plus/account_bound_billing.dart';
import 'package:pa_purchases/pa_purchases.dart';

const _binding = PurchaseBinding(
  accountId: 'acc-1',
  purchaseRef: '6f1c2b9e-0d4a-4c1e-9b7a-1f2e3d4c5b6a',
);

const _plan = PlusPlan(
  id: 'plus_monthly',
  period: PlanPeriod.monthly,
  price: r'$1.99',
);

const _active = PlusStatus(active: true, productId: 'plus_monthly');

/// A store billing that records the calls in order.
class _Billing implements PurchaseBackend, AccountBoundPurchases {
  final calls = <String>[];
  PurchaseOutcome outcome = const PurchaseCompleted(
    _active,
    receipt: StoreReceipt.appStore('2000000123456789'),
  );
  PurchaseException? bindError;

  @override
  BillingStore get store => BillingStore.test;

  @override
  Future<void> bindAccount(PurchaseBinding binding) async {
    calls.add('bind ${binding.accountId} ${binding.purchaseRef}');
    if (bindError case final e?) throw e;
  }

  @override
  Future<PurchaseOutcome> buy(PlusPlan plan) async {
    calls.add('buy ${plan.id}');
    return outcome;
  }

  @override
  Future<PlusStatus> restore() async {
    calls.add('restore');
    return _active;
  }

  @override
  Future<List<PlusPlan>> plans() async => const [_plan];

  @override
  Future<PlusStatus> status() async => PlusStatus.none;

  @override
  Stream<PlusStatus> get statusChanges => const Stream.empty();

  @override
  Future<StoreProof> proof({required String accountId}) async =>
      StoreProof(store: store, appUserId: accountId);
}

/// A store that has its own signed proof of what is active.
class _SignedBilling extends _Billing implements SignedPurchases {
  var signed = const [StoreReceipt.appStoreSigned('a.b.c')];

  @override
  Future<List<StoreReceipt>> receipts() async => signed;
}

/// A billing that cannot bind (a store SDK without such a call).
class _PlainBilling extends _Billing {}

class _Link implements PurchaseAccountLink {
  _Link(this.value);

  PurchaseBinding? value;
  final claims = <StoreReceipt>[];
  final claimed = StreamController<StoreReceipt>.broadcast();

  @override
  Future<PurchaseBinding?> binding() async => value;

  @override
  Future<void> claim(StoreReceipt receipt) async {
    claims.add(receipt);
    claimed.add(receipt);
  }
}

void main() {
  test('binds before the sheet opens and claims after the purchase', () async {
    final billing = _Billing();
    final link = _Link(_binding);
    final bound = AccountBoundBilling(billing, link);
    final claimed = link.claimed.stream.first;
    final out = await bound.buy(_plan);
    expect(out, isA<PurchaseCompleted>());
    expect(billing.calls, [
      'bind acc-1 6f1c2b9e-0d4a-4c1e-9b7a-1f2e3d4c5b6a',
      'buy plus_monthly',
    ]);
    expect(await claimed, const StoreReceipt.appStore('2000000123456789'));

    // Bound once per account.
    await bound.buy(_plan);
    expect(billing.calls.where((c) => c.startsWith('bind')), hasLength(1));
  });

  test('a new account is bound again', () async {
    final billing = _Billing();
    final link = _Link(_binding);
    final bound = AccountBoundBilling(billing, link);
    await bound.buy(_plan);
    link.value = const PurchaseBinding(accountId: 'acc-2', purchaseRef: 'r2');
    await bound.buy(_plan);
    expect(billing.calls.where((c) => c.startsWith('bind')), [
      'bind acc-1 6f1c2b9e-0d4a-4c1e-9b7a-1f2e3d4c5b6a',
      'bind acc-2 r2',
    ]);
  });

  test('a purchase that cannot be tied to the account is not sold', () async {
    final billing = _Billing()
      ..bindError = const PurchaseException(PurchaseErrorKind.network);
    final link = _Link(_binding);
    final out = await AccountBoundBilling(billing, link).buy(_plan);
    expect(out, isA<PurchaseFailed>());
    expect(billing.calls.where((c) => c.startsWith('buy')), isEmpty);
    expect(link.claims, isEmpty);
  });

  test(
    'without an account the purchase works and nothing is claimed',
    () async {
      final billing = _Billing();
      final link = _Link(null);
      final out = await AccountBoundBilling(billing, link).buy(_plan);
      expect(out, isA<PurchaseCompleted>());
      expect(billing.calls, ['buy plus_monthly']);
      await Future<void>.delayed(Duration.zero);
      expect(link.claims, isEmpty);
    },
  );

  test('no receipt, cancelled or pending: nothing to claim', () async {
    for (final outcome in const <PurchaseOutcome>[
      PurchaseCompleted(_active),
      PurchaseCancelled(),
      PurchasePending(),
    ]) {
      final billing = _Billing()..outcome = outcome;
      final link = _Link(_binding);
      await AccountBoundBilling(billing, link).buy(_plan);
      await Future<void>.delayed(Duration.zero);
      expect(link.claims, isEmpty, reason: '$outcome');
    }
  });

  test('restore binds first so purchases come back to the account', () async {
    final billing = _Billing();
    final status = await AccountBoundBilling(
      billing,
      _Link(_binding),
    ).restore();
    expect(status.active, isTrue);
    expect(billing.calls, [
      'bind acc-1 6f1c2b9e-0d4a-4c1e-9b7a-1f2e3d4c5b6a',
      'restore',
    ]);
  });

  test('everything else goes to the store billing as it is', () async {
    final billing = _PlainBilling();
    final bound = AccountBoundBilling(billing, _Link(_binding));
    expect(bound.store, BillingStore.test);
    expect(await bound.plans(), const [_plan]);
    expect(await bound.status(), PlusStatus.none);
    expect(
      await bound.proof(accountId: 'acc-1'),
      const StoreProof(store: BillingStore.test, appUserId: 'acc-1'),
    );
  });

  test('a restore gives the account what the store has signed', () async {
    final billing = _SignedBilling(), link = _Link(_binding);
    await AccountBoundBilling(billing, link).restore();
    expect(link.claims, billing.signed);
  });

  test('without an account nothing is claimed; it waits for one', () async {
    final billing = _SignedBilling(), link = _Link(null);
    await AccountBoundBilling(billing, link).restore();
    expect(link.claims, isEmpty);
    await claimStorePurchases(billing, link);
    expect(link.claims, billing.signed);
  });
}

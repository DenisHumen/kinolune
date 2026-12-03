// SPDX-License-Identifier: MPL-2.0

import 'package:pa_purchases/pa_purchases.dart';
import 'package:test/test.dart';

void main() {
  final now = DateTime(2026, 12, 3, 12);

  test(
    'a completed purchase starts the trial and becomes the status',
    () async {
      final store = FakePurchaseBackend(clock: () => now);
      final plans = await store.plans();
      expect(plans.map((p) => p.period), [
        PlanPeriod.monthly,
        PlanPeriod.annual,
      ]);
      final outcome = await store.buy(plans.first);
      expect(outcome, isA<PurchaseCompleted>());
      final status = (outcome as PurchaseCompleted).status;
      expect(status.active, isTrue);
      expect(status.inTrial, isTrue);
      expect(status.expiresAt, DateTime(2027, 1, 3));
      expect(await store.status(), status);
      expect(store.calls, ['plans', 'buy:$kTestMonthlyProductId', 'status']);
    },
  );

  test('an annual plan without a trial runs a year', () async {
    final store = FakePurchaseBackend(clock: () => now);
    const plan = PlusPlan(
      id: kTestAnnualProductId,
      period: PlanPeriod.annual,
      price: r'$19.99',
    );
    final outcome = await store.buy(plan) as PurchaseCompleted;
    expect(outcome.status.inTrial, isFalse);
    expect(outcome.status.expiresAt, DateTime(2027, 12, 3));
  });

  test('errors are thrown once, then the call works again', () async {
    final store = FakePurchaseBackend()
      ..plansError = const PurchaseException(PurchaseErrorKind.network)
      ..restoreError = const PurchaseException(PurchaseErrorKind.storeProblem);
    await expectLater(
      store.plans(),
      throwsA(
        isA<PurchaseException>().having(
          (e) => e.kind,
          'kind',
          PurchaseErrorKind.network,
        ),
      ),
    );
    expect(await store.plans(), kFakePlans);
    await expectLater(store.restore(), throwsA(isA<PurchaseException>()));
    expect(await store.restore(), PlusStatus.none);
  });

  test('cancelled and pending purchases leave the status alone', () async {
    final store = FakePurchaseBackend()..nextBuy = const PurchaseCancelled();
    expect(await store.buy(kFakePlans.first), isA<PurchaseCancelled>());
    store.nextBuy = const PurchasePending();
    expect(await store.buy(kFakePlans.first), isA<PurchasePending>());
    expect(await store.status(), PlusStatus.none);
  });

  test('restore finds an earlier purchase; changes are streamed', () async {
    final active = PlusStatus(active: true, expiresAt: DateTime(2027));
    final store = FakePurchaseBackend()..restoreFinds = active;
    final seen = <PlusStatus>[];
    final sub = store.statusChanges.listen(seen.add);
    expect(await store.restore(), active);
    store.emit(PlusStatus.none);
    await Future<void>.delayed(Duration.zero);
    expect(seen, [PlusStatus.none]);
    await sub.cancel();
    await store.close();
  });

  test('proof and token exchange', () async {
    final store = FakePurchaseBackend(store: BillingStore.appStore);
    final proof = await store.proof(accountId: 'acct-1');
    expect(
      proof,
      const StoreProof(store: BillingStore.appStore, appUserId: 'acct-1'),
    );
    final backend = FakeTokenExchange(clock: () => now);
    final token = await backend.exchange(accountSession: 's', proof: proof);
    expect(token.plan, 'plus');
    expect(token.expiresAt, now.add(const Duration(days: 1)));
    expect(backend.requests.single.$1, 's');
    backend.nextError = const TokenExchangeException(
      TokenExchangeError.notEntitled,
    );
    await expectLater(
      backend.exchange(accountSession: 's', proof: proof),
      throwsA(isA<TokenExchangeException>()),
    );
  });
}

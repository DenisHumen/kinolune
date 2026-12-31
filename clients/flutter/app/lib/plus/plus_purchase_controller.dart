// SPDX-License-Identifier: MPL-2.0
//
// SUB-016: the paywall's state — plans with store prices, buy, restore,
// errors — over a [PurchaseBackend]. Every result goes to
// [PlusEntitlements]; with a Kinolune account it is also traded for our
// backend's token (SUB-024).

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:pa_purchases/pa_purchases.dart';

import 'plus_entitlements.dart';

/// The signed-in Kinolune account (SUB-010); null — no account. The
/// purchase works without one; only the token exchange needs it.
typedef PlusAccount = ({String id, String session});

/// What the paywall says after an action.
enum PlusNotice { purchased, restored, nothingToRestore, pending, error }

enum PlusLoad { loading, ready, failed }

class PlusPurchaseController extends ChangeNotifier {
  PlusPurchaseController({
    required this.backend,
    required this.entitlements,
    this.exchange,
    PlusAccount? Function()? account,
  }) : _account = account ?? _noAccount {
    _changes = backend.statusChanges.listen(_onStoreChange);
  }

  static PlusAccount? _noAccount() => null;

  final PurchaseBackend backend;
  final PlusEntitlements entitlements;

  /// Our backend's exchange (SUB-024, plus_token.dart); null without one
  /// (no backend URL or no trusted keys in this build).
  final EntitlementTokenExchange? exchange;
  final PlusAccount? Function() _account;
  late final StreamSubscription<PlusStatus> _changes;

  PlusLoad load = PlusLoad.loading;
  List<PlusPlan> plans = const [];
  PlusPlan? selected;
  PlusStatus status = PlusStatus.none;

  /// A store call is running: buttons are disabled.
  bool busy = false;

  /// The last action's result, shown under the buttons.
  PlusNotice? notice;

  /// The error behind [PlusNotice.error] or [PlusLoad.failed].
  PurchaseErrorKind? error;

  /// The last token exchange failed (shown nowhere yet: the store purchase
  /// still works; retried on the next status change).
  TokenExchangeError? exchangeError;

  bool _disposed = false;

  /// Loads plans and the current status. Safe to call again ("Try again").
  Future<void> start() async {
    load = PlusLoad.loading;
    error = null;
    _notify();
    try {
      // First: who has the subscription sees it without a network too.
      final s = await backend.status();
      final List<PlusPlan> p;
      try {
        p = await backend.plans();
      } on PurchaseException {
        if (!s.active) rethrow;
        await _apply(s);
        load = PlusLoad.ready;
        _notify();
        return;
      }
      plans = p;
      // Annual first when there is one: it is the cheaper choice.
      selected =
          p.where((x) => x.period == PlanPeriod.annual).firstOrNull ??
          p.firstOrNull;
      await _apply(s);
      load = PlusLoad.ready;
    } on PurchaseException catch (e) {
      error = e.kind;
      load = PlusLoad.failed;
    }
    _notify();
  }

  void select(PlusPlan plan) {
    if (busy || selected == plan) return;
    selected = plan;
    notice = null;
    _notify();
  }

  Future<void> buy() async {
    final plan = selected;
    if (plan == null || busy) return;
    _begin();
    switch (await _buy(plan)) {
      case PurchaseCompleted(:final status):
        await _apply(status);
        notice = status.active ? PlusNotice.purchased : null;
      case PurchaseCancelled():
        notice = null;
      case PurchasePending():
        notice = PlusNotice.pending;
      case PurchaseFailed(:final error):
        this.error = error.kind;
        notice = PlusNotice.error;
    }
    _end();
  }

  Future<PurchaseOutcome> _buy(PlusPlan plan) async {
    try {
      return await backend.buy(plan);
    } on PurchaseException catch (e) {
      // Not in the contract, but a store SDK may still throw.
      return PurchaseFailed(e);
    }
  }

  Future<void> restore() async {
    if (busy) return;
    _begin();
    try {
      final s = await backend.restore();
      await _apply(s);
      notice = s.active ? PlusNotice.restored : PlusNotice.nothingToRestore;
    } on PurchaseException catch (e) {
      error = e.kind;
      notice = PlusNotice.error;
    }
    _end();
  }

  void _begin() {
    busy = true;
    notice = null;
    error = null;
    _notify();
  }

  void _end() {
    busy = false;
    _notify();
  }

  void _onStoreChange(PlusStatus s) => unawaited(_storeChanged(s));

  /// Asks the store again: it does not say that a period is over, and a
  /// subscription can be cancelled or refunded in the system settings.
  Future<void> refresh() async {
    if (busy || load != PlusLoad.ready) return;
    try {
      await _storeChanged(await backend.status());
    } on PurchaseException {
      // Offline: what is on the screen stays.
    }
  }

  /// The store's own window for the subscription, over the app; then what
  /// was changed there is asked for. False: there is none here.
  Future<bool> manage() async {
    final store = backend;
    if (store is! ManagedSubscription) return false;
    if (!await (store as ManagedSubscription).manage()) return false;
    notice = null;
    await refresh();
    return true;
  }

  /// The store tells something with no button pressed: a renewal, an
  /// approved request, a refund, the end.
  Future<void> _storeChanged(PlusStatus s) async {
    final had = status.active;
    await _apply(s);
    if (s.active) {
      if (notice == PlusNotice.pending) notice = PlusNotice.purchased;
    } else if (had) {
      notice = null;
      await _pricesAgain();
    }
    _notify();
  }

  /// The free month is used up after a subscription: the old plans would
  /// still promise it, and the store would charge at once.
  Future<void> _pricesAgain() async {
    try {
      final p = await backend.plans();
      if (p.isEmpty) return;
      plans = p;
      selected = p.where((x) => x.id == selected?.id).firstOrNull ?? p.first;
    } on PurchaseException catch (e) {
      error = e.kind;
      load = PlusLoad.failed;
    }
  }

  Future<void> _apply(PlusStatus s) async {
    status = s;
    entitlements.applyStore(s);
    final account = _account();
    final ex = exchange;
    if (!s.active || account == null || ex == null) return;
    try {
      final proof = await backend.proof(accountId: account.id);
      entitlements.applyToken(
        await ex.exchange(accountSession: account.session, proof: proof),
      );
      exchangeError = null;
    } on TokenExchangeException catch (e) {
      exchangeError = e.error;
    } on PurchaseException {
      exchangeError = TokenExchangeError.unknown;
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_changes.cancel());
    super.dispose();
  }
}

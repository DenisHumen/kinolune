// SPDX-License-Identifier: MPL-2.0
//
// SUB-016 → SUB-002: where a store purchase reaches `Entitlements`. The
// core's `EntitlementService` (pa-runtime) is not on FRB yet (SUB-010 brings
// it with accounts); until then this is the app's side of it: one
// [PlusEntitlements] that the purchase flow feeds and features ask
// (`allows('beta_channel')`). When the FRB call exists, [apply] forwards
// the same grant to the core, and nothing else changes for the callers.
//
// BUG-345: whether the person has Kinolune+ is asked here only ([allows]):
// the grant of this device (below) or the subscription of the signed-in
// account ([followAccount]), which also knows gifts, purchases on the web
// and on other devices.
//
// Two sources of this device's grant, the stronger wins:
//  - the store (RevenueCat) — works without an account; unlocks what the
//    app itself gates;
//  - our backend's signed token (SUB-024) — with an account; our services
//    check that token themselves, so the client's word is never enough for
//    anything that runs on our servers. In the app a token counts only
//    after the core's offline check (`pa-plus-token` over FRB,
//    plus_token.dart): [applyToken] takes what a verifier returned, and
//    [applyKeptToken] checks the token kept from the last exchange.

import 'package:flutter/foundation.dart';
import 'package:pa_purchases/pa_purchases.dart';

/// The features Kinolune+ gives: the candidates of ADR-0136 §2, the same
/// stable names as `Feature::ALL` in pa-runtime/src/entitlements.rs.
const kPlusFeatures = <String>[
  'remote_relay',
  'cloud_sync',
  'push',
  'provider_quota',
  'ai',
  'beta_channel',
  'cosmetics',
  'achievements',
  'remote_control',
];

/// Where the current grant comes from.
enum PlusGrantSource { none, store, backend }

/// What this user may use now, and until when.
@immutable
final class PlusGrant {
  const PlusGrant({
    required this.source,
    this.features = const {},
    this.until,
    this.token,
  });

  static const none = PlusGrant(source: PlusGrantSource.none);

  final PlusGrantSource source;
  final Set<String> features;

  /// When the grant ends (the store period, or the token's grace end).
  final DateTime? until;

  /// Our backend's signed token, when the grant comes from it.
  final EntitlementToken? token;
}

/// The app's Kinolune+ entitlements. Listen to it to show or hide paid
/// places; ask [allows] before using a paid feature.
class PlusEntitlements extends ValueNotifier<PlusGrant> {
  PlusEntitlements({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now,
      super(PlusGrant.none);

  final DateTime Function() _clock;

  Listenable? _account;
  bool Function(String feature)? _accountAllows;

  /// Counts the signed-in account's Kinolune+ too: [allows] of the account
  /// is asked every time, so its end, a ban and a sign-out show at once.
  /// Listeners hear every change of [account]. Replaces the account followed
  /// before.
  void followAccount(Listenable account, bool Function(String) allows) {
    unfollowAccount();
    _account = account..addListener(notifyListeners);
    _accountAllows = allows;
  }

  void unfollowAccount() {
    _account?.removeListener(notifyListeners);
    _account = null;
    _accountAllows = null;
  }

  @override
  void dispose() {
    unfollowAccount();
    super.dispose();
  }

  /// Whether [feature] (a name from [kPlusFeatures]) may be used now: with
  /// this device's grant or the account's.
  bool allows(String feature) =>
      _deviceAllows(feature) || (_accountAllows?.call(feature) ?? false);

  bool _deviceAllows(String feature) {
    final g = value;
    if (!g.features.contains(feature)) return false;
    final until = g.until;
    return until == null || _clock().isBefore(until);
  }

  /// The store's answer (after a purchase, a restore, a renewal or an
  /// expiry). Does not override a grant of our backend: the token knows
  /// purchases of every platform and is refreshed by its own exchange.
  void applyStore(PlusStatus status) {
    if (value.source == PlusGrantSource.backend) return;
    value = status.active
        ? PlusGrant(
            source: PlusGrantSource.store,
            features: kPlusFeatures.toSet(),
            until: status.expiresAt,
          )
        : PlusGrant.none;
  }

  /// Our backend's verified token for the signed-in account (from
  /// [EntitlementTokenExchange] or [EntitlementTokenVerifier]). A `free`
  /// token ends an earlier grant of the backend and leaves a store grant
  /// alone (the purchase's webhook may still be on its way).
  void applyToken(EntitlementToken token) {
    if (!token.plus) {
      if (value.source == PlusGrantSource.backend) value = PlusGrant.none;
      return;
    }
    value = PlusGrant(
      source: PlusGrantSource.backend,
      features: kPlusFeatures.toSet(),
      until: token.grantUntil,
      token: token,
    );
  }

  /// The token kept with the account session (SUB-010) at start-up or
  /// without network: only its signature is checked, the offline grace
  /// decides how long it counts. Returns whether it was accepted; a token
  /// that fails the check grants nothing.
  bool applyKeptToken(String token, EntitlementTokenVerifier verifier) {
    final EntitlementToken t;
    try {
      t = verifier.verify(token, now: _clock(), allowExpired: true);
    } on TokenVerificationException {
      return false;
    }
    final until = t.grantUntil;
    if (!t.plus || (until != null && !_clock().isBefore(until))) return false;
    applyToken(t);
    return true;
  }

  /// Forgets this device's grant; a followed account answers for itself.
  void clear() => value = PlusGrant.none;
}

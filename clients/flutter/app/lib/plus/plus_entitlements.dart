// SPDX-License-Identifier: MPL-2.0
//
// SUB-016 → SUB-002: where a store purchase reaches `Entitlements`. The
// core's `EntitlementService` (pa-runtime) is not on FRB yet (SUB-010 brings
// it with accounts); until then this is the app's side of it: one
// [PlusEntitlements] that the purchase flow feeds and features ask
// (`allows('beta_channel')`). When the FRB call exists, [apply] forwards
// the same grant to the core, and nothing else changes for the callers.
//
// Two sources, the stronger wins:
//  - the store (RevenueCat) — works without an account; unlocks what the
//    app itself gates;
//  - our backend's signed token (SUB-024) — with an account; our services
//    check that token themselves, so the client's word is never enough for
//    anything that runs on our servers.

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

  /// Whether [feature] (a name from [kPlusFeatures]) may be used now.
  bool allows(String feature) {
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

  /// Our backend's token for the signed-in account.
  void applyToken(EntitlementToken token) {
    value = PlusGrant(
      source: PlusGrantSource.backend,
      features: kPlusFeatures.toSet(),
      until: token.graceUntil ?? token.expiresAt,
      token: token,
    );
  }

  /// Sign-out or an account without a subscription.
  void clear() => value = PlusGrant.none;
}

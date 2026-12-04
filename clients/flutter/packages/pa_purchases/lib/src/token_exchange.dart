// SPDX-License-Identifier: MPL-2.0
//
// SUB-016 → SUB-024: with a Kinolune account the app holds our backend's
// signed entitlement token (`pa-plus-token`, ADR-0219). The backend learns
// about store purchases itself (RevenueCat webhooks: the app logs in to
// RevenueCat with the account id, [PurchaseBackend.proof]); the client only
// fetches the token and checks it offline. The real client is
// [HttpEntitlementTokenExchange]; tests use fakes.

import 'backend.dart';

/// Our backend's signed answer "this account has Kinolune+ until …", as
/// read from a token that passed [EntitlementTokenVerifier.verify]. Never
/// build one from the backend's JSON fields next to the token.
final class EntitlementToken {
  const EntitlementToken({
    required this.token,
    required this.plan,
    required this.expiresAt,
    this.graceUntil,
    this.until,
    this.accountId,
    this.lifetime = false,
  });

  /// The signed token (`kl2.…`, Ed25519) to show our services; the app
  /// keeps it with the account session.
  final String token;

  /// `plus` or `free` (signed in, no subscription).
  final String plan;

  /// When the token itself expires (refreshed about daily).
  final DateTime expiresAt;

  /// Until when features keep working offline after the paid period.
  final DateTime? graceUntil;

  /// End of the paid period.
  final DateTime? until;

  /// The cloud account the token is about (`sub`).
  final String? accountId;

  /// Kinolune+ without an end (no [until] and no [graceUntil]).
  final bool lifetime;

  bool get plus => plan == 'plus';

  /// When the grant of this token ends for the app: null — never.
  DateTime? get grantUntil =>
      lifetime ? null : (graceUntil ?? until ?? expiresAt);
}

/// A token that failed the offline check. [code]: `malformed`, `version`,
/// `unknown_key`, `bad_signature`, `expired`, `not_yet_valid`, `bad_key`,
/// `audience` (not an app token), `binding`, `no_keys` (the build has no
/// trusted keys).
final class TokenVerificationException implements Exception {
  const TokenVerificationException(this.code, [this.detail]);

  final String code;
  final String? detail;

  @override
  String toString() =>
      'TokenVerificationException($code${detail == null ? '' : ': $detail'})';
}

/// The offline check of our backend's tokens against the public keys built
/// into the app (the core's `pa-plus-token` over FRB in the app).
abstract interface class EntitlementTokenVerifier {
  /// The claims of [token] at [now]. [allowExpired]: the signature only, for
  /// the token kept from the last exchange while offline. Throws
  /// [TokenVerificationException].
  EntitlementToken verify(
    String token, {
    required DateTime now,
    bool allowExpired = false,
  });
}

/// A failed exchange.
enum TokenExchangeError {
  /// No connection to our backend.
  network,

  /// The account session is not valid any more: sign in again.
  unauthorized,

  /// The backend found no active purchase for this proof.
  notEntitled,

  /// The backend's token failed the offline check (wrong key, forged,
  /// another account): nothing is granted.
  invalidToken,

  /// Anything else.
  unknown,
}

final class TokenExchangeException implements Exception {
  const TokenExchangeException(this.error, [this.detail]);

  final TokenExchangeError error;
  final String? detail;

  @override
  String toString() =>
      'TokenExchangeException(${error.name}${detail == null ? '' : ': $detail'})';
}

/// Trades a store purchase for our backend's entitlement token.
abstract interface class EntitlementTokenExchange {
  /// [accountSession] — the signed-in account's session (SUB-010);
  /// [proof] — who bought, from [PurchaseBackend.proof]. Returns a verified
  /// `plus` token of the account [StoreProof.appUserId]. Throws
  /// [TokenExchangeException].
  Future<EntitlementToken> exchange({
    required String accountSession,
    required StoreProof proof,
  });
}

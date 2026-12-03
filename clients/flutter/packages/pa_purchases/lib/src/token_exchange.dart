// SPDX-License-Identifier: MPL-2.0
//
// SUB-016 → SUB-024: with a Kinolune account the store purchase is traded
// for our backend's signed entitlement token (docs/research/04 §2.3). The
// backend checks the purchase itself (RevenueCat or the stores' server
// APIs); the client only says who bought. Interface only here: the HTTP
// client comes with the backend (SUB-024), tests use a fake.

import 'backend.dart';

/// Our backend's signed answer "this account has Kinolune+ until …".
final class EntitlementToken {
  const EntitlementToken({
    required this.token,
    required this.plan,
    required this.expiresAt,
    this.graceUntil,
  });

  /// The signed token (Ed25519, PASETO v4.public or JWT EdDSA) to show our
  /// services; opaque to the app.
  final String token;

  /// The plan name the backend granted, e.g. "plus".
  final String plan;

  /// When the token itself expires (refreshed about daily).
  final DateTime expiresAt;

  /// Until when features keep working offline after [expiresAt].
  final DateTime? graceUntil;
}

/// A failed exchange.
enum TokenExchangeError {
  /// No connection to our backend.
  network,

  /// The account session is not valid any more: sign in again.
  unauthorized,

  /// The backend found no active purchase for this proof.
  notEntitled,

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
  /// [proof] — who bought, from [PurchaseBackend.proof]. Throws
  /// [TokenExchangeException].
  Future<EntitlementToken> exchange({
    required String accountSession,
    required StoreProof proof,
  });
}

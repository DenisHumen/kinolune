// SPDX-License-Identifier: MPL-2.0
//
// SUB-016 → SUB-024 (ADR-0219, ADR-0220): our backend's Kinolune+ token in
// the app. The token is checked by the core (`pa-plus-token` over FRB)
// against the public keys built into this build; only what passes becomes
// an entitlement. The network client of the backend is
// `HttpEntitlementTokenExchange` (pa_purchases).
//
// Both come from the build and are empty by default, so ordinary,
// contributor and full builds have no exchange at all (Kinolune+ stays
// hidden and in test mode until the owner launches it):
//   --dart-define=KINOLUNE_ACCOUNT_URL=https://…      the backend (SUB-010)
//   --dart-define=KINOLUNE_PLUS_TOKEN_KEYS=<b64url>,…  trusted Ed25519 keys

import 'package:flutter/foundation.dart';
import 'package:pa_core/pa_core.dart' as core;
import 'package:pa_purchases/pa_purchases.dart';

import '../config.dart';

/// Base URL of our account backend; the same define as the account client
/// (SUB-010). Empty — no backend.
const kPlusAccountUrl = String.fromEnvironment('KINOLUNE_ACCOUNT_URL');

/// The trusted public keys of entitlement tokens (Ed25519, base64url,
/// comma-separated: the current one and the previous one while a key
/// rotates). Never fetched from the backend that signs the tokens.
const kPlusTokenKeysDefine = String.fromEnvironment(
  'KINOLUNE_PLUS_TOKEN_KEYS',
);

/// [kPlusTokenKeysDefine] as a list.
List<String> plusTokenKeys([String define = kPlusTokenKeysDefine]) => [
  for (final k in define.split(','))
    if (k.trim().isNotEmpty) k.trim(),
];

/// The core's check of one token; replaced in tests (no native core there).
typedef PlusTokenCheck =
    core.PlusTokenClaims Function({
      required String token,
      required List<String> publicKeys,
      required int nowMs,
      required bool allowExpired,
    });

core.PlusTokenClaims _coreCheck({
  required String token,
  required List<String> publicKeys,
  required int nowMs,
  required bool allowExpired,
}) => core.plusTokenVerify(
  token: token,
  publicKeys: publicKeys,
  nowMs: nowMs,
  allowExpired: allowExpired,
);

/// [EntitlementTokenVerifier] over the core.
class CorePlusTokenVerifier implements EntitlementTokenVerifier {
  CorePlusTokenVerifier({List<String>? keys, PlusTokenCheck? check})
    : keys = keys ?? plusTokenKeys(),
      _check = check ?? _coreCheck;

  final List<String> keys;
  final PlusTokenCheck _check;

  @override
  EntitlementToken verify(
    String token, {
    required DateTime now,
    bool allowExpired = false,
  }) {
    try {
      return plusTokenFromClaims(
        token,
        _check(
          token: token,
          publicKeys: keys,
          nowMs: now.millisecondsSinceEpoch,
          allowExpired: allowExpired,
        ),
      );
    } on core.PlusTokenError catch (e) {
      throw TokenVerificationException(e.code, e.message);
    }
  }
}

/// The app's view of verified [claims] of [token].
@visibleForTesting
EntitlementToken plusTokenFromClaims(String token, core.PlusTokenClaims c) {
  DateTime? at(int? ms) =>
      ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  return EntitlementToken(
    token: token,
    plan: c.plus ? 'plus' : 'free',
    expiresAt: DateTime.fromMillisecondsSinceEpoch(c.expiresAtMs),
    until: at(c.untilMs),
    graceUntil: at(c.graceUntilMs),
    accountId: c.accountId,
    lifetime: c.plus && c.untilMs == null && c.graceUntilMs == null,
  );
}

/// The real token exchange of this build, or null when the build has no
/// backend URL, no trusted keys or no native core.
EntitlementTokenExchange? plusTokenExchange({
  String url = kPlusAccountUrl,
  List<String>? keys,
  bool rustCore = AppConfig.rustCore,
}) {
  final k = keys ?? plusTokenKeys();
  final base = Uri.tryParse(url);
  if (url.isEmpty || base == null || k.isEmpty || !rustCore) return null;
  try {
    return HttpEntitlementTokenExchange(
      baseUrl: base,
      verifier: CorePlusTokenVerifier(keys: k),
    );
  } on ArgumentError {
    // Not https: refuse rather than send the session in the clear.
    return null;
  }
}

// SPDX-License-Identifier: MPL-2.0
//
// SUB-016 → SUB-024: the network client of our backend's entitlement token
// (ADR-0220 «Обмен покупки на токен»). The backend's client-facing call:
//
//   GET <base>/v1/entitlement
//   Authorization: Bearer <account session>
//   200 {"token": "kl1.…", "plan": "free"|"plus", "until_ms", "exp_ms"}
//   401 {"error": "unauthorized"} — the session is gone
//
// Only `token` is used: everything the app grants is read from the token
// after the offline check ([EntitlementTokenVerifier]); `plan` and the
// times next to it are informational. The store purchase reaches the
// backend by itself (store → RevenueCat webhook, the app logged in to
// RevenueCat with the account id), so right after a purchase the backend
// may still say `free` for a few seconds: [exchange] asks again a few
// times before it gives up with `notEntitled`.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'backend.dart';
import 'token_exchange.dart';

/// [EntitlementTokenExchange] over HTTPS to our backend.
class HttpEntitlementTokenExchange implements EntitlementTokenExchange {
  /// [baseUrl] — the backend root (`https://…`; plain `http` only to a
  /// loopback address, for tests and local runs).
  HttpEntitlementTokenExchange({
    required Uri baseUrl,
    required this.verifier,
    HttpClient Function()? client,
    DateTime Function()? clock,
    Future<void> Function(Duration)? sleep,
    this.pendingRetries = 3,
    this.retryDelay = const Duration(seconds: 2),
    this.timeout = const Duration(seconds: 15),
  }) : _base = _checked(baseUrl),
       _client = client ?? HttpClient.new,
       _clock = clock ?? DateTime.now,
       _sleep = sleep ?? Future<void>.delayed;

  /// Longest answer read; a real one is well under 1 KiB.
  static const maxResponseBytes = 64 * 1024;

  final Uri _base;
  final HttpClient Function() _client;
  final DateTime Function() _clock;
  final Future<void> Function(Duration) _sleep;
  final EntitlementTokenVerifier verifier;

  /// How many more times [exchange] asks while the backend still says
  /// `free` (the purchase's webhook is on its way).
  final int pendingRetries;
  final Duration retryDelay;
  final Duration timeout;

  static Uri _checked(Uri u) {
    final loopback =
        u.host == 'localhost' ||
        (InternetAddress.tryParse(u.host)?.isLoopback ?? false);
    if (!(u.isScheme('https') || (u.isScheme('http') && loopback))) {
      throw ArgumentError.value(u, 'baseUrl', 'must be https');
    }
    if (u.hasQuery || u.hasFragment || u.userInfo.isNotEmpty) {
      throw ArgumentError.value(u, 'baseUrl', 'must be a plain base URL');
    }
    return u.path.endsWith('/') ? u : u.replace(path: '${u.path}/');
  }

  @override
  Future<EntitlementToken> exchange({
    required String accountSession,
    required StoreProof proof,
  }) async {
    for (var attempt = 0; ; attempt++) {
      final t = await refresh(accountSession: accountSession);
      if (t.accountId != proof.appUserId) {
        // The store purchase belongs to another account than this session:
        // never grant one account's subscription to another.
        throw const TokenExchangeException(
          TokenExchangeError.invalidToken,
          'account mismatch',
        );
      }
      if (t.plus) return t;
      if (attempt >= pendingRetries) {
        throw const TokenExchangeException(TokenExchangeError.notEntitled);
      }
      await _sleep(retryDelay);
    }
  }

  /// The current verified token of the session's account, `plus` or
  /// `free`: after sign-in, at start-up and when the kept token nears
  /// [EntitlementToken.expiresAt]. Throws [TokenExchangeException].
  Future<EntitlementToken> refresh({required String accountSession}) async {
    final body = await _get('v1/entitlement', accountSession);
    final token = body['token'];
    if (token is! String || token.isEmpty) {
      throw const TokenExchangeException(
        TokenExchangeError.unknown,
        'no token in the answer',
      );
    }
    try {
      return verifier.verify(token, now: _clock());
    } on TokenVerificationException catch (e) {
      throw TokenExchangeException(TokenExchangeError.invalidToken, e.code);
    }
  }

  Future<Map<String, Object?>> _get(String path, String session) async {
    final client = _client()..connectionTimeout = timeout;
    try {
      final req = await client.getUrl(_base.resolve(path)).timeout(timeout);
      req.followRedirects = false;
      req.headers
        ..set(HttpHeaders.authorizationHeader, 'Bearer $session')
        ..set(HttpHeaders.acceptHeader, 'application/json');
      final res = await req.close().timeout(timeout);
      final text = await _read(res).timeout(timeout);
      final status = res.statusCode;
      if (status == HttpStatus.ok) {
        final j = _json(text);
        if (j == null) {
          throw const TokenExchangeException(
            TokenExchangeError.unknown,
            'not a JSON object',
          );
        }
        return j;
      }
      final code = _json(text)?['error'];
      final detail = code is String ? code : 'http $status';
      throw TokenExchangeException(switch (status) {
        HttpStatus.unauthorized => TokenExchangeError.unauthorized,
        HttpStatus.tooManyRequests ||
        HttpStatus.badGateway ||
        HttpStatus.serviceUnavailable ||
        HttpStatus.gatewayTimeout => TokenExchangeError.network,
        _ => TokenExchangeError.unknown,
      }, detail);
    } on TokenExchangeException {
      rethrow;
    } on TimeoutException {
      throw const TokenExchangeException(TokenExchangeError.network, 'timeout');
    } on IOException catch (e) {
      // SocketException, HttpException, TLS errors.
      throw TokenExchangeException(
        TokenExchangeError.network,
        e.runtimeType.toString(),
      );
    } finally {
      client.close(force: true);
    }
  }

  static Future<String> _read(HttpClientResponse res) async {
    final bytes = <int>[];
    await for (final chunk in res) {
      bytes.addAll(chunk);
      if (bytes.length > maxResponseBytes) {
        throw const TokenExchangeException(
          TokenExchangeError.unknown,
          'answer too long',
        );
      }
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  static Map<String, Object?>? _json(String text) {
    try {
      final j = jsonDecode(text);
      return j is Map<String, Object?> ? j : null;
    } on FormatException {
      return null;
    }
  }
}

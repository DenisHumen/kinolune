// SPDX-License-Identifier: MPL-2.0
//
// SUB-010: a fake account backend (the calls of ADR-0222) on loopback HTTP,
// so tests drive the real HttpAccountBackend without a network. The real
// backend lives in a private repository; this fake only answers in its
// shapes. Test mode only: fake tokens, fake accounts, no provider is
// contacted, the entitlement token is an opaque fake string.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

class FakeAccountServer {
  FakeAccountServer._(this._server) {
    _server.listen(_handle);
  }

  static Future<FakeAccountServer> start() async => FakeAccountServer._(
    await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
  );

  final HttpServer _server;

  Uri get baseUrl => Uri.parse('http://127.0.0.1:${_server.port}/api/');

  /// Polls answered "pending" before the browser sign-in completes.
  int pendingPolls = 1;

  /// The user cancels in the browser.
  bool deny = false;

  /// Answer of `GET v1/entitlement` (`plan`, `until_ms`); the fake adds
  /// `token` and `exp_ms`.
  Map<String, Object?> entitlement = {'plan': 'free'};

  /// `DELETE v1/account` reports a store subscription that keeps running.
  bool storeSubscriptionContinues = false;

  /// Every request as "METHOD /path".
  final requests = <String>[];
  final tokens = <String>{};
  bool deleted = false;

  static const token = 'fake-session-token'; // gitleaks:allow

  Future<void> close() => _server.close(force: true);

  Map<String, Object?> get _account => {
    'account_id': 'acc-1',
    'created_ms': 1,
    'identities': [
      {'provider': 'google', 'email': 'viewer@example.org'},
    ],
  };

  Map<String, Object?> get _session => {
    'account_id': 'acc-1',
    'created': false,
    'session': token,
    'session_expires_ms': 4102444800000,
  };

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path.replaceFirst('/api/', '');
    requests.add('${req.method} $path');
    final body = await utf8.decoder.bind(req).join();
    final res = req.response;
    void json(int status, Object? value) {
      res.statusCode = status;
      res.headers.contentType = ContentType.json;
      res.write(jsonEncode(value));
    }

    final authed =
        req.headers.value(HttpHeaders.authorizationHeader) == 'Bearer $token' &&
        tokens.contains(token);
    switch ((req.method, path)) {
      case ('POST', 'v1/auth/apple/browser' || 'v1/auth/google/browser'):
        json(200, {
          'request_id': 'req-1',
          'url': 'https://accounts.example.org/sign-in/req-1',
          'interval_s': 0,
          'expires_in_s': 60,
        });
      case ('POST', 'v1/auth/browser/poll'):
        final id = (jsonDecode(body) as Map)['request_id'];
        if (id != 'req-1') {
          json(410, {});
        } else if (deny) {
          json(403, {});
        } else if (pendingPolls > 0) {
          pendingPolls--;
          json(202, {'status': 'pending'});
        } else {
          tokens.add(token);
          json(200, _session);
        }
      case ('POST', 'v1/auth/apple' || 'v1/auth/google'):
        tokens.add(token);
        json(201, {..._session, 'created': true});
      case ('GET', 'v1/account') when authed:
        json(200, _account);
      case ('GET', 'v1/entitlement') when authed:
        json(200, {
          'token': 'kl1.fake-entitlement', // gitleaks:allow
          'until_ms': null,
          'exp_ms': 4102444800000,
          ...entitlement,
        });
      case ('GET', 'v1/account/export') when authed:
        json(200, {'account': _account, 'entitlement': entitlement});
      case ('POST', 'v1/auth/logout') when authed:
        tokens.remove(token);
        res.statusCode = 204;
      case ('DELETE', 'v1/account') when authed:
        tokens.remove(token);
        deleted = true;
        json(200, {
          'deleted': true,
          'store_subscription_may_continue': storeSubscriptionContinues,
        });
      default:
        json(authed ? 404 : 401, {});
    }
    await res.close();
  }
}

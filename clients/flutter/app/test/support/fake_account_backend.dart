// SPDX-License-Identifier: MPL-2.0
//
// SUB-010: a fake account backend (the API of ADR-NNNN) on loopback HTTP,
// so tests drive the real HttpAccountBackend without a network. Test
// mode only: fake tokens, fake accounts, no provider is contacted.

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

  /// Answer of `GET v1/account/subscription`.
  Map<String, Object?> subscription = {'status': 'none', 'features': []};

  /// Every request as "METHOD /path".
  final requests = <String>[];
  final tokens = <String>{};
  bool deleted = false;

  static const token = 'fake-session-token'; // gitleaks:allow

  Future<void> close() => _server.close(force: true);

  Map<String, Object?> get _account => {
    'id': 'acc-1',
    'provider': 'google',
    'email': 'viewer@example.org',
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
          json(200, {'token': token, 'account': _account});
        }
      case ('POST', 'v1/auth/apple/id-token' || 'v1/auth/google/id-token'):
        tokens.add(token);
        json(200, {'token': token, 'account': _account});
      case ('GET', 'v1/account') when authed:
        json(200, _account);
      case ('GET', 'v1/account/subscription') when authed:
        json(200, subscription);
      case ('GET', 'v1/account/export') when authed:
        json(200, {'account': _account, 'subscription': subscription});
      case ('POST', 'v1/auth/sign-out') when authed:
        tokens.remove(token);
        res.statusCode = 204;
      case ('DELETE', 'v1/account') when authed:
        tokens.remove(token);
        deleted = true;
        res.statusCode = 204;
      default:
        json(authed ? 404 : 401, {});
    }
    await res.close();
  }
}

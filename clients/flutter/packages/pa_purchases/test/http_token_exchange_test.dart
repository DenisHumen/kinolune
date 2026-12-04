// SPDX-License-Identifier: MPL-2.0
//
// The token exchange client against a fake backend on loopback (the real
// backend is private; this follows its client-facing contract).

import 'dart:convert';
import 'dart:io';

import 'package:pa_purchases/pa_purchases.dart';
import 'package:test/test.dart';

void main() {
  final now = DateTime(2026, 12, 4, 12);
  const proof = StoreProof(store: BillingStore.appStore, appUserId: 'acct-1');

  late HttpServer server;
  late FakeTokenVerifier verifier;
  late List<HttpRequest> requests;

  /// What the fake backend answers: (status, JSON body) per request.
  late List<(int, Object?)> answers;

  String token({String account = 'acct-1', bool plus = true}) =>
      FakeTokenVerifier.issue(
        accountId: account,
        plus: plus,
        until: plus ? now.add(const Duration(days: 30)) : null,
        graceUntil: plus ? now.add(const Duration(days: 44)) : null,
        issuedAt: now,
        expiresAt: now.add(const Duration(days: 1)),
      );

  setUp(() async {
    verifier = FakeTokenVerifier();
    requests = [];
    answers = [];
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      requests.add(req);
      final (status, body) = answers.length > 1
          ? answers.removeAt(0)
          : answers.single;
      req.response
        ..statusCode = status
        ..headers.contentType = ContentType.json
        ..write(body is String ? body : jsonEncode(body));
      await req.response.close();
    });
  });

  tearDown(() => server.close(force: true));

  HttpEntitlementTokenExchange client({int retries = 2}) =>
      HttpEntitlementTokenExchange(
        baseUrl: Uri.parse('http://127.0.0.1:${server.port}/api'),
        verifier: verifier,
        clock: () => now,
        sleep: (_) async {},
        pendingRetries: retries,
      );

  Map<String, Object?> wire(String t, {String plan = 'plus'}) => {
    'token': t,
    'plan': plan,
    'until_ms': null,
    'exp_ms': now.add(const Duration(days: 1)).millisecondsSinceEpoch,
  };

  test('a plus token: GET v1/entitlement with the session, verified', () async {
    final t = token();
    answers = [(200, wire(t))];
    final got = await client().exchange(accountSession: 's-1', proof: proof);
    expect(got.token, t);
    expect(got.plus, isTrue);
    expect(got.accountId, 'acct-1');
    expect(got.until, now.add(const Duration(days: 30)));
    expect(got.grantUntil, now.add(const Duration(days: 44)));
    final r = requests.single;
    expect(r.method, 'GET');
    expect(r.uri.path, '/api/v1/entitlement');
    expect(r.headers.value(HttpHeaders.authorizationHeader), 'Bearer s-1');
    expect(verifier.calls.single, (t, false));
  });

  test('the grant comes from the token, not the JSON next to it', () async {
    // The answer claims plus, the signed token says free.
    answers = [(200, wire(token(plus: false)))];
    await expectLater(
      client(retries: 0).exchange(accountSession: 's', proof: proof),
      throwsA(_error(TokenExchangeError.notEntitled)),
    );
  });

  test('free while the webhook is on its way, then plus', () async {
    answers = [
      (200, wire(token(plus: false), plan: 'free')),
      (200, wire(token(plus: false), plan: 'free')),
      (200, wire(token())),
    ];
    final got = await client().exchange(accountSession: 's', proof: proof);
    expect(got.plus, isTrue);
    expect(requests, hasLength(3));
  });

  test('still free after the retries: notEntitled', () async {
    answers = [(200, wire(token(plus: false), plan: 'free'))];
    await expectLater(
      client().exchange(accountSession: 's', proof: proof),
      throwsA(_error(TokenExchangeError.notEntitled)),
    );
    expect(requests, hasLength(3));
  });

  test('refresh returns a free token as is', () async {
    answers = [(200, wire(token(plus: false), plan: 'free'))];
    final got = await client().refresh(accountSession: 's');
    expect(got.plus, isFalse);
  });

  test('a token of another account is refused', () async {
    answers = [(200, wire(token(account: 'acct-2')))];
    await expectLater(
      client().exchange(accountSession: 's', proof: proof),
      throwsA(_error(TokenExchangeError.invalidToken)),
    );
  });

  test('a token that fails the offline check grants nothing', () async {
    verifier.revoked.add('test');
    answers = [(200, wire(token()))];
    await expectLater(
      client().exchange(accountSession: 's', proof: proof),
      throwsA(_error(TokenExchangeError.invalidToken, 'unknown_key')),
    );
  });

  test('HTTP errors map to the exchange errors', () async {
    final cases = {
      401: TokenExchangeError.unauthorized,
      503: TokenExchangeError.network,
      429: TokenExchangeError.network,
      500: TokenExchangeError.unknown,
      404: TokenExchangeError.unknown,
    };
    for (final MapEntry(key: status, value: error) in cases.entries) {
      answers = [
        (status, {'error': 'e$status'}),
      ];
      await expectLater(
        client().refresh(accountSession: 's'),
        throwsA(_error(error, 'e$status')),
        reason: '$status',
      );
    }
  });

  test('a broken answer is unknown', () async {
    for (final body in ['not json', '[]', '{"plan": "plus"}']) {
      answers = [(200, body)];
      await expectLater(
        client().refresh(accountSession: 's'),
        throwsA(_error(TokenExchangeError.unknown)),
        reason: body,
      );
    }
  });

  test('no backend: network', () async {
    final port = server.port;
    await server.close(force: true);
    final c = HttpEntitlementTokenExchange(
      baseUrl: Uri.parse('http://127.0.0.1:$port/'),
      verifier: verifier,
    );
    await expectLater(
      c.refresh(accountSession: 's'),
      throwsA(_error(TokenExchangeError.network)),
    );
  });

  test('only https, except loopback', () {
    HttpEntitlementTokenExchange make(String u) =>
        HttpEntitlementTokenExchange(baseUrl: Uri.parse(u), verifier: verifier);
    expect(() => make('http://cloud.example/'), throwsArgumentError);
    expect(() => make('https://cloud.example/?x=1'), throwsArgumentError);
    expect(() => make('https://u:p@cloud.example/'), throwsArgumentError);
    make('https://cloud.example');
    make('http://localhost:8650');
    make('http://[::1]:8650/');
  });

  group('FakeTokenVerifier', () {
    test('expiry only without allowExpired', () {
      final t = token();
      final later = now.add(const Duration(days: 2));
      expect(
        () => verifier.verify(t, now: later),
        throwsA(
          isA<TokenVerificationException>().having(
            (e) => e.code,
            'code',
            'expired',
          ),
        ),
      );
      expect(verifier.verify(t, now: later, allowExpired: true).plus, isTrue);
    });

    test('lifetime plus', () {
      final t = FakeTokenVerifier.issue(
        accountId: 'a',
        issuedAt: now,
        expiresAt: now.add(const Duration(days: 1)),
      );
      final got = verifier.verify(t, now: now);
      expect(got.lifetime, isTrue);
      expect(got.grantUntil, isNull);
    });
  });
}

Matcher _error(TokenExchangeError e, [String? detail]) =>
    isA<TokenExchangeException>()
        .having((x) => x.error, 'error', e)
        .having((x) => x.detail, 'detail', detail ?? anything);

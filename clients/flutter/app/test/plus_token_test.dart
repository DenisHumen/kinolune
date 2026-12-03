// SPDX-License-Identifier: MPL-2.0
//
// SUB-016 → SUB-024: Kinolune+ entitlements from verified tokens only — the
// core verifier's mapping, the kept token at start-up, and a purchase
// traded for a token over HTTP with a fake backend on loopback.
//   flutter test test/plus_token_test.dart

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/plus/plus_entitlements.dart';
import 'package:kinolune/plus/plus_purchase_controller.dart';
import 'package:kinolune/plus/plus_token.dart';
import 'package:pa_core/pa_core.dart' as core;
import 'package:pa_purchases/pa_purchases.dart';

final now = DateTime(2026, 12, 4, 12);
const day = Duration(days: 1);

core.PlusTokenClaims _claims({
  bool plus = true,
  DateTime? until,
  DateTime? grace,
}) => core.PlusTokenClaims(
  accountId: 'acct-1',
  plus: plus,
  untilMs: until?.millisecondsSinceEpoch,
  graceUntilMs: grace?.millisecondsSinceEpoch,
  issuedAtMs: now.millisecondsSinceEpoch,
  expiresAtMs: now.add(day).millisecondsSinceEpoch,
  plusNow: plus,
);

void main() {
  group('CorePlusTokenVerifier', () {
    test('maps the core claims and passes keys, time and mode', () {
      final seen = <Object>[];
      final v = CorePlusTokenVerifier(
        keys: ['k1', 'k2'],
        check:
            ({
              required token,
              required publicKeys,
              required nowMs,
              required allowExpired,
            }) {
              seen.addAll([token, publicKeys, nowMs, allowExpired]);
              return _claims(
                until: now.add(const Duration(days: 30)),
                grace: now.add(const Duration(days: 44)),
              );
            },
      );
      final t = v.verify('kl1.x', now: now, allowExpired: true);
      expect(seen, [
        'kl1.x',
        ['k1', 'k2'],
        now.millisecondsSinceEpoch,
        true,
      ]);
      expect(t.plus, isTrue);
      expect(t.accountId, 'acct-1');
      expect(t.expiresAt, now.add(day));
      expect(t.grantUntil, now.add(const Duration(days: 44)));
      expect(t.lifetime, isFalse);
    });

    test('a refusal of the core becomes TokenVerificationException', () {
      final v = CorePlusTokenVerifier(
        keys: const [],
        check:
            ({
              required token,
              required publicKeys,
              required nowMs,
              required allowExpired,
            }) => throw const core.PlusTokenError(
              code: 'no_keys',
              message: 'none',
            ),
      );
      expect(
        () => v.verify('kl1.x', now: now),
        throwsA(
          isA<TokenVerificationException>().having(
            (e) => e.code,
            'code',
            'no_keys',
          ),
        ),
      );
    });

    test('lifetime plus has no end', () {
      final t = plusTokenFromClaims('t', _claims());
      expect(t.lifetime, isTrue);
      expect(t.grantUntil, isNull);
      expect(plusTokenFromClaims('t', _claims(plus: false)).lifetime, isFalse);
    });
  });

  test('no exchange without a backend URL, keys or the core', () {
    expect(plusTokenKeys(''), isEmpty);
    expect(plusTokenKeys(' a, ,b '), ['a', 'b']);
    expect(plusTokenExchange(url: '', keys: ['k']), isNull);
    expect(plusTokenExchange(url: 'https://c.example', keys: []), isNull);
    expect(
      plusTokenExchange(url: 'https://c.example', keys: ['k'], rustCore: false),
      isNull,
    );
    expect(plusTokenExchange(url: 'http://c.example', keys: ['k']), isNull);
    expect(
      plusTokenExchange(url: 'https://c.example', keys: ['k']),
      isA<HttpEntitlementTokenExchange>(),
    );
    // Ordinary builds define neither.
    expect(plusTokenExchange(), isNull);
  });

  group('PlusEntitlements and tokens', () {
    late FakeTokenVerifier verifier;
    setUp(() => verifier = FakeTokenVerifier());

    String issue({bool plus = true, Duration grace = const Duration(days: 8)}) =>
        FakeTokenVerifier.issue(
          accountId: 'acct-1',
          plus: plus,
          until: plus ? now.add(const Duration(days: 2)) : null,
          graceUntil: plus ? now.add(grace) : null,
          issuedAt: now,
          expiresAt: now.add(day),
        );

    test('the kept token counts offline until its grace end', () {
      var clock = now.add(const Duration(days: 3)); // token itself expired
      final e = PlusEntitlements(clock: () => clock);
      expect(e.applyKeptToken(issue(), verifier), isTrue);
      expect(verifier.calls.single.$2, isTrue, reason: 'allowExpired');
      expect(e.value.source, PlusGrantSource.backend);
      expect(e.allows('cloud_sync'), isTrue);
      clock = now.add(const Duration(days: 9));
      expect(e.allows('cloud_sync'), isFalse);
    });

    test('a forged, free or spent kept token grants nothing', () {
      final e = PlusEntitlements(clock: () => now.add(const Duration(days: 9)));
      verifier.revoked.add('test');
      expect(e.applyKeptToken(issue(), verifier), isFalse);
      verifier.revoked.clear();
      expect(e.applyKeptToken('garbage', verifier), isFalse);
      expect(e.applyKeptToken(issue(plus: false), verifier), isFalse);
      expect(e.applyKeptToken(issue(), verifier), isFalse, reason: 'spent');
      expect(e.value.source, PlusGrantSource.none);
    });

    test('a free token ends the backend grant, not the store one', () {
      final e = PlusEntitlements(clock: () => now)
        ..applyStore(PlusStatus(active: true, expiresAt: now.add(day)))
        ..applyToken(verifier.verify(issue(plus: false), now: now));
      expect(e.value.source, PlusGrantSource.store);
      e
        ..applyToken(verifier.verify(issue(), now: now))
        ..applyToken(verifier.verify(issue(plus: false), now: now));
      expect(e.value.source, PlusGrantSource.none);
    });
  });

  group('purchase → token over HTTP (fake backend)', () {
    late HttpServer server;
    late List<String> auth;
    late String Function() answer;

    setUp(() async {
      auth = [];
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        auth.add(req.headers.value(HttpHeaders.authorizationHeader) ?? '');
        req.response
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'token': answer(), 'plan': 'plus'}));
        await req.response.close();
      });
    });
    tearDown(() => server.close(force: true));

    Future<(PlusPurchaseController, PlusEntitlements)> buy() async {
      final ents = PlusEntitlements(clock: () => now);
      final c = PlusPurchaseController(
        backend: FakePurchaseBackend(clock: () => now),
        entitlements: ents,
        exchange: HttpEntitlementTokenExchange(
          baseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
          verifier: FakeTokenVerifier(),
          clock: () => now,
          sleep: (_) async {},
          pendingRetries: 1,
        ),
        account: () => (id: 'acct-1', session: 's-1'),
      );
      addTearDown(c.dispose);
      await c.start();
      await c.buy();
      return (c, ents);
    }

    test('a verified plus token becomes the backend grant', () async {
      final token = FakeTokenVerifier.issue(
        accountId: 'acct-1',
        until: now.add(const Duration(days: 30)),
        graceUntil: now.add(const Duration(days: 44)),
        issuedAt: now,
        expiresAt: now.add(day),
      );
      answer = () => token;
      final (c, ents) = await buy();
      expect(c.exchangeError, isNull);
      expect(auth.first, 'Bearer s-1');
      expect(ents.value.source, PlusGrantSource.backend);
      expect(ents.value.token?.token, token);
      expect(ents.value.until, now.add(const Duration(days: 44)));
    });

    test('a token of another account keeps only the store grant', () async {
      answer = () => FakeTokenVerifier.issue(
        accountId: 'acct-2',
        issuedAt: now,
        expiresAt: now.add(day),
      );
      final (c, ents) = await buy();
      expect(c.exchangeError, TokenExchangeError.invalidToken);
      expect(ents.value.source, PlusGrantSource.store);
    });
  });
}

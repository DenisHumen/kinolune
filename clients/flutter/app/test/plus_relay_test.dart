// SPDX-License-Identifier: MPL-2.0
//
// SUB-011: when the app grants our relay to this device and its servers.
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/sources/plus_relay.dart';

void main() {
  late DateTime now;
  late List<String> calls;
  String? account;
  bool allowed = true;
  Object? fail;

  PlusRelayController controller() => PlusRelayController(
    grant:
        ({
          required Uri baseUrl,
          required String accountId,
          required String serviceToken,
        }) async {
          if (fail case final Object e) throw e;
          calls.add('$baseUrl $accountId $serviceToken');
          return const PlusRelayGrant(
            device: 'aa',
            servers: 1,
            url: 'https://relay.example.test',
            expiresMs: 42,
          );
        },
    accountId: () => account,
    relayToken: () async => 'tok',
    baseUrl: () => Uri.parse('https://api.example.test'),
    allowed: () => allowed,
    now: () => now,
  );

  setUp(() {
    now = DateTime(2026, 12, 15, 10);
    calls = [];
    account = 'acc';
    allowed = true;
    fail = null;
  });

  test('grants once, then at most twice a day unless forced', () async {
    final c = controller();
    await c.grantNow();
    expect(calls, ['https://api.example.test acc tok']);
    expect(c.granted?.url, 'https://relay.example.test');
    expect(c.blocked, isNull);
    // Coming to the front an hour later sends nothing.
    now = now.add(const Duration(hours: 1));
    await c.grantNow();
    expect(calls, hasLength(1));
    // A server on our relay was just checked: at once.
    await c.grantNow(force: true);
    expect(calls, hasLength(2));
    // Half a day later the grant is renewed.
    now = now.add(const Duration(hours: 12));
    await c.grantNow();
    expect(calls, hasLength(3));
  });

  test('nothing without an account or without Kinolune+', () async {
    final c = controller();
    account = null;
    await c.grantNow(force: true);
    allowed = false;
    account = 'acc';
    await c.grantNow(force: true);
    expect(calls, isEmpty);
    expect(c.granted, isNull);
  });

  test('a refused grant says why and is tried again', () async {
    final c = controller();
    fail = const PlusRelayException('plus_required');
    await c.grantNow();
    expect(c.blocked, 'plus_required');
    fail = const AccountException('network');
    await c.grantNow();
    expect(c.blocked, 'network');
    fail = null;
    await c.grantNow();
    expect(c.blocked, isNull);
    expect(calls, hasLength(1));
  });
}

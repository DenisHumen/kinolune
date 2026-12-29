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
  Object? noToken;
  int ends = 0;

  /// Servers the end did not reach.
  int missed = 0;

  /// What is kept over restarts.
  String? kept;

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
    relayToken: () async {
      if (noToken case final Object e) throw e;
      return 'tok';
    },
    end: () async {
      ends++;
      return missed;
    },
    recall: () async => kept,
    remember: (id) async => kept = id,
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
    noToken = null;
    ends = 0;
    missed = 0;
    kept = null;
    relayRuns.value = null;
  });

  tearDown(() => relayRuns.value = null);

  test('Kinolune+ is new: the servers hear of it at once', () async {
    final c = controller();
    allowed = false;
    await c.entitlementsChanged();
    expect(calls, isEmpty);
    allowed = true;
    await c.entitlementsChanged();
    await c.entitlementsChanged();
    expect(calls, hasLength(1));
    expect(ends, 0);
  });

  test('it ended: the servers leave our relay, once, by the word of the '
      'backend only', () async {
    final c = controller();
    await c.grantNow();
    // No network, a sign-out: nothing is known.
    allowed = false;
    noToken = const AccountException('network');
    await c.entitlementsChanged();
    account = null;
    await c.entitlementsChanged();
    expect(ends, 0);
    account = 'acc';
    noToken = const AccountException('plus_required');
    await c.entitlementsChanged();
    await c.entitlementsChanged();
    expect(ends, 1);
  });

  test('it ended while the app was closed: the next start says so', () async {
    await controller().grantNow();
    expect(kept, 'acc');
    allowed = false;
    noToken = const AccountException('plus_required');
    // Nobody at home the first time: said again later, then no more.
    missed = 1;
    final c = controller();
    await c.entitlementsChanged();
    expect((ends, kept), (1, 'acc'));
    missed = 0;
    final next = controller();
    await next.entitlementsChanged();
    await next.entitlementsChanged();
    expect((ends, kept), (2, null));
  });

  test('somebody who never had it ends nothing', () async {
    allowed = false;
    noToken = const AccountException('plus_required');
    await controller().entitlementsChanged();
    expect(ends, 0);
  });

  test('whether our relay runs is the backend\'s answer', () async {
    final c = controller();
    expect(relayRuns.value, isNull);
    fail = const PlusRelayException('relay_not_ready');
    await c.grantNow();
    expect(relayRuns.value, isFalse);
    fail = const PlusRelayException('unreachable');
    await c.grantNow();
    expect(relayRuns.value, isFalse);
    fail = null;
    await c.grantNow();
    expect(relayRuns.value, isTrue);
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

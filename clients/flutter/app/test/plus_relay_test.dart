// SPDX-License-Identifier: MPL-2.0
//
// SUB-011: when the app grants our relay to this device and its servers.
import 'dart:async';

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

  /// Holds the token back until it completes.
  Completer<void>? hold;

  /// The own servers on our relay.
  Set<String> servers = {'s1'};

  PlusRelayController controller() => PlusRelayController(
    grant:
        ({
          required Uri baseUrl,
          required String accountId,
          required String serviceToken,
        }) async {
          if (fail case final Object e) throw e;
          calls.add('$baseUrl $accountId $serviceToken');
          return PlusRelayGrant(
            device: 'aa',
            servers: servers.length,
            url: servers.isEmpty ? null : 'https://relay.example.test',
            expiresMs: servers.isEmpty ? null : 42,
          );
        },
    accountId: () => account,
    relayToken: () async {
      await hold?.future;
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
    servers: () async => servers,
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
    servers = {'s1'};
    hold = null;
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

  test('BUG-790: a grant without a server is not fresh', () async {
    servers = {};
    final c = controller();
    await c.entitlementsChanged();
    expect(calls, hasLength(1));
    servers = {'s1'};
    await c.grantNow();
    expect(calls, hasLength(2));
    // Now it is.
    await c.grantNow();
    expect(calls, hasLength(2));
  });

  test('BUG-790: a server that came later gets its grant, once', () async {
    servers = {};
    final c = controller();
    await c.grantNow();
    await c.serversChanged();
    expect(calls, hasLength(1));
    servers = {'s1'};
    await c.serversChanged();
    await c.serversChanged();
    expect(calls, hasLength(2));
    // A second one, though the last grant is fresh.
    servers = {'s1', 's2'};
    await c.serversChanged();
    await c.serversChanged();
    expect(calls, hasLength(3));
    // One that left needs none.
    servers = {'s2'};
    await c.serversChanged();
    expect(calls, hasLength(3));
  });

  test('BUG-790: a server that came during a grant gets its own', () async {
    final c = controller();
    hold = Completer<void>();
    final running = c.grantNow();
    await pumpEventQueue();
    servers = {'s1', 's2'};
    await c.serversChanged();
    expect(calls, isEmpty);
    hold!.complete();
    await running;
    await pumpEventQueue();
    expect(calls, hasLength(2));
  });

  for (final code in ['network', 'server']) {
    test('BUG-790: $code: asked again when the network is back', () async {
      final c = controller();
      addTearDown(c.dispose);
      noToken = AccountException(code);
      await c.grantNow();
      noToken = null;
      await c.networkChanged(online: false);
      expect(calls, isEmpty);
      await c.networkChanged(online: true);
      await c.networkChanged(online: true);
      expect(calls, hasLength(1));
      expect(c.blocked, isNull);
    });
  }

  test('BUG-790: a refusal is not asked again with the network', () async {
    final c = controller();
    addTearDown(c.dispose);
    noToken = const AccountException('plus_required');
    await c.grantNow();
    noToken = null;
    await c.networkChanged(online: true);
    expect(calls, isEmpty);
  });

  testWidgets('BUG-806: a backend that is down is asked again by itself, '
      'less and less often', (t) async {
    final c = controller();
    fail = const PlusRelayException('unreachable');
    await c.grantNow();
    fail = null;
    await t.pump(const Duration(seconds: 59));
    expect(calls, isEmpty);
    await t.pump(const Duration(seconds: 2));
    expect(calls, hasLength(1));

    // It works: nothing more by itself.
    await t.pump(const Duration(minutes: 30));
    expect(calls, hasLength(1));

    // Down for long: after 1, 2, 5, 10 and 10 minutes.
    fail = const PlusRelayException('unreachable');
    await c.grantNow(force: true);
    for (final minutes in [1, 2, 5, 10]) {
      await t.pump(Duration(minutes: minutes));
    }
    // A try from elsewhere does not put off the one that waits.
    await t.pump(const Duration(minutes: 9));
    await c.grantNow(force: true);
    fail = null;
    await t.pump(const Duration(seconds: 59));
    expect(calls, hasLength(1));
    await t.pump(const Duration(seconds: 2));
    expect(calls, hasLength(2));

    // The network came back, but not the backend: the short pause again.
    fail = const PlusRelayException('unreachable');
    await c.grantNow(force: true);
    await t.pump(const Duration(minutes: 1));
    await c.networkChanged(online: true);
    fail = null;
    await t.pump(const Duration(seconds: 61));
    expect(calls, hasLength(3));

    // A refusal is not asked again.
    fail = const PlusRelayException('unreachable');
    await c.grantNow(force: true);
    fail = const PlusRelayException('plus_required');
    await c.grantNow(force: true);
    fail = null;
    await t.pump(const Duration(minutes: 30));
    expect(calls, hasLength(3));

    // No timer outlives the controller: the test fails on one.
    fail = const PlusRelayException('unreachable');
    c.onResume();
    await t.pump();
    c.dispose();
  });
}

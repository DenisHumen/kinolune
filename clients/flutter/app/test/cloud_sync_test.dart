// SPDX-License-Identifier: MPL-2.0
//
// SUB-012, SYNC-022: when cloud sync rounds run. Right after a change made
// here (many in a row share a round), when the backend says that another
// device wrote (over a real loopback connection), every few minutes as the
// fallback, again after a failure; and not one request without Kinolune+.
//   flutter test test/cloud_sync_test.dart

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/sync/cloud_sync_controller.dart';
import 'package:kinolune/sync/device_sync.dart';

import 'support/fake_account_backend.dart';
import 'support/fake_device_keys.dart';

Future<void> _until(String what, bool Function() ok) async {
  final end = DateTime.now().add(const Duration(seconds: 5));
  while (!ok()) {
    if (DateTime.now().isAfter(end)) fail('timed out: $what');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

Future<void> _wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  group('rounds', () {
    late FakeDeviceSync sync;
    late CloudSyncController c;
    var allowed = true;
    var refusals = 0;

    setUp(() {
      allowed = true;
      refusals = 0;
      sync = FakeDeviceSync.demo();
      c = CloudSyncController(
        sync: sync,
        accountId: () => 'acc-1',
        syncToken: () async => 'svc-sync',
        baseUrl: () => Uri.parse('https://api.example.org'),
        allowed: () => allowed,
        refused: () => refusals++,
        settle: const Duration(milliseconds: 40),
        settleMax: const Duration(milliseconds: 120),
        retry: const Duration(milliseconds: 40),
      );
    });
    tearDown(() => c.dispose());

    test('run only when on, with the account and a sync token', () async {
      await c.load();
      await c.runNow();
      sync.changeHere();
      await _wait(80);
      expect(sync.cloudRounds, isEmpty, reason: 'off: no round');
      await c.setEnabled(true);
      expect(sync.cloudRounds.single, (
        Uri.parse('https://api.example.org'),
        'acc-1',
        'svc-sync',
      ));
      expect(c.state.enabled, isTrue);
      expect(c.state.lastSync, isNotNull);
      await c.setEnabled(false);
      await c.runNow();
      expect(sync.cloudRounds, hasLength(1));
    });

    test('a change here goes out once it settles', () async {
      await c.setEnabled(true);
      sync.cloudRounds.clear();
      sync.changeHere();
      await _wait(10);
      expect(sync.cloudRounds, isEmpty, reason: 'it settles first');
      await _until('a round', () => sync.cloudRounds.length == 1);
    });

    test('changes without a pause do not wait for ever, nor flood', () async {
      await c.setEnabled(true);
      sync.cloudRounds.clear();
      for (var i = 0; i < 100; i++) {
        sync.changeHere();
        await _wait(5);
      }
      await _wait(200);
      expect(sync.cloudRounds.length, inInclusiveRange(2, 8));
    });

    test('a failed round is tried again by itself', () async {
      await c.setEnabled(true);
      sync.cloudRounds.clear();
      sync.cloudError = FolderSyncError.unavailable;
      await c.runNow();
      expect(sync.cloudRounds, hasLength(1));
      sync.cloudError = null;
      await _until('the next try', () => sync.cloudRounds.length == 2);
      await _wait(200);
      expect(sync.cloudRounds, hasLength(2), reason: 'it went through');
    });

    test('without Kinolune+ nothing runs, and it says why', () async {
      allowed = false;
      await c.setEnabled(true);
      sync.changeHere();
      await _wait(150);
      expect(sync.cloudRounds, isEmpty);
      expect(c.blocked, 'plus_required');
    });

    test(
      'a device event before the news of Kinolune+ takes no round',
      () async {
        final account = ValueNotifier(0);
        addTearDown(account.dispose);
        allowed = false;
        final c = CloudSyncController(
          sync: sync,
          accountId: () => 'acc-1',
          syncToken: () async => 'svc-sync',
          baseUrl: () => Uri.parse('https://api.example.org'),
          allowed: () => allowed,
          account: account,
        );
        addTearDown(c.dispose);
        await c.setEnabled(true);
        expect(c.blocked, 'plus_required');
        allowed = true;
        sync.remoteHere(const []); // the devices changed
        await _wait(20);
        account.value++;
        await _until('a round at once', () => sync.cloudRounds.length == 1);
        expect(c.blocked, isNull);
      },
    );

    test('a refusal asks the account what happened', () async {
      await c.setEnabled(true);
      sync.cloudError = FolderSyncError.denied;
      await c.runNow();
      expect(refusals, 1);
    });
  });

  group('another device wrote', () {
    late FakeAccountServer server;
    late AccountController account;
    late FakeDeviceSync sync;
    late CloudSyncController c;

    setUp(() async {
      server = await FakeAccountServer.start();
      server
        ..pendingPolls = 0
        ..entitlement = {'plan': 'plus', 'until_ms': 4102444800000};
      account = AccountController(
        backend: HttpAccountBackend(server.baseUrl),
        store: MemorySecureStore(),
        // Cloud sync alone: the remote has its own group below.
        entitlements: MemoryEntitlements(plan: const ['cloud_sync']),
        deviceKeys: FakeDeviceKeys(),
      );
      sync = FakeDeviceSync.demo();
      c = CloudSyncController.forAccount(sync, account);
      await account.signIn(AccountProvider.google, (_) async => true);
    });
    tearDown(() async {
      c.dispose();
      account.dispose();
      await server.close();
    });

    int events() =>
        server.requests.where((r) => r == 'GET v1/sync/events').length;

    test('wakes this one at once, over one open request', () async {
      await c.setEnabled(true);
      await _until('the stream', () => server.eventStreams.length == 1);
      await _until('the first number', () => sync.cloudRounds.length == 2);
      for (var i = 0; i < 3; i++) {
        final rounds = sync.cloudRounds.length;
        final began = DateTime.now();
        await server.wake();
        await _until('a round', () => sync.cloudRounds.length > rounds);
        expect(
          DateTime.now().difference(began),
          lessThan(const Duration(seconds: 1)),
        );
      }
      expect(events(), 1);
      expect(server.serviceTokens, hasLength(1));
    });

    test('the stream is opened again after a deploy', () async {
      await c.setEnabled(true);
      await _until('the stream', () => server.eventStreams.length == 1);
      await server.closeEvents();
      await _until('again', () => events() == 2);
    });

    test('no stream in the background, back with the app', () async {
      await c.setEnabled(true);
      await _until('the stream', () => server.eventStreams.length == 1);
      c.onHide();
      expect(c.listening, isFalse);
      server.eventStreams.clear();
      final rounds = sync.cloudRounds.length;
      c.onResume();
      await _until('a round', () => sync.cloudRounds.length > rounds);
      await _until('the stream', () => server.eventStreams.length == 1);
    });

    test('a cancel closes the connection at once', () async {
      // A plain socket: an HttpServer does not tell that the peer left.
      final raw = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(raw.close);
      final left = Completer<void>();
      raw.listen((s) {
        s
          ..write(
            'HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\n\r\n'
            'data: 7\n\n',
          )
          ..listen(
            (_) {},
            onError: (_) {},
            onDone: () {
              if (!left.isCompleted) left.complete();
            },
          );
      });
      final backend = HttpAccountBackend(
        Uri.parse('http://127.0.0.1:${raw.port}'),
      );
      final first = Completer<CloudEvent>();
      final sub = backend
          .syncEvents(
            'svc',
            prove: ({
              required method,
              required path,
              required body,
              token,
            }) async => 'proof',
          )
          .listen(first.complete);
      expect((await first.future as CloudWrites).count, 7);
      await sub.cancel();
      await left.future.timeout(const Duration(seconds: 2));
    });

    test('a ban closes it and nothing is asked any more', () async {
      await c.setEnabled(true);
      await _until('the stream', () => server.eventStreams.length == 1);
      server.ban = {'reason': 'r', 'since_ms': 1, 'until_ms': null};
      await account.refresh();
      expect(c.listening, isFalse);
      final asked = server.requests.length;
      final rounds = sync.cloudRounds.length;
      sync.changeHere();
      c.onResume();
      await _wait(1300);
      expect(server.requests, hasLength(asked));
      expect(sync.cloudRounds, hasLength(rounds));
      server.ban = null;
      await account.refresh();
      await _until('a round', () => sync.cloudRounds.length > rounds);
    });

    test('signed in without Kinolune+: not one sync request', () async {
      server.entitlement = {'plan': 'free'};
      await account.refresh();
      final asked = server.requests.length;
      await c.setEnabled(true);
      sync.changeHere();
      c.onResume();
      await _wait(1300);
      expect(server.requests, hasLength(asked));
      expect(sync.cloudRounds, isEmpty);
    });
  });

  group('the remote away from home', () {
    const me = 'kdemo-desktop';
    late FakeAccountServer server;
    late AccountController account;
    late FakeDeviceSync sync;
    late CloudSyncController c;

    setUp(() async {
      server = await FakeAccountServer.start();
      server
        ..pendingPolls = 0
        ..entitlement = {'plan': 'plus', 'until_ms': 4102444800000};
      account = AccountController(
        backend: HttpAccountBackend(server.baseUrl),
        store: MemorySecureStore(),
        entitlements: MemoryEntitlements(plan: const ['remote_control']),
        deviceKeys: FakeDeviceKeys(),
      );
      sync = FakeDeviceSync.demo();
      c = CloudSyncController.forAccount(sync, account);
    });
    tearDown(() async {
      c.dispose();
      account.dispose();
      await server.close();
    });

    Future<void> signIn() async {
      await account.signIn(AccountProvider.google, (_) async => true);
    }

    Future<void> streamOpen() =>
        _until('the stream', () => server.eventStreams.length == 1);

    bool away() => sync.devices().any((d) => d.away);

    test('needs no cloud sync: who listens is away, frames come in', () async {
      await signIn();
      await streamOpen();
      expect(server.peers, [me]);
      await server.send('here', ['kdemo-phone', 'kdemo-tv']);
      await _until('the phone is away', away);
      expect(sync.devices().where((d) => d.away).map((d) => d.id), [
        'kdemo-phone',
      ], reason: 'the TV is at home');
      await server.send('remote', {'action': 'command'});
      await _until('the frame', () => sync.awayFrames.length == 1);
      expect(sync.awayFrames.single, '{"action":"command"}');
      await server.send('news', 1);
      await server.send('here', 'not a list');
      await server.wake();
      await server.send('remote', {'action': 'state'});
      await _until('the next frame', () => sync.awayFrames.length == 2);
      expect(sync.heres, hasLength(1));
      expect(sync.cloudRounds, isEmpty, reason: 'cloud sync is off');
    });

    test('what the core made ready is posted, in order', () async {
      await signIn();
      await streamOpen();
      for (var i = 0; i < 5; i++) {
        sync.postAway('{"to":["kdemo-phone"],"frame":{"n":$i}}');
      }
      await _until('the posts', () => server.remotePosts.length == 5);
      expect(server.remotePosts.map((p) => (p['frame']! as Map)['n']), [
        0,
        1,
        2,
        3,
        4,
      ]);
    });

    test('a post that breaks does not hold the next ones', () async {
      final posted = <String>[];
      final broken = CloudSyncController(
        sync: sync,
        accountId: () => 'acc-1',
        syncToken: () async => 'svc',
        baseUrl: () => server.baseUrl,
        remoteAllowed: () => true,
        postRemote: (body) async {
          posted.add(body);
          if (posted.length == 1) throw StateError('broken');
        },
      );
      addTearDown(broken.dispose);
      sync
        ..postAway('1')
        ..postAway('2');
      await _until('both', () => posted.length == 2);
      expect(posted, ['1', '2']);
    });

    test('a lost stream, a hidden app: nobody is away', () async {
      await signIn();
      await streamOpen();
      await server.send('here', ['kdemo-phone']);
      await _until('away', away);
      await server.closeEvents();
      await _until('gone', () => !away());
      await _until('again', () => server.peers.length == 2);
      await streamOpen();
      await server.send('here', ['kdemo-phone']);
      await _until('away again', away);
      c.onHide();
      expect(c.listening, isFalse);
      expect(away(), isFalse);
    });

    test('a phone the watch woke listens for a moment', () async {
      c.dispose();
      c = CloudSyncController(
        sync: sync,
        accountId: () => account.account?.id,
        syncToken: () async => 'svc',
        baseUrl: () => account.backendUrl,
        events: account.syncEvents,
        remoteAllowed: () => account.remoteAwayAllowed,
        postRemote: (_) async {},
        account: account,
        awakeFor: const Duration(milliseconds: 300),
      );
      c.onHide();
      await signIn();
      expect(c.listening, isFalse, reason: 'in the background');
      await sync.reconnect();
      await streamOpen();
      await _until('asleep again', () => !c.listening);
    });

    test('without the subscription, a family or a backend: nothing', () async {
      server.entitlement = {'plan': 'free'};
      await signIn();
      final asked = server.requests.length;
      c.onResume();
      await _wait(300);
      expect(server.requests, hasLength(asked));

      // Alone: nobody to reach.
      server.entitlement = {'plan': 'plus', 'until_ms': 4102444800000};
      await sync.unpair(me);
      await account.refresh();
      await _wait(300);
      expect(server.eventStreams, isEmpty);

      // A build without the backend address.
      final none = CloudSyncController(
        sync: FakeDeviceSync.demo(),
        accountId: () => 'acc-1',
        syncToken: () async => 'svc',
        baseUrl: () => null,
        events: ({peer}) => fail('no backend, no request'),
        remoteAllowed: () => true,
        postRemote: (_) async {},
      );
      addTearDown(none.dispose);
      await none.load();
      expect(none.listening, isFalse);
    });

    test('the end of Kinolune+ closes it', () async {
      await signIn();
      await streamOpen();
      await server.send('here', ['kdemo-phone']);
      await _until('away', away);
      server.entitlement = {'plan': 'free'};
      await account.refresh();
      expect(c.listening, isFalse);
      expect(away(), isFalse);
    });
  });
}

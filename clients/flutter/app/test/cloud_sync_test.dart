// SPDX-License-Identifier: MPL-2.0
//
// SUB-012, SYNC-022: when cloud sync rounds run. Right after a change made
// here (many in a row share a round), when the backend says that another
// device wrote (over a real loopback connection), every few minutes as the
// fallback, again after a failure; and not one request without Kinolune+.
//   flutter test test/cloud_sync_test.dart

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:fake_async/fake_async.dart';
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

/// Tells when each round starts.
class _TimedSync extends FakeDeviceSync {
  _TimedSync(this.onRound) : super(id: 'kme', name: 'Me');

  final void Function() onRound;

  @override
  bool get paired => true;

  @override
  Future<CloudSyncState> cloudSyncNow({
    required Uri baseUrl,
    required String accountId,
    required String serviceToken,
    int? heard,
  }) {
    onRound();
    return super.cloudSyncNow(
      baseUrl: baseUrl,
      accountId: accountId,
      serviceToken: serviceToken,
      heard: heard,
    );
  }
}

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
        gap: const Duration(milliseconds: 120),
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
      await _wait(120);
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

    test('a refusal asks the account what happened', () async {
      await c.setEnabled(true);
      sync.cloudError = FolderSyncError.denied;
      await c.runNow();
      expect(refusals, 1);
    });
  });

  // BUG-246, on a simulated clock: the pace of the rounds of one device. What
  // a round costs in requests, and the sum of three devices, is measured in
  // core/crates/pa-catalog/tests/cloud_traffic.rs with the same pace.
  group('pace', () {
    late FakeDeviceSync sync;
    late CloudSyncController c;
    late StreamController<int> stream;

    /// When the rounds started, in ms.
    late List<int> rounds;

    /// When the event stream was asked for, in ms.
    late List<int> opened;

    void paced(Future<void> Function(FakeAsync async) body) =>
        fakeAsync((async) {
          rounds = [];
          opened = [];
          sync = _TimedSync(() => rounds.add(async.elapsed.inMilliseconds));
          c = CloudSyncController(
            sync: sync,
            accountId: () => 'acc-1',
            syncToken: () async => 'svc-sync',
            baseUrl: () => Uri.parse('https://api.example.org'),
            remoteWrites: () {
              opened.add(async.elapsed.inMilliseconds);
              return (stream = StreamController<int>()).stream;
            },
            elapsed: () => async.elapsed,
          );
          unawaited(c.setEnabled(true));
          async.flushMicrotasks();
          stream.add(1);
          async.elapse(const Duration(seconds: 10));
          rounds.clear();
          opened.clear();
          sync.cloudHeard.clear();
          unawaited(body(async));
          async.flushMicrotasks();
          c.dispose();
        });

    test('a film: every position goes within 1.5 s, 40 rounds a minute', () {
      paced((async) async {
        final from = async.elapsed.inMilliseconds;
        final saved = <int>[];
        for (var i = 0; i < 150; i++) {
          saved.add(async.elapsed.inMilliseconds);
          sync.changeHere();
          async.elapse(const Duration(seconds: 1));
        }
        async.elapse(const Duration(seconds: 2));
        for (final at in saved) {
          expect(rounds.firstWhere((r) => r >= at) - at, lessThan(1501));
        }
        for (var m = from; m < from + 150000; m += 1000) {
          expect(
            rounds.where((r) => r >= m && r < m + 60000).length,
            lessThanOrEqualTo(41),
          );
        }
        expect(sync.cloudHeard.toSet(), {1}, reason: 'nothing to look for');
      });
    });

    test('100 changes in a row: a few rounds', () {
      paced((async) async {
        for (var i = 0; i < 100; i++) {
          sync.changeHere();
          async.elapse(const Duration(milliseconds: 20));
        }
        async.elapse(const Duration(seconds: 10));
        expect(rounds.length, lessThanOrEqualTo(3));
      });
    });

    test('writes elsewhere in a row share rounds, the last one counts', () {
      paced((async) async {
        final from = async.elapsed.inMilliseconds;
        for (var n = 2; n <= 21; n++) {
          stream.add(n);
          async.elapse(const Duration(milliseconds: 100));
        }
        async.elapse(const Duration(seconds: 5));
        expect(rounds.first, from, reason: 'the first one at once');
        expect(rounds.length, lessThanOrEqualTo(3));
        expect(sync.cloudHeard.last, 21);
      });
    });

    test('a busy server gets no round before its time, then fewer', () {
      paced((async) async {
        sync
          ..cloudError = FolderSyncError.unavailable
          ..cloudRetryAfter = const Duration(seconds: 40);
        sync.changeHere();
        async.elapse(const Duration(seconds: 1));
        expect(rounds, hasLength(1));
        final refused = rounds.single;
        sync
          ..cloudError = null
          ..cloudRetryAfter = null;
        // Nothing gets around it: a change, a signal, the network, the app.
        for (var i = 0; i < 38; i++) {
          sync.changeHere();
          stream.add(i + 2);
          c
            ..onNetwork()
            ..onHide()
            ..onResume();
          async.elapse(const Duration(seconds: 1));
        }
        expect(rounds, hasLength(1));
        expect(opened, isEmpty, reason: 'the stream is a request too');
        async.elapse(const Duration(seconds: 3));
        expect(rounds[1] - refused, inInclusiveRange(40000, 40100));
        expect(opened.single - refused, inInclusiveRange(40000, 40100));
        rounds.clear();
        for (var i = 0; i < 60; i++) {
          sync.changeHere();
          async.elapse(const Duration(seconds: 1));
        }
        expect(rounds.length, inInclusiveRange(18, 21));
      });
    });

    test('a stream refused by a busy server holds the rounds as well', () {
      paced((async) async {
        stream.addError(
          const AccountException('rate_limited', null, Duration(seconds: 30)),
        );
        unawaited(stream.close());
        async.flushMicrotasks();
        final refused = async.elapsed.inMilliseconds;
        for (var i = 0; i < 29; i++) {
          sync.changeHere();
          c.onNetwork();
          async.elapse(const Duration(seconds: 1));
        }
        expect([...rounds, ...opened], isEmpty);
        async.elapse(const Duration(seconds: 2));
        expect(rounds.first - refused, inInclusiveRange(30000, 30100));
        expect(opened.single - refused, inInclusiveRange(30000, 30100));
      });
    });

    test('a full cloud is not asked at the pace of a lost network', () {
      for (final error in [
        FolderSyncError.full,
        FolderSyncError.denied,
        FolderSyncError.other,
      ]) {
        paced((async) async {
          sync.cloudError = error;
          unawaited(c.runNow());
          async.elapse(const Duration(hours: 1));
          // The doubling pause and the round every 5 minutes.
          expect(rounds.length, lessThanOrEqualTo(25), reason: '$error');
          // Space was made and something changed: no waiting for the pause.
          sync.cloudError = null;
          rounds.clear();
          sync.changeHere();
          async.elapse(const Duration(seconds: 13));
          expect(rounds, isNotEmpty, reason: '$error');
        });
      }
    });

    test('a change made while the app leaves goes at once', () {
      paced((async) async {
        // The server was busy a while ago: the pace is slow.
        for (var i = 0; i < 3; i++) {
          sync
            ..cloudError = FolderSyncError.unavailable
            ..cloudRetryAfter = const Duration(seconds: 1);
          unawaited(c.runNow());
          async.flushMicrotasks();
          sync
            ..cloudError = null
            ..cloudRetryAfter = null;
          async.elapse(const Duration(seconds: 2));
        }
        c.onHide();
        rounds.clear();
        final at = async.elapsed.inMilliseconds;
        sync.changeHere();
        async.elapse(const Duration(seconds: 1));
        expect(rounds, [at + 300]);
      });
    });

    test('a film that plays on in the background keeps the pace', () {
      paced((async) async {
        c.onHide();
        for (var i = 0; i < 60; i++) {
          sync.changeHere();
          async.elapse(const Duration(seconds: 1));
        }
        expect(rounds.length, lessThanOrEqualTo(44));
      });
    });

    test('with the server there a failure waits 15 s at most', () {
      paced((async) async {
        sync.cloudError = FolderSyncError.unavailable;
        unawaited(c.runNow());
        async.elapse(const Duration(minutes: 5));
        final gaps = [
          for (var i = 1; i < rounds.length; i++) rounds[i] - rounds[i - 1],
        ];
        expect(gaps.take(3), [5000, 10000, 15000]);
        expect(gaps.reduce(max), 15000);
      });
    });

    test('what waited goes as soon as the network is back', () {
      paced((async) async {
        // Without a network: the stream is lost and rounds fail.
        sync.cloudError = FolderSyncError.unavailable;
        unawaited(stream.close());
        sync.changeHere();
        async.elapse(const Duration(minutes: 13));
        final gaps = [
          for (var i = 1; i < rounds.length; i++) rounds[i] - rounds[i - 1],
        ];
        expect(gaps.reduce(max), 60000);
        // The stream opens again and brings the old number.
        sync.cloudError = null;
        rounds.clear();
        stream.add(1);
        async.elapse(const Duration(seconds: 2));
        expect(rounds, hasLength(1));

        sync.cloudError = FolderSyncError.unavailable;
        unawaited(c.runNow());
        async.elapse(const Duration(minutes: 2));
        sync.cloudError = null;
        rounds.clear();
        final now = async.elapsed.inMilliseconds;
        c.onNetwork();
        async.flushMicrotasks();
        expect(rounds, [now]);
        expect(sync.cloudHeard.last, isNull, reason: 'it looks at everything');
      });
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
        entitlements: MemoryEntitlements(),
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
          lessThan(const Duration(seconds: 2)),
        );
        // BUG-246: the round knows what it was woken for.
        expect(sync.cloudHeard.last, server.writes);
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

    test('a stream refused with 429 is not asked before its time', () async {
      server.eventsBusy = '2';
      final watch = Stopwatch()..start();
      await c.setEnabled(true);
      await _until('the stream', () => events() == 1);
      server.eventsBusy = null;
      while (watch.elapsedMilliseconds < 1700) {
        c.onNetwork();
        await _wait(100);
      }
      expect(events(), 1);
      await _until('again', () => events() == 2);
      expect(watch.elapsedMilliseconds, greaterThanOrEqualTo(2000));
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
      final first = Completer<int>();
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
      expect(await first.future, 7);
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
}

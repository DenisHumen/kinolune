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
    SyncChanged? changed,
  }) {
    onRound();
    return super.cloudSyncNow(
      baseUrl: baseUrl,
      accountId: accountId,
      serviceToken: serviceToken,
      heard: heard,
      changed: changed,
    );
  }
}

/// The event after the number [since], one write later.
SyncSignal _named(int since, Map<String, int> files) => SyncSignal(
  since + 1,
  SyncChanged(
    since: since,
    files: [
      for (final f in files.entries)
        (path: f.key, size: f.value, updatedMs: since),
    ],
  ),
);

void main() {
  test('the lines of an event', () {
    final lines = SyncEventLines();
    const named =
        'changed: {"since":4,"files":[{"path":"a","size":7,"updated_ms":9}]}';
    expect(lines.take(':'), isNull);
    expect(lines.take(named), isNull);
    final both = lines.take('data: 6')! as SyncSignal;
    expect((both.writes, both.changed!.since), (6, 4));
    expect(both.changed!.files.single, (path: 'a', size: 7, updatedMs: 9));
    // The names belong to their own event only.
    expect((lines.take('data: 7')! as SyncSignal).changed, isNull);
    lines
      ..take(named)
      ..take('');
    expect((lines.take('data: 8')! as SyncSignal).changed, isNull);
    // What cannot be read is as if it were not there.
    for (final bad in [
      '{',
      '[]',
      '{"since":4}',
      '{"since":"4","files":[]}',
      '{"since":4,"files":[{"path":"a","size":7}]}',
      '{"since":4,"files":[{"path":"a","size":-1,"updated_ms":9}]}',
      '{"since":-4,"files":[]}',
    ]) {
      lines.take('changed: $bad');
      final event = lines.take('data: 9')! as SyncSignal;
      expect((event.writes, event.changed), (9, null), reason: bad);
    }
    expect(lines.take('data: x'), isNull);
  });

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

    test('a switch that fails says so and can be repeated (BUG-416)', () async {
      sync.cloudSwitchError = SyncErrorCode.unavailable;
      await c.setEnabled(true);
      expect(c.state.enabled, isFalse);
      expect(c.notSwitched, SyncErrorCode.unavailable);
      expect(c.canRepeat, isTrue);
      expect(sync.cloudRounds, isEmpty);
      sync.cloudSwitchError = null;
      await c.repeat();
      expect(c.state.enabled, isTrue);
      expect(c.notSwitched, isNull);
      expect(c.canRepeat, isFalse);
      expect(sync.cloudRounds, hasLength(1));

      // A round that failed can be repeated; one that waits for the other
      // devices of the person or for Kinolune+ cannot.
      sync.cloudError = FolderSyncError.unavailable;
      await c.runNow();
      expect(c.canRepeat, isTrue);
      sync.cloudError = FolderSyncError.unpaired;
      await c.repeat();
      expect(c.canRepeat, isFalse);
      allowed = false;
      await c.runNow();
      expect(c.canRepeat, isFalse);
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

    test('let in by the account, a key that is late is waited for '
        '(BUG-705)', () async {
      sync
        ..accountSteps = [AccountStep.joined, AccountStep.ready]
        ..cloudError = FolderSyncError.unpaired;
      await c.setEnabled(true);
      await c.byItself();
      expect(c.keys, isTrue);
      sync.cloudRounds.clear();
      await _until('another try', () => sync.cloudRounds.isNotEmpty);
      sync.cloudError = null;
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

  // BUG-246, on a simulated clock: the pace of the rounds of one device. What
  // a round costs in requests, and the sum of three devices, is measured in
  // core/crates/pa-catalog/tests/cloud_traffic.rs with the same pace.
  group('pace', () {
    late FakeDeviceSync sync;
    late CloudSyncController c;
    late StreamController<SyncSignal> stream;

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
            events: ({peer}) {
              opened.add(async.elapsed.inMilliseconds);
              return (stream = StreamController<SyncSignal>()).stream;
            },
            elapsed: () => async.elapsed,
          );
          unawaited(c.setEnabled(true));
          async.flushMicrotasks();
          stream.add(const SyncSignal(1));
          async.elapse(const Duration(seconds: 10));
          rounds.clear();
          opened.clear();
          sync.cloudHeard.clear();
          sync.cloudChanged.clear();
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
          stream.add(SyncSignal(n));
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
          stream.add(SyncSignal(i + 2));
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

    test('a server that names the files is back at full pace sooner', () {
      for (final names in [true, false]) {
        paced((async) async {
          stream.add(names ? _named(1, {'a': 1}) : const SyncSignal(2));
          async.elapse(const Duration(seconds: 5));
          sync
            ..cloudError = FolderSyncError.unavailable
            ..cloudRetryAfter = const Duration(seconds: 20);
          sync.changeHere();
          async.elapse(const Duration(seconds: 1));
          sync
            ..cloudError = null
            ..cloudRetryAfter = null;
          async.elapse(const Duration(seconds: 20));
          int minute() {
            rounds.clear();
            for (var i = 0; i < 60; i++) {
              sync.changeHere();
              async.elapse(const Duration(seconds: 1));
            }
            return rounds.length;
          }

          expect(minute(), inInclusiveRange(18, 21), reason: 'slower first');
          async.elapse(const Duration(minutes: 1));
          expect(
            minute(),
            names ? greaterThan(38) : inInclusiveRange(18, 21),
            reason: 'names: $names',
          );
        });
      }
    });

    // SYNC-025: what a round is told of the files.
    group('the named files', () {
      Map<String, int>? sizes(int round) => switch (sync.cloudChanged[round]) {
        null => null,
        final c => {for (final f in c.files) f.path: f.size},
      };

      test('of several events go together, the last size of each', () {
        paced((async) async {
          stream.add(_named(1, {'a': 10}));
          async.elapse(const Duration(milliseconds: 100));
          expect(sync.cloudHeard.single, 2);
          expect(sizes(0), {'a': 10});
          stream
            ..add(_named(2, {'a': 20, 'b': 5}))
            ..add(_named(3, {'a': 30}));
          async.elapse(const Duration(seconds: 5));
          expect(rounds, hasLength(2));
          expect(sync.cloudHeard.last, 4);
          expect(sizes(1), {'a': 30, 'b': 5});
          expect(sync.cloudChanged.last!.since, 2);
          // Told once: an own change after it names nothing.
          sync.changeHere();
          async.elapse(const Duration(seconds: 5));
          expect((sync.cloudHeard.last, sizes(2)), (4, null));
        });
      });

      test('are dropped at a number without them', () {
        paced((async) async {
          stream.add(_named(1, {'a': 10}));
          async.elapse(const Duration(milliseconds: 100));
          stream
            ..add(_named(2, {'a': 20}))
            ..add(const SyncSignal(4));
          async.elapse(const Duration(seconds: 5));
          expect((sync.cloudHeard.last, sizes(1)), (4, null));
          // The names after it start at the new number: the core sees that
          // they follow on what it knows.
          stream.add(_named(4, {'b': 7}));
          async.elapse(const Duration(seconds: 5));
          expect(sizes(2), {'b': 7});
          expect(sync.cloudChanged.last!.since, 4);
        });
      });

      test('do not join over a gap', () {
        paced((async) async {
          stream.add(_named(1, {'a': 10}));
          async.elapse(const Duration(milliseconds: 100));
          stream
            ..add(_named(2, {'a': 20}))
            // 4 was lost on the way.
            ..add(_named(4, {'b': 5}));
          async.elapse(const Duration(seconds: 5));
          expect(sync.cloudHeard.last, 5);
          expect(sizes(1), {'b': 5});
          expect(sync.cloudChanged.last!.since, 4);
        });
      });

      test('mean nothing to a round that looks at everything', () {
        paced((async) async {
          stream.add(_named(1, {'a': 10}));
          async.elapse(const Duration(milliseconds: 100));
          stream.add(_named(2, {'a': 20}));
          unawaited(c.runNow());
          async.elapse(const Duration(seconds: 5));
          expect(sync.cloudHeard[1], isNull);
          expect(sizes(1), isNull);
          // Every five minutes, and on the return to the app.
          sync.cloudHeard.clear();
          async.elapse(const Duration(minutes: 5));
          expect(sync.cloudHeard, [null]);
          c.onHide();
          sync.cloudHeard.clear();
          c.onResume();
          async.flushMicrotasks();
          expect(sync.cloudHeard, [null]);
        });
      });

      test('of a round that failed are not used again: it looks itself', () {
        paced((async) async {
          sync.cloudError = FolderSyncError.unavailable;
          stream.add(_named(1, {'a': 10}));
          async.elapse(const Duration(seconds: 1));
          sync.cloudError = null;
          async.elapse(const Duration(seconds: 10));
          expect(sync.cloudHeard, [2, null]);
          expect(sizes(1), isNull);
        });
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
        stream.add(const SyncSignal(1));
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

  // BUG-727: nobody touches the phone after the sign-in.
  group('a request lost right after the sign-in', () {
    for (final call in ['GET v1/account', 'POST v1/devices']) {
      test('$call: the library still comes', () async {
        final server = await FakeAccountServer.start();
        addTearDown(server.close);
        server
          ..pendingPolls = 0
          ..entitlement = {'plan': 'plus', 'until_ms': 4102444800000}
          ..lost[call] = 1;
        final account = AccountController(
          backend: HttpAccountBackend(server.baseUrl),
          store: MemorySecureStore(),
          entitlements: MemoryEntitlements(plan: const ['cloud_sync']),
          deviceKeys: FakeDeviceKeys(),
          askAgain: const Duration(milliseconds: 20),
        );
        addTearDown(account.dispose);
        final sync = FakeDeviceSync.demo()..accountSteps = [AccountStep.ready];
        final c = CloudSyncController.forAccount(sync, account);
        addTearDown(c.dispose);
        await account.signIn(AccountProvider.google, (_) async => true);
        await _until('the account step', () => c.keys);
      });
    }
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
          lessThan(const Duration(seconds: 2)),
        );
        // BUG-246: the round knows what it was woken for.
        expect(sync.cloudHeard.last, server.writes);
        expect(sync.cloudChanged.last, isNull);
      }
      // SYNC-025: and which files changed, when the server says.
      final rounds = sync.cloudRounds.length;
      await server.wake(files: {'.kinolune/state/tv.jsonl': 1234});
      await _until('a round', () => sync.cloudRounds.length > rounds);
      final changed = sync.cloudChanged.last!;
      expect(changed.since, server.writes - 1);
      expect(changed.files.single, (
        path: '.kinolune/state/tv.jsonl',
        size: 1234,
        updatedMs: 1000 + server.writes,
      ));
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
      await _until('the refusal', () => server.eventsRefused == 1);
      // The server counts it before the answer is read: a network that
      // comes back in between would ask again, and rightly so.
      await _until('the refusal is read', () => !c.listening);
      server.eventsBusy = null;
      // The server has refused; the app has to read it before the network
      // changes, or it asks anew and never learns of the refusal.
      await _wait(400);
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
      expect((await first.future as SyncSignal).writes, 7);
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

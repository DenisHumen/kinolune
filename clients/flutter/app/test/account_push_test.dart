// SPDX-License-Identifier: MPL-2.0
//
// SUB-040: the push address of this device lies on the backend only while the
// account has Kinolune+ (privacy policy 5.2).
//   flutter test test/account_push_test.dart

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/notices/account_push.dart';
import 'package:kinolune/notices/in_app_notices.dart';
import 'package:kinolune/notices/notifier.dart';
import 'package:kinolune/notices/push_relay.dart';
import 'package:kinolune/services/secure_store.dart';

import 'support/fake_account_backend.dart';
import 'support/fake_device_keys.dart';

const _plus = {'plan': 'plus', 'until_ms': 4102444800000};

void main() {
  late FakeAccountServer server;
  late AccountController account;
  late _Tokens tokens;

  setUp(() async {
    server = await FakeAccountServer.start()
      ..pendingPolls = 0;
    account = AccountController(
      backend: HttpAccountBackend(server.baseUrl),
      store: MemorySecureStore(),
      entitlements: MemoryEntitlements(),
      deviceKeys: FakeDeviceKeys(),
    );
    tokens = _Tokens();
    followAccountPushes(
      account,
      tokens,
      inbox: PushInbox(_NoNotifier(), open: (_) => null),
      start: tokens.start,
    );
  });

  tearDown(() => server.close());

  Future<void> signIn() async => expect(
    await account.signIn(AccountProvider.google, (_) async => true),
    isTrue,
  );

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 400 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(done(), isTrue, reason: '${server.requests}');
  }

  test('a free account gives no address', () async {
    await signIn();
    // Android hands an address out by itself, too.
    tokens.give();
    await pumpEventQueue();
    expect(tokens.starts, 0);
    expect(server.requests, isNot(contains('POST v1/push/targets')));
  });

  test('given with Kinolune+, taken back when it ends', () async {
    await signIn();
    server.entitlement = _plus;
    await account.refresh();
    await until(() => server.pushTargets.isNotEmpty);
    expect(server.pushTargets, {'fcm phone-1'});

    server.entitlement = {'plan': 'free'};
    await account.refresh();
    await until(() => server.pushTargets.isEmpty);

    server.entitlement = _plus;
    await account.refresh();
    await until(() => server.pushTargets.isNotEmpty);
  });

  test('taken back on signing out', () async {
    server.entitlement = _plus;
    await signIn();
    await until(() => server.pushTargets.isNotEmpty);
    await account.signOut();
    expect(server.pushTargets, isEmpty);
    await pumpEventQueue();
    // Once, while the session still signed requests.
    final drops = server.requests.where((r) => r == 'DELETE v1/push/targets');
    expect(drops, hasLength(1));
  });
}

class _Tokens implements PushTokens {
  final _addresses = StreamController<PushAddress>.broadcast();
  int starts = 0;

  Future<void> start() async {
    starts++;
    give();
  }

  void give() => _addresses.add((platform: 'fcm', token: 'phone-1'));

  @override
  Stream<PushAddress> get addresses => _addresses.stream;

  @override
  Stream<Map<String, Object?>> get messages => const Stream.empty();
}

class _NoNotifier implements Notifier {
  @override
  bool post(InAppNotice notice) => false;

  @override
  Future<void> show(SystemNotice notice) async {}

  @override
  Future<void> cancel(InAppNoticeKind kind) async {}

  @override
  Future<bool> prepare(InAppNoticeKind kind) async => false;
}

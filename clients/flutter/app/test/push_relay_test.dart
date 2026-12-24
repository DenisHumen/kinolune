// SPDX-License-Identifier: MPL-2.0
//
// SUB-013: a ready download is shown here and pushed (sealed) to the
// other devices; a received push opens and shows; nothing goes without
// Kinolune+ or a family; strangers' pushes are dropped.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/notices/in_app_notices.dart';
import 'package:kinolune/notices/notifier.dart';
import 'package:kinolune/notices/push_relay.dart';
import 'package:kinolune/twitch/live_notifications.dart';

class _Shown implements Notifier {
  final shown = <SystemNotice>[];
  @override
  bool post(InAppNotice notice) => true;
  @override
  Future<void> show(SystemNotice notice) async => shown.add(notice);
  @override
  Future<void> cancel(InAppNoticeKind kind) async {}
  @override
  Future<bool> prepare(InAppNoticeKind kind) async => true;
}

String? _seal(String c) => 'sb1.t.${base64Url.encode(utf8.encode(c))}';
String? _open(String s) => s.startsWith('sb1.t.')
    ? utf8.decode(base64Url.decode(s.substring(6)))
    : null;

SystemNotice _ready() => SystemNotice(
  kind: InAppNoticeKind.download,
  target: LiveAlertInfo(
    userId: 'u1',
    login: 'pixelheron',
    displayName: 'PixelHeron',
    streamId: 'recording-7',
    startedAt: DateTime(2026),
    detectedAt: DateTime(2026),
    source: 'recording',
  ),
  title: 'Запись эфира PixelHeron готова',
  body: 'Можно смотреть',
);

void main() {
  test('a ready download is pushed sealed, and opens on the phone', () async {
    final here = _Shown();
    final sent = <(String, String?)>[];
    var plus = true;
    final relay = PushRelay(
      here,
      seal: _seal,
      send: (s, c) async => sent.add((s, c)),
      allowed: () => plus,
    );
    await relay.show(_ready());
    expect(here.shown, hasLength(1));
    expect(sent.single.$2, 'recording-7');
    expect(sent.single.$1, isNot(contains('PixelHeron')));

    final phone = _Shown();
    final inbox = PushInbox(phone, open: _open);
    expect(await inbox.receive({'k': sent.single.$1}), isTrue);
    expect(phone.shown.single.title, 'Запись эфира PixelHeron готова');
    expect(phone.shown.single.target?.login, 'pixelheron');

    // Without Kinolune+ only the local notice.
    plus = false;
    await relay.show(_ready());
    expect(sent, hasLength(1));
    // Other kinds stay local.
    plus = true;
    await relay.show(
      const SystemNotice(kind: InAppNoticeKind.remoteInput, title: 'x'),
    );
    expect(sent, hasLength(1));
  });

  test('no family: nothing is pushed; foreign pushes are dropped', () async {
    final sent = <String>[];
    final relay = PushRelay(
      _Shown(),
      seal: (_) => null,
      send: (s, _) async => sent.add(s),
      allowed: () => true,
    );
    await relay.show(_ready());
    expect(sent, isEmpty);
    final inbox = PushInbox(_Shown(), open: (_) => null);
    expect(await inbox.receive({'k': 'sb1.other'}), isFalse);
    expect(await inbox.receive({'x': 1}), isFalse);
    expect(noticeOfPush('{"v":1,"kind":"live","title":"x"}'), isNull);
  });

  test('the registrar hands addresses to the backend', () async {
    final addresses = StreamController<PushAddress>();
    final messages = StreamController<Map<String, Object?>>();
    final registered = <PushAddress>[];
    final reg = PushRegistrar(
      _Tokens(addresses.stream, messages.stream),
      inbox: PushInbox(_Shown(), open: _open),
      register: (a) async => registered.add(a),
    )..start();
    addresses.add((platform: 'unifiedpush', token: 'https://up.example/x'));
    await Future<void>.delayed(Duration.zero);
    expect(registered.single.platform, 'unifiedpush');
    expect(reg.known, registered);
    await reg.stop();
  });

  test('every account registers its push address (BUG-267)', () {
    final account = _Account();
    var starts = 0;
    final watch = PushAccountWatch(
      account,
      accountId: () => account.id,
      deviceId: () => account.device,
      start: () => starts++,
    )..check();
    expect(starts, 0);
    // Signed in; the backend does not know the device yet.
    account.set('a', null);
    expect(starts, 0);
    account.set('a', 'dev-1');
    expect(starts, 1);
    account.set('a', 'dev-1');
    watch.check();
    expect(starts, 1);
    // Out, and in to another account on the same phone.
    account.set(null, null);
    account.set('b', null);
    expect(starts, 1);
    account.set('b', 'dev-2');
    expect(starts, 2);
    // And back in to the same one.
    account.set(null, null);
    account.set('b', 'dev-2');
    expect(starts, 3);
  });
}

class _Account extends ChangeNotifier {
  String? id;
  String? device;

  void set(String? account, String? deviceId) {
    id = account;
    device = deviceId;
    notifyListeners();
  }
}

class _Tokens implements PushTokens {
  _Tokens(this.addresses, this.messages);
  @override
  final Stream<PushAddress> addresses;
  @override
  final Stream<Map<String, Object?>> messages;
}

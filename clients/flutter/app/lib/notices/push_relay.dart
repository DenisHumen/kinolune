// SPDX-License-Identifier: MPL-2.0
//
// SUB-013 (Kinolune+): push notifications between the devices of one
// account. A system notice that matters away from the app (a download or a
// recording is ready) is also sealed with the family key and pushed through
// our backend to the account's other devices, so it reaches a phone whose
// app is closed. The backend sees only the sealed text. A received push is
// opened here and shown as a local system notification.
//
// The platform part (the APNs/FCM/UnifiedPush token and the messages it
// delivers) comes through [PushTokens]; [PushRegistrar] gives the token to
// the backend.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show Listenable, debugPrint;

import '../twitch/live_notifications.dart' show LiveAlertInfo;
import 'in_app_notices.dart';
import 'notifier.dart';

/// Kinds of system notices that go to the other devices too.
const pushedKinds = {InAppNoticeKind.download};

/// The content of one push, before sealing.
Map<String, Object?> pushContent(SystemNotice n) => {
  'v': 1,
  'kind': n.kind.name,
  'title': n.title,
  'body': ?n.body,
  if (n.target case final t?)
    'target': {
      'userId': t.userId,
      'login': t.login,
      'displayName': t.displayName,
      'streamId': t.streamId,
      'source': t.source,
    },
};

/// The notice a push carried; null when it is not one of ours.
SystemNotice? noticeOfPush(String content, {DateTime? now}) {
  final Object? j;
  try {
    j = jsonDecode(content);
  } catch (_) {
    return null;
  }
  if (j is! Map<String, Object?> || j['v'] != 1) return null;
  final Map<String, Object?> m = j;
  final kind = InAppNoticeKind.values
      .where((k) => k.name == m['kind'])
      .firstOrNull;
  final title = m['title'];
  if (kind == null || !pushedKinds.contains(kind) || title is! String) {
    return null;
  }
  final at = now ?? DateTime.now();
  final t = m['target'];
  final target = t is Map<String, Object?>
      ? LiveAlertInfo(
          userId: '${t['userId'] ?? ''}',
          login: '${t['login'] ?? ''}',
          displayName: '${t['displayName'] ?? ''}',
          streamId: 'push-${t['streamId'] ?? ''}',
          startedAt: at,
          detectedAt: at,
          source: 'push',
        )
      : LiveAlertInfo(
          userId: '',
          login: '',
          displayName: '',
          streamId: 'push-${title.hashCode}',
          startedAt: at,
          detectedAt: at,
          source: 'push',
        );
  return SystemNotice(
    kind: kind,
    target: target,
    title: title,
    body: m['body'] as String?,
  );
}

/// [inner] plus the push to the other devices for [pushedKinds].
class PushRelay implements Notifier {
  PushRelay(
    this.inner, {
    required this.seal,
    required this.send,
    required this.allowed,
  });

  final Notifier inner;

  /// Seals with the family key (null: no family, no push).
  final String? Function(String content) seal;

  /// Sends a sealed push (`POST v1/push/send`).
  final Future<void> Function(String sealed, String? collapse) send;

  /// Kinolune+ with push, signed in, now.
  final bool Function() allowed;

  @override
  bool post(InAppNotice notice) => inner.post(notice);

  @override
  Future<void> show(SystemNotice notice) async {
    await inner.show(notice);
    if (!pushedKinds.contains(notice.kind) || !allowed()) return;
    final sealed = seal(jsonEncode(pushContent(notice)));
    if (sealed == null) return;
    try {
      await send(sealed, notice.target?.streamId);
    } catch (_) {
      // A push that did not go is not worth an error: the notice was
      // shown here, and the other devices see the result when they open.
    }
  }

  @override
  Future<void> cancel(InAppNoticeKind kind) => inner.cancel(kind);

  @override
  Future<bool> prepare(InAppNoticeKind kind) => inner.prepare(kind);
}

/// Opens received pushes and shows them here.
class PushInbox {
  PushInbox(this.notifier, {required this.open});

  final Notifier notifier;

  /// Opens a sealed push (null: not this family's).
  final String? Function(String sealed) open;

  /// [data] of a push (`k`: the sealed content); whether it was shown.
  Future<bool> receive(Map<String, Object?> data) async {
    final k = data['k'];
    if (k is! String) return false;
    final content = open(k);
    if (content == null) return false;
    final notice = noticeOfPush(content);
    if (notice == null) return false;
    await notifier.show(notice);
    return true;
  }
}

/// A push address of this device: the platform and its token or endpoint.
typedef PushAddress = ({String platform, String token});

/// The platform's push channel: the device's address and the data of
/// incoming pushes. [NoPushTokens] where the build has none.
abstract interface class PushTokens {
  Stream<PushAddress> get addresses;
  Stream<Map<String, Object?>> get messages;
}

class NoPushTokens implements PushTokens {
  const NoPushTokens();
  @override
  Stream<PushAddress> get addresses => const Stream.empty();
  @override
  Stream<Map<String, Object?>> get messages => const Stream.empty();
}

/// Starts the push channels once for every sign-in (BUG-267): the address
/// belongs to an account and its device, so the next account registers it
/// anew. Without an account nothing starts (BUG-155: iOS would ask for the
/// permission over the first-run steps), nor before the backend knows the
/// device: it signs the registration.
class PushAccountWatch {
  PushAccountWatch(
    this.account, {
    required this.accountId,
    required this.deviceId,
    required this.start,
    this.stop,
  }) {
    account.addListener(check);
  }

  /// Tells that [accountId] or [deviceId] may have changed.
  final Listenable account;
  final String? Function() accountId;
  final String? Function() deviceId;
  final void Function() start;

  /// [accountId] became null after a [start]: signed out, or Kinolune+ with
  /// pushes ended and the backend must not keep the address (SUB-040).
  final void Function()? stop;
  (String, String)? _started;

  void check() {
    final a = accountId();
    if (a == null) {
      final was = _started;
      _started = null;
      if (was != null) stop?.call();
      return;
    }
    final d = deviceId();
    if (d == null || (a, d) == _started) return;
    _started = (a, d);
    start();
  }
}

/// Gives every new address of [tokens] to the backend and every incoming
/// push to [inbox].
class PushRegistrar {
  PushRegistrar(this.tokens, {required this.inbox, required this.register});

  final PushTokens tokens;
  final PushInbox inbox;
  final Future<void> Function(PushAddress address) register;
  final _subs = <StreamSubscription<Object?>>[];

  /// The addresses given out so far: signing out takes them back.
  Iterable<PushAddress> get known => _known;
  final _known = <PushAddress>{};

  /// Asks the backend to forget the addresses given out. One it refuses does
  /// not keep the others there.
  Future<void> takeBack(Future<void> Function(PushAddress address) drop) async {
    for (final a in [..._known]) {
      try {
        await drop(a);
      } catch (e) {
        debugPrint('Push address not taken back: $e');
      }
    }
  }

  void start() {
    _subs
      ..add(
        tokens.addresses.listen((a) {
          _known.add(a);
          unawaited(register(a).catchError((Object _) {}));
        }),
      )
      ..add(tokens.messages.listen((d) => unawaited(inbox.receive(d))));
  }

  Future<void> stop() async {
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
  }
}

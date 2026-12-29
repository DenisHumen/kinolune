// SPDX-License-Identifier: MPL-2.0
//
// SUB-042: the photo of the account against a fake backend on loopback: the
// wire, a backend without photos, late answers, sign-out and another account.
//   flutter test test/account_avatar_test.dart

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/services/secure_store.dart';

import 'support/fake_account_backend.dart';

/// Holds single answers of the real client back.
class _Slow extends HttpAccountBackend {
  _Slow(super.baseUrl);

  Completer<void>? account_;
  Completer<void>? avatar_;
  Completer<void>? set_;

  @override
  Future<CloudAccount> account(String token) async {
    final gate = account_;
    final a = await super.account(token);
    await gate?.future;
    return a;
  }

  @override
  Future<Uint8List?> avatar(String token, String key) async {
    final gate = avatar_;
    final a = await super.avatar(token, key);
    await gate?.future;
    return a;
  }

  @override
  Future<String> setAvatar(String token, Uint8List png) async {
    final gate = set_;
    final key = await super.setAvatar(token, png);
    await gate?.future;
    return key;
  }
}

void main() {
  late FakeAccountServer server;
  late MemorySecureStore store;
  late _Slow backend;
  late AccountController c;

  const jpeg = [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3];
  final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 9]);

  AccountController controller() => AccountController(
    backend: backend,
    store: store,
    entitlements: MemoryEntitlements(),
    avatarFollowUp: const [
      Duration(milliseconds: 60),
      Duration(milliseconds: 60),
    ],
  );

  Future<bool> signIn([AccountProvider p = AccountProvider.google]) =>
      c.signIn(p, (_) async => true);

  /// Waits until [ok]; the photo comes on its own, nobody holds its future.
  Future<void> until(bool Function() ok) async {
    for (var i = 0; i < 200 && !ok(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(ok(), isTrue);
  }

  Future<void> quiet() =>
      Future<void>.delayed(const Duration(milliseconds: 200));

  int count(String request) =>
      server.requests.where((r) => r.startsWith(request)).length;

  setUp(() async {
    server = await FakeAccountServer.start();
    server
      ..avatars = true
      ..pendingPolls = 0;
    store = MemorySecureStore();
    backend = _Slow(server.baseUrl);
    c = controller();
  });

  tearDown(() async {
    c.dispose();
    await server.close();
  });

  test('absent, null and a key are three different answers', () {
    CloudAccount of(Map<String, Object?> j) =>
        CloudAccount.fromWire({'account_id': 'a', ...j});
    expect(of({}).avatars, isFalse);
    expect(of({'avatar': null}).avatars, isTrue);
    expect(of({'avatar': null}).avatarKey, isNull);
    final key = 'k' * 43;
    expect(
      of({
        'avatar': {'key': key, 'more': 1},
      }).avatarKey,
      key,
    );
    for (final odd in <Object?>[
      {'key': 'short'},
      {'key': 'k' * 65},
      {'key': '../${'k' * 40}'},
      {'key': '${'k' * 42}\n'},
      {'key': 7},
      'text',
      const <Object?>[],
    ]) {
      final a = of({'avatar': odd});
      expect((a.avatars, a.avatarKey), (true, null), reason: '$odd');
    }
    // Nothing of it is saved.
    expect(
      jsonEncode(
        of({
          'avatar': {'key': key},
        }).toJson(),
      ),
      allOf(isNot(contains('avatar')), isNot(contains(key))),
    );
  });

  test('the photo comes with the sign-in and is not written down', () async {
    server.putAvatar(jpeg);
    await signIn();
    await until(() => c.avatar.bytes != null);
    expect(c.avatar.bytes, jpeg);
    expect(c.avatar.supported, isTrue);
    expect(
      await store.read(AccountController.sessionKey),
      isNot(contains(server.avatarKey)),
    );
    // The same key is not downloaded again.
    await c.refresh();
    await quiet();
    expect(count('GET v1/account/avatar/'), 1);

    // After a restart it is asked for anew, with the session.
    c.dispose();
    c = controller();
    await c.restore();
    await until(() => c.avatar.bytes != null);
    expect(count('GET v1/account/avatar/'), 2);
  });

  test('an old backend: no photo, no question about it, no error', () async {
    server.avatars = false;
    await signIn();
    await quiet();
    expect(c.avatar.supported, isFalse);
    expect(c.avatar.exists, isFalse);
    expect(c.error, isNull);
    expect(count('GET v1/account/avatar'), 0);
    expect(count('GET v1/account'), 1);
  });

  test('without a connection there is no photo and nothing to press', () async {
    server.putAvatar(jpeg);
    await signIn();
    await until(() => c.avatar.bytes != null);
    c.dispose();
    await server.close();
    c = controller();
    await c.restore();
    expect(c.phase, AccountPhase.signedIn);
    expect(c.offline, isTrue);
    expect(c.avatar.supported, isFalse);
    expect(c.avatar.bytes, isNull);
  });

  test('a new photo is sent as an image and downloaded by its key', () async {
    server.putAvatar(jpeg);
    await signIn();
    await until(() => c.avatar.bytes != null);
    var told = 0;
    c.avatar.addListener(() => told++);
    final sending = c.avatar.set(png);
    expect(c.avatar.saving, isTrue);
    // The rest of the page is not busy with it.
    expect(c.busy, isFalse);
    // One at a time.
    expect(await c.avatar.set(png), isFalse);
    expect(await sending, isTrue);
    expect(c.avatar.saving, isFalse);
    expect(server.avatarSent, png);
    expect(server.avatarSentType, 'image/png');
    // At once what was sent, then what the backend made of it.
    await until(() => c.avatar.bytes!.length == 4);
    expect(c.avatar.bytes, server.avatar);
    expect(told, greaterThan(1));
    expect(count('PUT v1/account/avatar'), 1);
  });

  test('removed: gone here and there', () async {
    server.putAvatar(jpeg);
    await signIn();
    await until(() => c.avatar.bytes != null);
    expect(await c.avatar.remove(), isTrue);
    expect((c.avatar.exists, c.avatar.bytes), (false, null));
    expect(server.avatar, isNull);
    await c.refresh();
    expect(c.avatar.supported, isTrue);
    expect(c.avatar.exists, isFalse);
  });

  test(
    'a refused photo leaves the old one, says why, does not retry',
    () async {
      server.putAvatar(jpeg);
      await signIn();
      await until(() => c.avatar.bytes != null);
      for (final (status, code, named) in [
        (403, 'account_banned', 'account_banned'),
        (429, 'rate_limited', 'rate_limited'),
        (503, 'avatar_busy', 'not_configured'),
        (413, 'body_too_large', 'server'),
        (422, 'image_invalid', 'server'),
        (404, 'not_found', 'server'),
        (405, 'method_not_allowed', 'server'),
      ]) {
        final before = count('PUT');
        server.avatarErrors.add((status, code));
        await expectLater(
          c.avatar.set(png),
          throwsA(isA<AccountException>().having((e) => e.code, 'code', named)),
        );
        expect(c.avatar.bytes, jpeg);
        expect(c.avatar.saving, isFalse);
        expect(count('PUT'), before + 1);
      }
      expect(c.phase, AccountPhase.signedIn);
    },
  );

  test('an ended session signs out, the photo goes with it', () async {
    server.putAvatar(jpeg);
    await signIn();
    await until(() => c.avatar.bytes != null);
    server.tokens.clear();
    await expectLater(
      c.avatar.set(png),
      throwsA(
        isA<AccountException>().having((e) => e.code, 'code', 'unauthorized'),
      ),
    );
    expect(c.phase, AccountPhase.signedOut);
    expect(c.error, 'unauthorized');
    expect((c.avatar.supported, c.avatar.saving), (false, false));
    expect(c.avatar.bytes, isNull);
  });

  test('sign-out and deletion drop the photo', () async {
    server.putAvatar(jpeg);
    await signIn();
    await until(() => c.avatar.bytes != null);
    await c.signOut();
    expect((c.avatar.supported, c.avatar.bytes), (false, null));

    server.pendingPolls = 0;
    await signIn();
    await until(() => c.avatar.bytes != null);
    expect(await c.deleteAccount(), isTrue);
    expect((c.avatar.supported, c.avatar.bytes), (false, null));
  });

  test('a late photo of one account is never shown to the next', () async {
    server.putAvatar(jpeg);
    final gate = backend.avatar_ = Completer<void>();
    await signIn();
    await until(() => count('GET v1/account/avatar/') == 1);
    await c.signOut();
    // The next one has no photo.
    backend.avatar_ = null;
    server.putAvatar(null);
    await signIn(AccountProvider.apple);
    gate.complete();
    await quiet();
    expect(c.phase, AccountPhase.signedIn);
    expect((c.avatar.exists, c.avatar.bytes), (false, null));
  });

  test('an upload that ends after the sign-out changes nothing', () async {
    await signIn(AccountProvider.apple);
    final gate = backend.set_ = Completer<void>();
    final sending = c.avatar.set(png);
    await until(() => server.avatarSent != null);
    await c.signOut();
    expect(c.avatar.saving, isFalse);
    gate.complete();
    expect(await sending, isFalse);
    expect((c.avatar.exists, c.avatar.bytes), (false, null));
  });

  test('a refresh asked before a change does not undo it', () async {
    server.putAvatar(jpeg);
    await signIn();
    await until(() => c.avatar.bytes != null);
    // Asked before the removal, answered after it.
    var gate = backend.account_ = Completer<void>();
    var refresh = c.refresh();
    await until(() => count('GET v1/account') - count('GET v1/account/') == 2);
    await quiet();
    await c.avatar.remove();
    gate.complete();
    await refresh;
    expect((c.avatar.exists, c.avatar.bytes), (false, null));

    // Asked during an upload, answered after it.
    server.putAvatar(jpeg);
    backend.account_ = null;
    await c.refresh();
    await until(() => c.avatar.bytes?.length == jpeg.length);
    gate = backend.account_ = Completer<void>();
    final slow = backend.set_ = Completer<void>();
    refresh = c.refresh();
    await quiet();
    final sending = c.avatar.set(png);
    await quiet();
    slow.complete();
    await sending;
    gate.complete();
    await refresh;
    await until(() => c.avatar.bytes?.length == 4);
    expect(c.avatar.bytes, server.avatar);
  });

  test('changed elsewhere: one question, one more try, no loop', () async {
    server.putAvatar(jpeg);
    final gate = backend.account_ = Completer<void>();
    final signing = signIn();
    await until(() => count('GET v1/account') == 1);
    await quiet();
    // Another device changes the photo between the two requests.
    server.putAvatar([...jpeg, 7]);
    backend.account_ = null;
    gate.complete();
    await signing;
    await until(() => c.avatar.bytes?.length == jpeg.length + 1);
    expect(count('GET v1/account/avatar/'), 2);

    // A photo that is never there.
    c.dispose();
    server.requests.clear();
    server.avatarErrors.addAll([
      for (var i = 0; i < 9; i++) (404, 'not_found'),
    ]);
    c = controller();
    await c.restore();
    await quiet();
    expect(count('GET v1/account/avatar/'), 2);
    expect(c.avatar.bytes, isNull);
    expect(c.error, isNull);
    // The next refresh may try again.
    server.avatarErrors.clear();
    await c.refresh();
    await until(() => c.avatar.bytes != null);
  });

  test('not a JPEG, or too much of it, is not shown', () async {
    for (final bad in [
      [0x3C, 0x73, 0x76, 0x67],
      <int>[],
      [0xFF, 0xD8, 0xFF, ...List.filled(HttpAccountBackend.maxAvatarBytes, 0)],
    ]) {
      server.putAvatar(bad);
      await expectLater(() async {
        final s = FakeAccountServer.token;
        server.tokens.add(s);
        await backend.avatar(s, server.avatarKey);
      }(), throwsA(isA<AccountException>()));
    }
    // As large as it may be.
    server.putAvatar([
      0xFF, 0xD8, 0xFF, //
      ...List.filled(HttpAccountBackend.maxAvatarBytes - 3, 0),
    ]);
    expect(
      await backend.avatar(FakeAccountServer.token, server.avatarKey),
      hasLength(HttpAccountBackend.maxAvatarBytes),
    );
    // An odd key does not reach the network.
    final before = server.requests.length;
    expect(await backend.avatar(FakeAccountServer.token, '../export'), isNull);
    expect(server.requests, hasLength(before));
  });

  test('after a Google sign-in its photo is asked for again', () async {
    await signIn();
    expect(c.avatar.exists, isFalse);
    server.putAvatar(jpeg);
    await until(() => c.avatar.bytes != null);
    expect(count('GET v1/entitlement'), 1);
    expect(c.busy, isFalse);

    // Slower than the first question: the second one finds it.
    await c.signOut();
    server
      ..putAvatar(null)
      ..requests.clear();
    await signIn();
    final gate = backend.account_ = Completer<void>();
    await until(() => count('GET v1/account') == 2);
    await quiet();
    server.putAvatar(jpeg);
    backend.account_ = null;
    gate.complete();
    await until(() => c.avatar.bytes != null);
    // It is there: no more questions.
    await quiet();
    expect(count('GET v1/account') - count('GET v1/account/'), 3);

    // Still none: two questions and no more.
    await c.signOut();
    server
      ..putAvatar(null)
      ..requests.clear();
    await signIn();
    await quiet();
    await quiet();
    expect(count('GET v1/account'), 3);

    // Not at the start of the app, not with Apple.
    server.requests.clear();
    c.dispose();
    c = controller();
    await c.restore();
    await quiet();
    expect(count('GET v1/account'), 1);
    await c.signOut();
    server.requests.clear();
    await signIn(AccountProvider.apple);
    await quiet();
    expect(count('GET v1/account'), 1);
  });

  test('no further question is asked after a sign-out or a choice', () async {
    await signIn();
    await c.signOut();
    server.requests.clear();
    await quiet();
    expect(server.requests, isEmpty);

    await signIn();
    await c.avatar.set(png);
    await quiet();
    await c.avatar.remove();
    await quiet();
    expect(count('GET v1/account') - count('GET v1/account/'), 1);
  });
}

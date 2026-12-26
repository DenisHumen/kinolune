// SPDX-License-Identifier: MPL-2.0
//
// SUB-040 live: everything a stranger can do with the account, by the app's
// own client against a running backend with a fake sign-in (the stand of the
// backend repository). The person in the browser is played over HTTP.
//
// Not part of the test suite (the file name does not end in `_test`):
//   PA_SIGNIN_BACKEND=http://127.0.0.1:8660 \
//   PA_SIGNIN_CONTAINER=<the container of the API, stopped and started> \
//   PA_SIGNIN_ADMIN="docker exec … kinolune-cloud admin" \
//   flutter test test/live/sign_in_live.dart
@Timeout(Duration(minutes: 10))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/account/device_keys.dart';
import 'package:kinolune/account/sign_in_ways.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:pa_core/pa_core.dart';

import '../support/file_keystore.dart';
import '../support/native_library.dart';

final _base = Uri.parse(Platform.environment['PA_SIGNIN_BACKEND']!);

/// The person in the browser.
class _Browser {
  final _http = HttpClient();

  Future<(int, String, String?)> _ask(
    String method,
    Uri url, [
    String? form,
  ]) async {
    final r = await _http.openUrl(method, url);
    r.followRedirects = false;
    if (form != null) {
      r.headers.set('content-type', 'application/x-www-form-urlencoded');
      r.write(form);
    }
    final a = await r.close();
    return (
      a.statusCode,
      await utf8.decodeStream(a),
      a.headers.value('location'),
    );
  }

  /// Types [code] on the page; the answer's status and where it leads.
  Future<(int, String?)> enter(Uri page, String code) async {
    final (status, _, to) = await _ask(
      'POST',
      page,
      'code=${Uri.encodeQueryComponent(code)}',
    );
    return (status, to);
  }

  Future<int> finish(String fake, {String? login}) async {
    final state = Uri.parse(fake).queryParameters['state']!;
    final (status, _, _) = await _ask(
      'GET',
      _base.replace(
        path: '/v1/auth/google/browser/callback',
        queryParameters: {
          'state': state,
          if (login == null)
            'error': 'access_denied'
          else
            'code': 'fake:$login',
        },
      ),
    );
    return status;
  }
}

void main() {
  late Directory dir;
  final login = 'live${DateTime.now().millisecondsSinceEpoch}';
  final browser = _Browser();

  AccountController device(SecureStore store) => AccountController(
    backend: HttpAccountBackend(_base),
    store: store,
    entitlements: const CoreEntitlements(),
    deviceKeys: const CoreDeviceKeys(),
    platform: Platform.operatingSystem,
  );

  Future<bool> signIn(
    AccountController c,
    Future<void> Function(Uri page, String code) person,
  ) => c.signIn(AccountProvider.google, (url) async {
    unawaited(person(url, c.pendingCode!));
    return true;
  });

  Future<void> approve(Uri page, String code) async {
    final (status, to) = await browser.enter(page, code);
    expect(status, 303);
    expect(await browser.finish(to!, login: login), 200);
  }

  Future<void> docker(List<String> args) async {
    final r = await Process.run('docker', args);
    expect(r.exitCode, 0, reason: '${r.stderr}');
  }

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('pa-signin-live');
    await RustLib.init(externalLibrary: openBuiltCoreLibrary());
    await openFileKeystore(dir);
  });

  test('the ways to sign in come from the backend', () async {
    final c = device(MemorySecureStore());
    await c.loadSignInWays();
    // The stand fakes both.
    expect(c.signInWays.every((w) => w.ready), isTrue);
    expect(c.signInWays, hasLength(2));
    expect(c.signInWays.first, isA<SignInWay>());
  });

  test('first sign-in, a wrong code, a second device, export', () async {
    final store = MemorySecureStore();
    final c = device(store);
    final done = await signIn(c, (page, code) async {
      expect((await browser.enter(page, 'BCDF-BCDF')).$1, 400);
      await approve(page, code);
    });
    expect(done, isTrue, reason: '${c.error}');
    expect(c.account!.email, '$login@example.invalid');
    expect(c.deviceId, isNotNull);
    expect(c.deviceError, isNull);
    expect(c.allowedFeatures, isEmpty);

    // The app is started again.
    final again = device(store);
    await again.restore();
    expect(again.phase, AccountPhase.signedIn);
    expect(again.offline, isFalse);

    final second = device(MemorySecureStore());
    expect(await signIn(second, approve), isTrue);
    expect(second.account!.id, c.account!.id);

    final export = utf8.decode((await c.exportData())!);
    expect(export, contains('$login@example.invalid'));

    await second.signOut();
    expect(second.phase, AccountPhase.signedOut);
    await c.refresh();
    expect(c.phase, AccountPhase.signedIn);
  });

  test(
    'refused at the provider, cancelled here, too many wrong codes',
    () async {
      final c = device(MemorySecureStore());
      expect(
        await signIn(c, (page, code) async {
          final (_, to) = await browser.enter(page, code);
          await browser.finish(to!);
        }),
        isFalse,
      );
      expect(c.error, 'denied');

      expect(await signIn(c, (_, _) async => c.cancelSignIn()), isFalse);
      expect(c.error, isNull);
      expect(c.phase, AccountPhase.signedOut);

      expect(
        await signIn(c, (page, code) async {
          for (var i = 0; i < 20; i++) {
            final (status, _) = await browser.enter(page, 'BCDF-BCDF');
            if (status == 403) return;
          }
          fail('the page takes any number of wrong codes');
        }),
        isFalse,
      );
      expect(c.error, 'denied');
    },
  );

  test('the server goes away while the person is in the browser', () async {
    final api = Platform.environment['PA_SIGNIN_CONTAINER'];
    if (api == null) return markTestSkipped('PA_SIGNIN_CONTAINER is not set');
    final store = MemorySecureStore();
    final c = device(store);
    var lost = false;
    c.addListener(() => lost |= c.reconnecting);
    final done = await signIn(c, (page, code) async {
      await docker(['stop', api]);
      while (!c.reconnecting) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      await docker(['start', api]);
      for (var i = 0; i < 60; i++) {
        try {
          await browser._ask('GET', _base.resolve('/readyz'));
          break;
        } on IOException {
          await Future<void>.delayed(const Duration(milliseconds: 500));
        }
      }
      await approve(page, code);
    });
    expect(done, isTrue, reason: '${c.error}');
    expect(lost, isTrue);

    // Down for good: nothing local depends on it, and nobody is signed out.
    await docker(['stop', api]);
    final offline = device(store);
    await offline.restore();
    expect(offline.phase, AccountPhase.signedIn);
    expect(offline.offline, isTrue);
    expect(await offline.deleteAccount(), isFalse);
    expect(offline.phase, AccountPhase.signedIn);
    final stranger = device(MemorySecureStore());
    expect(await signIn(stranger, approve), isFalse);
    expect(stranger.error, 'network');
    await docker(['start', api]);
    await Future<void>.delayed(const Duration(seconds: 5));
  });

  test('a ban says why, deleting the account signs the others out', () async {
    final store = MemorySecureStore();
    final c = device(store);
    expect(await signIn(c, approve), isTrue, reason: '${c.error}');
    final other = device(MemorySecureStore());
    expect(await signIn(other, approve), isTrue);
    final id = c.account!.id;
    final admin = Platform.environment['PA_SIGNIN_ADMIN']?.split(' ');
    if (admin != null) {
      Future<void> run(List<String> args) async {
        final r = await Process.run(admin.first, [...admin.skip(1), ...args]);
        expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
      }

      await run(['ban', id, '--reason', 'test']);
      // The ban ended every session: signing in again shows it.
      await c.refresh();
      if (c.phase == AccountPhase.signedOut) {
        expect(await signIn(c, approve), isTrue);
      }
      expect(c.account!.ban!.reason, 'test');
      expect(c.allowedFeatures, isEmpty);
      await run(['unban', id]);
      await c.refresh();
      expect(c.account!.ban, isNull);
      if (other.phase == AccountPhase.signedIn) await other.refresh();
      if (other.phase == AccountPhase.signedOut) {
        expect(await signIn(other, approve), isTrue);
      }
    }
    expect(await c.deleteAccount(), isTrue);
    expect(c.phase, AccountPhase.signedOut);
    await other.refresh();
    expect(other.phase, AccountPhase.signedOut);
    expect(other.error, 'unauthorized');
    // The same person comes back as somebody new.
    expect(await signIn(c, approve), isTrue);
    expect(c.account!.id, isNot(id));
    expect(await c.deleteAccount(), isTrue);
  });
}

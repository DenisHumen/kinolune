// SPDX-License-Identifier: MPL-2.0
//
// SUB-052: on a computer the browser brings the answer of Google back to a
// port of it, nobody copies a code.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/account/sign_in_port.dart';
import 'package:kinolune/services/secure_store.dart';

import 'support/fake_account_backend.dart';

void main() {
  late FakeAccountServer server;
  late List<Uri> browser;
  late List<(int, String)> pages;

  setUp(() async {
    HttpOverrides.global = null;
    server = await FakeAccountServer.start();
    server.appReturn = true;
    browser = [];
    pages = [];
  });
  tearDown(() => server.close());

  Future<(int, String)> get(int port, String path, {String? host}) async {
    final client = HttpClient();
    try {
      final request = await client.get('127.0.0.1', port, path);
      if (host != null) request.headers.host = host;
      final res = await request.close();
      return (res.statusCode, await utf8.decodeStream(res));
    } finally {
      client.close(force: true);
    }
  }

  var forward = 0;
  setUp(() => forward = 0);

  AccountController make({OpenSignInPort? open}) => AccountController(
    comeForward: () => forward++,
    backend: HttpAccountBackend(server.baseUrl),
    store: MemorySecureStore(),
    entitlements: MemoryEntitlements(),
    openPort: open ?? SignInPort.open,
  );

  /// A person whose browser ends at [path].
  Future<bool> Function(Uri) person(String path) => (url) async {
    browser.add(url);
    pages.add(await get(server.returnPort!, path));
    return true;
  };

  test('the browser brings the answer: no code', () async {
    final c = make();
    var codes = 0;
    c.addListener(() {
      if (c.pendingCode != null) codes++;
    });
    final done = await c.signIn(
      AccountProvider.google,
      person('/?ticket=ticket-1'),
      language: 'ru',
    );
    expect(done, isTrue);
    expect(c.phase, AccountPhase.signedIn);
    expect(codes, 0);
    expect(forward, 1, reason: 'over the browser, once');
    expect(browser.single.queryParameters['hl'], 'ru');
    final (status, page) = pages.single;
    expect(status, 200);
    expect(page, contains('Вы вошли'));
    expect(page, isNot(contains('ticket-1')));
    // The port is closed after it.
    await expectLater(
      get(server.returnPort!, '/?ticket=ticket-1'),
      throwsA(isA<SocketException>()),
    );
  });

  test('a no in the browser is no error', () async {
    final c = make();
    expect(
      await c.signIn(AccountProvider.google, person('/?error=denied')),
      isFalse,
    );
    expect(c.phase, AccountPhase.signedOut);
    expect(c.error, isNull);
    expect(pages.single.$2, isNot(contains('You are signed in')));
  });

  test('anything else at the port is not the answer', () async {
    final port = (await SignInPort.open())!;
    addTearDown(port.close);
    var came = false;
    port.link.then((_) => came = true).ignore();
    expect((await get(port.port, '/favicon.ico')).$1, 404);
    expect((await get(port.port, '/')).$1, 404);
    expect((await get(port.port, '/x?ticket=1')).$1, 404);
    expect((await get(port.port, '/?ticket=1', host: 'evil.example')).$1, 404);
    await pumpEventQueue();
    expect(came, isFalse);
    expect((await get(port.port, '/?ticket=1')).$1, 200);
    expect((await port.link).queryParameters['ticket'], '1');
  });

  test('cancelled while the browser is open', () async {
    final c = make();
    final result = c.signIn(AccountProvider.google, (url) async => true);
    while (c.phase != AccountPhase.waitingForBrowser) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(c.pendingAnywhere, isFalse);
    c.cancelSignIn();
    expect(await result, isFalse);
    expect(c.phase, AccountPhase.signedOut);
  });

  test('a television, or no browser here: the page with the code', () async {
    final tv = make();
    expect(
      await tv.signIn(
        AccountProvider.google,
        (url) async => true,
        browserHere: false,
      ),
      isTrue,
    );
    expect(server.challenge, isNull);
    expect(server.returnPort, isNull);

    final c = make();
    final codes = <String?>{};
    c.addListener(() => codes.add(c.pendingCode));
    final opened = <Uri>[];
    expect(
      await c.signIn(AccountProvider.google, (url) async {
        opened.add(url);
        return false;
      }),
      isTrue,
    );
    expect(opened, hasLength(2));
    expect(server.challenge, isNull, reason: 'the second page has a code');
    expect(codes, contains(server.userCode));
  });

  test('no port, an older backend, or Apple: the page with the code', () async {
    Future<void> signsIn(AccountController c, AccountProvider way) async {
      browser.clear();
      expect(
        await c.signIn(way, (url) async {
          browser.add(url);
          return true;
        }),
        isTrue,
      );
      expect(browser, hasLength(1));
      expect(server.challenge, isNull);
    }

    await signsIn(
      make(open: ({language}) async => null),
      AccountProvider.google,
    );
    await signsIn(make(), AccountProvider.apple);
    server.appReturn = false;
    await signsIn(make(), AccountProvider.google);
  });
}

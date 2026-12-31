// SPDX-License-Identifier: MPL-2.0
//
// SUB-050: on an iPhone and a Mac the window of the system brings the answer
// of Google back, nobody copies a code.

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/account/apple_sheet.dart';
import 'package:kinolune/account/sign_in_window.dart';
import 'package:kinolune/services/secure_store.dart';

import 'support/fake_account_backend.dart';

void main() {
  group('the controller', () {
    late FakeAccountServer server;
    late List<Uri> browser;
    late List<Uri> window;

    setUp(() async {
      // The binding of the channel tests answers every request itself.
      HttpOverrides.global = null;
      server = await FakeAccountServer.start();
      server.appReturn = true;
      browser = [];
      window = [];
    });
    tearDown(() => server.close());

    Future<bool> open(Uri url) async {
      browser.add(url);
      return true;
    }

    AccountController make(FutureOr<SignInWindowAnswer> answer) =>
        AccountController(
          backend: HttpAccountBackend(server.baseUrl),
          store: MemorySecureStore(),
          entitlements: MemoryEntitlements(),
          askWindow: (page) async {
            window.add(page);
            return answer;
          },
        );

    SignInWindowAnswer done(String query) =>
        SignInWindowDone(Uri.parse('$signInScheme://done?$query'));

    test('the window signs in: no code, no browser', () async {
      final c = make(done('ticket=ticket-1'));
      expect(
        await c.signIn(AccountProvider.google, open, language: 'uk'),
        isTrue,
      );
      expect(c.phase, AccountPhase.signedIn);
      expect(browser, isEmpty);
      expect(window.single.queryParameters['hl'], 'uk');
      expect(server.challenge, hasLength(43));
    });

    test('a ticket of somebody else gives nothing', () async {
      server.expiresInS = 0;
      final c = make(done('ticket=other'));
      expect(await c.signIn(AccountProvider.google, open), isFalse);
      expect(c.phase, AccountPhase.signedOut);
      expect(c.error, 'expired');
    });

    test('a closed window, or a no on the page, is no error', () async {
      for (final a in [const SignInWindowClosed(), done('error=denied')]) {
        final c = make(a);
        expect(await c.signIn(AccountProvider.google, open), isFalse);
        expect(c.phase, AccountPhase.signedOut);
        expect(c.error, isNull);
        expect(c.busy, isFalse);
        expect(browser, isEmpty);
      }
    });

    test('an answer without a ticket is said', () async {
      final c = make(done('error=provider'));
      expect(await c.signIn(AccountProvider.google, open), isFalse);
      expect(c.error, 'server');
    });

    test('no window here: the page with the code', () async {
      final c = make(const SignInWindowUnavailable());
      expect(await c.signIn(AccountProvider.google, open), isTrue);
      expect(browser, hasLength(1));
      expect(server.challenge, isNull);
    });

    test('a backend without windows: its page with the code', () async {
      server.appReturn = false;
      final c = make(done('ticket=ticket-1'));
      expect(await c.signIn(AccountProvider.google, open), isTrue);
      expect(window, isEmpty);
      expect(browser, hasLength(1));
      // Asked once: the same page is used.
      expect(
        server.requests.where((r) => r == 'POST v1/auth/google/browser'),
        hasLength(1),
      );
    });

    test('a window that answers after a cancel changes nothing', () async {
      final late = Completer<SignInWindowAnswer>();
      final c = make(late.future);
      final result = c.signIn(AccountProvider.google, open);
      while (window.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      c.cancelSignIn();
      late.complete(done('ticket=ticket-1'));
      expect(await result, isFalse);
      expect(c.phase, AccountPhase.signedOut);
    });
  });

  group('the channel', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(appleSheetChannel, null));

    test('the link, a closed window, anything else', () async {
      Object? reply;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(appleSheetChannel, (c) async {
        calls.add(c);
        return reply;
      });
      final page = Uri.parse('https://accounts.example.org/p');

      reply = {'link': '$signInScheme://done?ticket=t'};
      final done = await askSignInWindow(page) as SignInWindowDone;
      expect(done.link.queryParameters['ticket'], 't');
      expect(calls.single.arguments, {'url': '$page', 'scheme': signInScheme});
      reply = {'cancelled': true};
      expect(await askSignInWindow(page), isA<SignInWindowClosed>());
      for (final r in [
        null,
        <String, Object?>{},
        {'link': 'https://x.example'},
      ]) {
        reply = r;
        expect(await askSignInWindow(page), isA<SignInWindowUnavailable>());
      }
    });
  });
}

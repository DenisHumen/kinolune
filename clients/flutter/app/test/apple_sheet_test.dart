// SPDX-License-Identifier: MPL-2.0
//
// SUB-046: Sign in with Apple through the system window, and the browser
// where there is no window.
//   flutter test test/apple_sheet_test.dart

import 'dart:async';
import 'dart:ui' show Locale;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/account/apple_sheet.dart';
import 'package:kinolune/platform/apple_language.dart';
import 'package:kinolune/services/secure_store.dart';

import 'support/fake_account_backend.dart';

/// Notes what goes with the token; can say that it takes none.
class _Backend extends HttpAccountBackend {
  _Backend(super.baseUrl, {this.refuse});

  final String? refuse;
  String? nonce;

  @override
  Future<AccountSession> signInWithIdToken(
    AccountProvider provider,
    String idToken, {
    String? nonce,
  }) {
    this.nonce = nonce;
    if (refuse case final code?) throw AccountException(code);
    return super.signInWithIdToken(provider, idToken, nonce: nonce);
  }
}

void main() {
  group('the controller', () {
    late FakeAccountServer server;
    late List<Uri> opened;
    late List<String> asked;

    setUp(() async {
      // The binding of the channel tests answers every request itself.
      HttpOverrides.global = null;
      server = await FakeAccountServer.start();
      opened = [];
      asked = [];
    });
    tearDown(() => server.close());

    Future<bool> open(Uri url) async {
      opened.add(url);
      return true;
    }

    (AccountController, _Backend) make(
      FutureOr<AppleSheetAnswer> answer, {
      String? refuse,
    }) {
      final backend = _Backend(server.baseUrl, refuse: refuse);
      final c = AccountController(
        backend: backend,
        store: MemorySecureStore(),
        entitlements: MemoryEntitlements(),
        askApple: (nonce) async {
          asked.add(nonce);
          return answer;
        },
      );
      return (c, backend);
    }

    test('the window signs in without a browser, with its own nonce', () async {
      final (c, backend) = make(const AppleSheetToken('token-of-the-window'));
      expect(await c.signIn(AccountProvider.apple, open), isTrue);
      expect(c.phase, AccountPhase.signedIn);
      expect(opened, isEmpty);
      expect(server.requests.first, 'POST v1/auth/apple');
      expect(backend.nonce, asked.single);
      expect(asked.single.length, greaterThan(40));
    });

    test('a closed window is no error and opens no browser', () async {
      final (c, _) = make(const AppleSheetCancelled());
      expect(await c.signIn(AccountProvider.apple, open), isFalse);
      expect(c.phase, AccountPhase.signedOut);
      expect(c.error, isNull);
      expect(c.busy, isFalse);
      expect(opened, isEmpty);
      expect(server.requests, isEmpty);
    });

    test('no window here: the browser', () async {
      final (c, _) = make(const AppleSheetUnavailable());
      expect(await c.signIn(AccountProvider.apple, open), isTrue);
      expect(opened, hasLength(1));
    });

    test('a backend without tokens of the window: the browser', () async {
      final (c, _) = make(const AppleSheetToken('t'), refuse: 'not_configured');
      expect(await c.signIn(AccountProvider.apple, open), isTrue);
      expect(opened, hasLength(1));
    });

    test('a refused token is said, not hidden behind the browser', () async {
      final (c, _) = make(const AppleSheetToken('t'), refuse: 'network');
      expect(await c.signIn(AccountProvider.apple, open), isFalse);
      expect(c.error, 'network');
      expect(opened, isEmpty);
    });

    test('Google never asks the window of Apple', () async {
      final (c, _) = make(const AppleSheetToken('t'));
      expect(await c.signIn(AccountProvider.google, open), isTrue);
      expect(asked, isEmpty);
      expect(opened, hasLength(1));
    });

    test('a window that answers after a cancel changes nothing', () async {
      final late = Completer<AppleSheetAnswer>();
      final (c, _) = make(late.future);
      final done = c.signIn(AccountProvider.apple, open);
      c.cancelSignIn();
      late.complete(const AppleSheetToken('t'));
      expect(await done, isFalse);
      expect(c.phase, AccountPhase.signedOut);
      expect(server.requests, isEmpty);
    });
  });

  group('the channel', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    void answer(Future<Object?> Function(MethodCall)? f) =>
        messenger.setMockMethodCallHandler(appleSheetChannel, f);
    tearDown(() => answer(null));

    test('reads the three answers', () async {
      Object? reply = {'token': 'abc'};
      final calls = <MethodCall>[];
      answer((c) async {
        calls.add(c);
        return reply;
      });
      final token = await askAppleSheet('n');
      expect((token as AppleSheetToken).idToken, 'abc');
      expect((calls.single.method, calls.single.arguments), ('ask', 'n'));
      reply = {'cancelled': true};
      expect(await askAppleSheet('n'), isA<AppleSheetCancelled>());
      for (reply in <Object?>[
        null,
        <String, Object?>{},
        {'token': ''},
      ]) {
        expect(await askAppleSheet('n'), isA<AppleSheetUnavailable>());
      }
    });

    test('an error or no native part is no window', () async {
      answer((_) async => throw PlatformException(code: 'x'));
      expect(await askAppleSheet('n'), isA<AppleSheetUnavailable>());
      answer(null);
      expect(await askAppleSheet('n'), isA<AppleSheetUnavailable>());
    });

    test('the language chosen in Settings is told, and that of the system '
        'when it is chosen again (BUG-447)', () async {
      final calls = <(String, Object?)>[];
      answer((c) async {
        calls.add((c.method, c.arguments));
        return null;
      });
      final locale = ValueNotifier<Locale?>(null);
      addTearDown(locale.dispose);
      for (final p in [TargetPlatform.android, TargetPlatform.iOS]) {
        debugDefaultTargetPlatformOverride = p;
        final l = AppleLanguage(locale)..start();
        locale.value = const Locale('uk');
        locale.value = null;
        l.dispose();
        locale.value = const Locale('ru');
        locale.value = null;
        await pumpEventQueue();
      }
      debugDefaultTargetPlatformOverride = null;
      expect(calls, [
        ('language', null),
        ('language', 'uk'),
        ('language', null),
      ]);
    });

    test('Apple draws the button where the native part says so', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      expect(await appleDrawsButton(), isFalse);
      answer((c) async => c.method == 'button');
      expect(await appleDrawsButton(), isTrue);
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      expect(await appleDrawsButton(), isFalse);
      debugDefaultTargetPlatformOverride = null;
    });

    test('only an iPhone, an iPad and a Mac have it', () {
      for (final p in TargetPlatform.values) {
        debugDefaultTargetPlatformOverride = p;
        expect(
          appleSheetHere() != null,
          p == TargetPlatform.iOS || p == TargetPlatform.macOS,
          reason: '$p',
        );
      }
      debugDefaultTargetPlatformOverride = null;
    });
  });
}

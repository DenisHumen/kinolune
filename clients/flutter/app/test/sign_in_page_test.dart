// SPDX-License-Identifier: MPL-2.0
//
// DSN-054: signing in, the page — the ways in and which of them can be
// pressed, the brands' rules that can be checked, what goes wrong and how
// it is said, the code, the remote, screen readers and large text.
//   flutter test test/sign_in_page_test.dart

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/account/account_entry.dart';
import 'package:kinolune/account/account_screen.dart';
import 'package:kinolune/account/sign_in_button.dart';
import 'package:kinolune/account/sign_in_ways_until.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/onboarding_screen.dart';
import 'package:kinolune/widgets/kinolune_plus.dart';
import 'package:kinolune/widgets/moon.dart';
import 'package:kinolune/widgets/qr_code.dart';
import 'package:material_ui/material_ui.dart';

import 'support/sign_in_backend.dart';
import 'support/test_app.dart';

Finder _key(String k) => find.byKey(ValueKey(k));

Future<void> _open(
  WidgetTester t,
  AccountController c, {
  FormFactor ff = FormFactor.phone,
  Size size = const Size(390, 844),
  double scale = 1,
  List<Uri>? opened,
}) async {
  setSurface(t, size);
  t.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  final s = await demoServices();
  await s.setLocale(const Locale('en'));
  await t.pumpWidget(testApp(s, formFactor: ff));
  await settle(t, 10);
  t
      .state<NavigatorState>(find.byType(Navigator).first)
      .push(
        MaterialPageRoute<void>(
          builder: (_) => AccountScreen(
            controller: c,
            openUrl: (u) async {
              opened?.add(u);
              return true;
            },
          ),
        ),
      );
  await settle(t, 12);
}

Future<void> _press(WidgetTester t, String key) async {
  await t.ensureVisible(_key(key));
  await settle(t, 3);
  await t.tap(_key(key));
  await settle(t, 6);
}

Future<void> _end(WidgetTester t, AccountController c) async {
  c.cancelSignIn();
  await t.pump(const Duration(seconds: 6));
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

bool _focusIn(String key) {
  final at = FocusManager.instance.primaryFocus?.context;
  if (at == null) return false;
  var found = false;
  at.visitAncestorElements((e) {
    found = e.widget.key == ValueKey(key);
    return !found;
  });
  return found;
}

void main() {
  // Real letters: the widths of the buttons are part of what is checked.
  setUpAll(loadAppFonts);
  setUp(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (_) async => null),
  );
  tearDown(() {
    debugSignInProviders = null;
    debugSignInReconnecting = false;
    debugKinolunePlusLaunched = null;
  });

  testWidgets('Google works, Apple is «Soon» and cannot be pressed', (t) async {
    final b = SignInBackend();
    final c = signInController(b);
    await _open(t, c);
    final google = _key('account-sign-in-google');
    final apple = _key('account-sign-in-apple');
    expect(find.descendant(of: apple, matching: find.text('Soon')), findsOne);
    expect(
      find.descendant(of: google, matching: find.text('Soon')),
      findsNothing,
    );
    // Equal prominence: the same size, one under the other.
    expect(t.getSize(apple), t.getSize(google));
    expect(t.getTopLeft(apple).dx, t.getTopLeft(google).dx);
    await t.tap(apple);
    await settle(t, 4);
    expect(b.calls, isEmpty);
    expect(c.phase, AccountPhase.signedOut);
    await _end(t, c);
  });

  testWidgets('Apple becomes a button by itself, equal to Google', (t) async {
    debugSignInProviders = {AccountProvider.google, AccountProvider.apple};
    final b = SignInBackend();
    final c = signInController(b);
    await _open(t, c);
    expect(find.text('Soon'), findsNothing);
    expect(
      t.getSize(_key('account-sign-in-apple')),
      t.getSize(_key('account-sign-in-google')),
    );
    await _press(t, 'account-sign-in-apple');
    expect(b.calls, ['start apple']);
    await _end(t, c);
  });

  testWidgets('screen readers: two buttons, one of them dimmed', (t) async {
    final semantics = t.ensureSemantics();
    final c = signInController(SignInBackend());
    await _open(t, c);
    expect(
      t.getSemantics(find.bySemanticsLabel('Sign in with Google')),
      isSemantics(isButton: true, hasTapAction: true),
    );
    expect(
      t.getSemantics(
        find.bySemanticsLabel(RegExp(r'^Sign in with Apple\. Soon')),
      ),
      isSemantics(
        isButton: true,
        hasEnabledState: true,
        isEnabled: false,
        hasTapAction: false,
      ),
    );
    semantics.dispose();
    await _end(t, c);
  });

  testWidgets('without a file of the brand there is no mark', (t) async {
    // Nothing that imitates one: the button has its words only.
    final c = signInController(SignInBackend());
    await _open(t, c);
    expect(find.byIcon(Icons.apple), findsNothing);
    expect(find.byIcon(Icons.g_mobiledata), findsNothing);
    await _end(t, c);
  });

  test('assets/signin holds only the two official files', () {
    final names = [
      for (final f in Directory('assets/signin').listSync())
        f.uri.pathSegments.last,
    ];
    expect(
      {'README.md', 'google-g.svg', 'apple-logo.svg'}.containsAll(names),
      isTrue,
      reason: '$names',
    );
  });

  testWidgets('«Continue without an account» leaves the page', (t) async {
    final c = signInController(SignInBackend());
    await _open(t, c);
    await _press(t, 'account-skip');
    await settle(t, 12);
    expect(find.byType(AccountScreen), findsNothing);
    await _end(t, c);
  });

  testWidgets('while the page is being opened nothing else is pressed', (
    t,
  ) async {
    final b = SignInBackend()..gate = Completer();
    final c = signInController(b);
    await _open(t, c);
    await _press(t, 'account-sign-in-google');
    expect(t.widget<SignInButton>(_key('account-sign-in-google')).busy, isTrue);
    await t.tap(_key('account-sign-in-google'));
    await settle(t, 3);
    expect(b.calls, ['start google']);
    b.gate!.complete();
    await settle(t, 6);
    expect(_key('account-waiting'), findsOne);
    await _end(t, c);
  });

  for (final (code, words) in [
    ('network', 'No connection to the account service'),
    ('denied', 'Sign-in was cancelled'),
    ('expired', null),
    ('server', null),
    ('rate_limited', null),
    ('provider_disabled', null),
  ]) {
    testWidgets('$code is said on the page, the buttons try again', (t) async {
      final semantics = t.ensureSemantics();
      final b = SignInBackend(startError: code);
      final c = signInController(b);
      await _open(t, c);
      await _press(t, 'account-sign-in-google');
      final error = _key('account-sign-in-error');
      expect(error, findsOne);
      expect(find.byType(SnackBar), findsNothing);
      if (words != null) expect(find.text(words), findsOne);
      expect(t.getSemantics(error), isSemantics(isLiveRegion: true));
      b.startError = null;
      await _press(t, 'account-sign-in-google');
      expect(error, findsNothing);
      expect(_key('account-waiting'), findsOne);
      semantics.dispose();
      await _end(t, c);
    });
  }

  testWidgets('a phone: the code goes along, then the page can be opened '
      'again', (t) async {
    String? copied;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final opened = <Uri>[];
    final c = signInController(SignInBackend());
    await _open(t, c, opened: opened);
    await _press(t, 'account-sign-in-google');
    expect(opened, isEmpty);
    expect(find.byType(QrCodeView), findsNothing);
    expect(find.text('Copy the code and open the page'), findsOne);
    await _press(t, 'account-open-browser');
    expect(copied, 'BCDF-GHJK');
    expect(opened, hasLength(1));
    expect(find.text('Open the page again'), findsOne);
    await _end(t, c);
  });

  testWidgets('a computer opens the page at once and has the QR code', (
    t,
  ) async {
    final opened = <Uri>[];
    final c = signInController(SignInBackend());
    await _open(
      t,
      c,
      ff: FormFactor.desktop,
      size: const Size(1280, 800),
      opened: opened,
    );
    await _press(t, 'account-sign-in-google');
    expect(opened, hasLength(1));
    expect(find.byType(QrCodeView), findsOne);
    // The code is the largest thing said on the page.
    final code = t.getSize(find.text('BCDF-GHJK')).height;
    expect(
      code,
      greaterThan(
        t
                .widget<Text>(find.text('Enter the code in the browser'))
                .style!
                .fontSize! *
            1.2,
      ),
    );
    await _end(t, c);
  });

  testWidgets('no net while waiting: said quietly, the code stays', (t) async {
    final c = signInController(SignInBackend());
    await _open(t, c);
    await _press(t, 'account-sign-in-google');
    expect(find.text('Waiting for you to sign in…'), findsNothing);
    await _press(t, 'account-open-browser');
    expect(find.text('Waiting for you to sign in…'), findsOne);
    debugSignInReconnecting = true;
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    c.notifyListeners();
    await settle(t, 3);
    expect(find.text('No connection. Trying again…'), findsOne);
    expect(find.text('BCDF-GHJK'), findsOne);
    await _end(t, c);
  });

  testWidgets('one moon travels from the ways in to the code', (t) async {
    final c = signInController(SignInBackend());
    await _open(t, c);
    final state = t.state(find.byType(MoonFlight));
    await _press(t, 'account-sign-in-google');
    expect(t.state(find.byType(MoonFlight)), same(state));
    await _end(t, c);
  });

  testWidgets('the remote: Google first, past Apple to the way on; the code '
      'is entered on a phone', (t) async {
    final opened = <Uri>[];
    final c = signInController(SignInBackend());
    await _open(
      t,
      c,
      ff: FormFactor.tv,
      size: const Size(960, 540),
      opened: opened,
    );
    expect(_focusIn('account-sign-in-google'), isTrue);
    await pressKey(t, LogicalKeyboardKey.arrowDown);
    await settle(t, 3);
    expect(_focusIn('account-skip'), isTrue);
    await pressKey(t, LogicalKeyboardKey.arrowUp);
    await settle(t, 3);
    expect(_focusIn('account-sign-in-google'), isTrue);
    await pressKey(t, LogicalKeyboardKey.select);
    await settle(t, 8);
    expect(opened, isEmpty);
    expect(find.byType(QrCodeView), findsOne);
    expect(_focusIn('account-cancel-sign-in'), isTrue);
    await pressKey(t, LogicalKeyboardKey.select);
    await settle(t, 8);
    expect(_key('account-signed-out'), findsOne);
    expect(_focusIn('account-sign-in-google'), isTrue);
    await _end(t, c);
  });

  testWidgets('a TV without a browser does not offer one', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      final c = signInController(SignInBackend());
      await _open(t, c, ff: FormFactor.tv, size: const Size(960, 540));
      await _press(t, 'account-sign-in-google');
      expect(_key('account-waiting'), findsOne);
      expect(_key('account-open-browser'), findsNothing);
      await _end(t, c);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  for (final (name, ff, size, scale) in const [
    ('a narrow phone, text 200 %', FormFactor.phone, Size(320, 640), 2.0),
    ('a phone on its side, 130 %', FormFactor.phone, Size(844, 390), 1.3),
    ('a small window, 150 %', FormFactor.desktop, Size(700, 500), 1.5),
    ('a TV, 150 %', FormFactor.tv, Size(960, 540), 1.5),
  ]) {
    testWidgets('large text fits: $name', (t) async {
      final c = signInController(SignInBackend());
      await _open(t, c, ff: ff, size: size, scale: scale);
      expect(t.takeException(), isNull);
      await _press(t, 'account-sign-in-google');
      expect(t.takeException(), isNull);
      // Never broken in two.
      final code = find.text('BCDF-GHJK');
      expect(code, findsOne);
      expect(t.getRect(code).left, greaterThanOrEqualTo(0));
      expect(t.getRect(code).right, lessThanOrEqualTo(size.width));
      await t.ensureVisible(_key('account-cancel-sign-in'));
      await settle(t, 3);
      await _end(t, c);
    });
  }

  group('where one finds it', () {
    Future<void> lastStep(WidgetTester t, VoidCallback onFinish) async {
      setSurface(t, const Size(390, 844));
      final s = await demoServices();
      await s.setLocale(const Locale('en'));
      await t.pumpWidget(testApp(s, formFactor: FormFactor.phone));
      await settle(t, 10);
      t
          .state<NavigatorState>(find.byType(Navigator).first)
          .push(
            MaterialPageRoute<void>(
              builder: (_) => OnboardingScreen(
                onFinish: onFinish,
                initialStep: OnboardingStep.done,
              ),
            ),
          );
      await settle(t, 40);
    }

    testWidgets('the first run offers it and never needs it', (t) async {
      debugKinolunePlusLaunched = true;
      var finished = 0;
      await lastStep(t, () => finished++);
      final row = _key('onboarding-account');
      expect(row, findsOne);
      expect(
        find.descendant(of: row, matching: find.textContaining('Optional')),
        findsOne,
      );
      await t.tap(_key('onboarding-next'));
      expect(finished, 1);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('a build without accounts says nothing of them', (t) async {
      debugKinolunePlusLaunched = false;
      await lastStep(t, () {});
      expect(find.byType(AccountEntry), findsNothing);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  });
}

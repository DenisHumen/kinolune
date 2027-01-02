// SPDX-License-Identifier: MPL-2.0
//
// DSN-054: signing in, the page — the ways in and which of them can be
// pressed, the brands' rules that can be checked, what goes wrong and how
// it is said, the code, the remote, screen readers and large text.
//   flutter test test/sign_in_page_test.dart

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart' show SvgPicture;
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/account/account_entry.dart';
import 'package:kinolune/account/account_screen.dart';
import 'package:kinolune/account/apple_sheet.dart' show appleSheetChannel;
import 'package:kinolune/account/sign_in_button.dart';
import 'package:kinolune/account/sign_in_ways.dart';
import 'package:kinolune/account/sign_in_window.dart';
import 'package:kinolune/flavor.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/onboarding_screen.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/widgets/kinolune_plus.dart';
import 'package:kinolune/widgets/moon.dart';
import 'package:kinolune/widgets/qr_code.dart';
import 'package:material_ui/material_ui.dart';

import 'support/sign_in_backend.dart';
import 'support/test_app.dart';

/// A PNG of one clear point.
final _dot = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

Finder _key(String k) => find.byKey(ValueKey(k));

Future<void> _open(
  WidgetTester t,
  AccountController c, {
  FormFactor ff = FormFactor.phone,
  Size size = const Size(390, 844),
  double scale = 1,
  List<Uri>? opened,
  AccountProvider? start,
}) async {
  setSurface(t, size);
  t.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  final s = await demoServices();
  await s.setLocale(const Locale('en'));
  await t.pumpWidget(testApp(s, formFactor: ff));
  await settle(t, 10);
  await _push(t, c, opened: opened, start: start);
}

Future<void> _push(
  WidgetTester t,
  AccountController c, {
  List<Uri>? opened,
  AccountProvider? start,
}) async {
  t
      .state<NavigatorState>(find.byType(Navigator).first)
      .push(
        MaterialPageRoute<void>(
          builder: (_) => AccountScreen(
            controller: c,
            start: start,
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

/// The window of the system has answered at once; the session for its ticket
/// waits for [pollError] to go.
class _Window extends SignInBackend implements SignInWindowSource {
  @override
  Future<BrowserSignIn> startWindowSignIn(
    AccountProvider provider,
    String challenge, {
    int? port,
  }) async {
    calls.add('window ${provider.wire}');
    return BrowserSignIn(
      requestId: 'w',
      provider: provider,
      url: Uri.parse('https://accounts.example.org/w'),
      interval: const Duration(seconds: 1),
      toApp: true,
    );
  }

  @override
  Future<AccountSession?> finishWindowSignIn(
    BrowserSignIn request, {
    required String ticket,
    required String verifier,
  }) => pollBrowserSignIn(request);

  AccountController controller() => AccountController(
    backend: this,
    store: MemorySecureStore(),
    entitlements: MemoryEntitlements(),
    askWindow: (_) async =>
        SignInWindowDone(Uri.parse('$signInScheme://done?ticket=t')),
  );
}

/// Does not say which ways it takes while [lost].
class _NoNet extends SignInBackend {
  _NoNet() : super(startError: 'network');

  bool lost = true;

  @override
  Future<Set<AccountProvider>?> signInProviders() async =>
      lost ? throw const AccountException('network') : offered;
}

void main() {
  // Real letters: the widths of the buttons are part of what is checked.
  setUpAll(loadAppFonts);
  setUp(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (_) async => null),
  );
  tearDown(() {
    SignInMarks.debugDraw = null;
    SignInMarks.debugAppleOwn = null;
    debugKinolunePlusLaunched = null;
  });

  // The files of the brands are not here yet: a plain box as tall and wide
  // as each of them stands in for it.
  Widget box(String file) => SizedBox.fromSize(
    size: file == SignInMarks.google ? const Size(20, 20) : const Size(56, 56),
    child: const ColoredBox(color: Color(0xFF808080)),
  );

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
  }, skip: !AppFlavor.isFull);

  testWidgets('Apple becomes a button by itself, equal to Google', (t) async {
    final b = SignInBackend(offered: AccountProvider.values.toSet());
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

  for (final (name, size, scale) in const [
    ('a phone', Size(390, 844), 1.0),
    ('a narrow phone', Size(320, 640), 1.0),
    ('large text', Size(390, 844), 1.6),
    ('the largest text', Size(390, 844), 3.1),
  ]) {
    testWidgets('the button Apple draws is as wide, tall and pressed as the '
        'other: $name (BUG-447)', (t) async {
      final semantics = t.ensureSemantics();
      SignInMarks.debugDraw = box;
      SignInMarks.debugAppleOwn = (_) =>
          const ColoredBox(key: ValueKey('own'), color: Color(0xFFFFFFFF));
      t.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final b = SignInBackend(offered: AccountProvider.values.toSet());
      final c = signInController(b);
      await _open(t, c, size: size);
      final google = t.getRect(_key('account-sign-in-google'));
      final apple = t.getRect(_key('account-sign-in-apple'));
      expect(t.getRect(_key('own')), apple);
      expect(apple.width, google.width);
      expect(apple.height, moreOrLessEquals(google.height, epsilon: 1));
      // Apple's words are as large as its button is tall allows (37 %): the
      // words beside them are never larger (BUG-480).
      expect(
        t.getRect(find.text('Sign in with Google')).height,
        lessThanOrEqualTo(apple.height * .37 * 1.2 + 1),
      );
      // The words are Apple's; ours are only for a screen reader.
      expect(find.text('Sign in with Apple'), findsNothing);
      expect(
        t.getSemantics(find.bySemanticsLabel('Sign in with Apple')),
        isSemantics(isButton: true, hasTapAction: true),
      );
      semantics.dispose();
      await _press(t, 'account-sign-in-apple');
      expect(b.calls, ['start apple']);
      await _end(t, c);
    });
  }

  testWidgets('a window over the page meets a picture of the button Apple '
      'draws, not the view itself (BUG-499)', (t) async {
    final asked = <Object?>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(appleSheetChannel, (call) async {
      if (call.method != 'draw') return null;
      asked.add(call.arguments);
      return _dot;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(appleSheetChannel, null),
    );
    SignInMarks.debugDraw = box;
    SignInMarks.debugAppleOwn = (_) =>
        const ColoredBox(key: ValueKey('own'), color: Color(0xFFFFFFFF));
    final c = signInController(
      SignInBackend(offered: AccountProvider.values.toSet()),
    );
    await _open(t, c);
    final apple = t.getSize(_key('account-sign-in-apple'));
    expect(asked, hasLength(1));
    expect(asked.single, containsPair('width', apple.width));
    expect(asked.single, containsPair('height', apple.height));
    expect(_key('own'), findsOne);
    final page = t.element(_key('account-sign-in-apple'));
    unawaited(
      showDialog<void>(context: page, builder: (_) => const SizedBox()),
    );
    await settle(t, 6);
    expect(_key('own'), findsNothing);
    expect(t.getSize(_key('apple-button-picture')), apple);
    Navigator.of(page, rootNavigator: true).pop();
    await settle(t, 6);
    expect(_key('own'), findsOne);
    expect(asked, hasLength(1), reason: 'the picture is kept');
    await _end(t, c);
  });

  testWidgets('a window over the whole app meets the picture on a page that '
      'lies inside a tab too (BUG-499)', (t) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      appleSheetChannel,
      (call) async => call.method == 'draw' ? _dot : null,
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(appleSheetChannel, null),
    );
    SignInMarks.debugDraw = box;
    SignInMarks.debugAppleOwn = (_) =>
        const ColoredBox(key: ValueKey('own'), color: Color(0xFFFFFFFF));
    final c = signInController(
      SignInBackend(offered: AccountProvider.values.toSet()),
    );
    setSurface(t, const Size(390, 844));
    final s = await demoServices();
    await s.setLocale(const Locale('en'));
    await t.pumpWidget(testApp(s, formFactor: FormFactor.phone));
    await settle(t, 10);
    final root = t.state<NavigatorState>(find.byType(Navigator).first);
    final tab = t
        .stateList<NavigatorState>(find.byType(Navigator))
        .firstWhere((n) => n != root);
    unawaited(
      tab.push(
        MaterialPageRoute<void>(builder: (_) => AccountScreen(controller: c)),
      ),
    );
    await settle(t, 12);
    expect(_key('own'), findsOne);
    unawaited(
      showDialog<void>(
        context: t.element(_key('account-sign-in-apple')),
        builder: (_) => const SizedBox(),
      ),
    );
    await settle(t, 6);
    expect(_key('own'), findsNothing);
    expect(_key('apple-button-picture'), findsOne);
    root.pop();
    await settle(t, 6);
    expect(_key('own'), findsOne);
    await _end(t, c);
  });

  for (final (name, answer) in [('a picture', _dot), ('no picture', null)]) {
    testWidgets('on a Mac the view of the system stands on the page only when '
        'there is no picture: $name (BUG-714)', (t) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        appleSheetChannel,
        (call) async => call.method == 'draw' ? answer : null,
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(appleSheetChannel, null),
      );
      SignInMarks.debugDraw = box;
      SignInMarks.debugAppleOwn = (_) =>
          const ColoredBox(key: ValueKey('own'), color: Color(0xFFFFFFFF));
      final c = signInController(
        SignInBackend(offered: AccountProvider.values.toSet()),
      );
      await _open(t, c);
      final drawn = answer != null;
      expect(_key('apple-button-picture'), drawn ? findsOne : findsNothing);
      expect(_key('own'), drawn ? findsNothing : findsOne);
      await _end(t, c);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  }

  testWidgets('a store build shows no button without use', (t) async {
    final c = signInController(SignInBackend());
    await _open(t, c);
    expect(_key('account-sign-in-google'), findsOne);
    expect(_key('account-sign-in-apple'), findsNothing);
    expect(find.text('Soon'), findsNothing);
    await _end(t, c);
  }, skip: AppFlavor.isFull);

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
  }, skip: !AppFlavor.isFull);

  testWidgets('without a file of the brand there is no mark', (t) async {
    // Nothing that imitates one: the button has its words only.
    final c = signInController(SignInBackend());
    await _open(t, c);
    expect(find.byIcon(Icons.apple), findsNothing);
    expect(find.byIcon(Icons.g_mobiledata), findsNothing);
    await _end(t, c);
  });

  for (final time in ['first', 'second']) {
    testWidgets('the official mark of Google is there, the $time time', (
      t,
    ) async {
      final c = signInController(SignInBackend());
      await _open(t, c);
      final mark = find.byWidgetPredicate(
        (w) =>
            w is Image &&
            w.image is AssetImage &&
            (w.image as AssetImage).assetName == SignInMarks.google,
      );
      expect(mark, findsOneWidget);
      expect(
        find.byType(SvgPicture),
        findsNothing,
        reason: 'none of Apple yet',
      );
      await _end(t, c);
    });
  }

  test('assets/signin holds only the official files', () {
    final names = [
      for (final f in Directory('assets/signin').listSync())
        f.uri.pathSegments.last,
    ];
    expect(
      {
        'README.md',
        for (final f in SignInMarks.all) f.split('/').last,
      }.containsAll(names),
      isTrue,
      reason: '$names',
    );
  });

  for (final (name, ff, size) in const [
    ('a phone', FormFactor.phone, Size(390, 844)),
    ('a narrow phone', FormFactor.phone, Size(320, 640)),
    ('a TV', FormFactor.tv, Size(960, 540)),
  ]) {
    testWidgets('the marks keep the rules of the brands: $name', (t) async {
      SignInMarks.debugDraw = box;
      final c = signInController(
        // A store build has no button without use (PKG-013).
        AppFlavor.isFull
            ? SignInBackend()
            : SignInBackend(offered: AccountProvider.values.toSet()),
      );
      await _open(t, c, ff: ff, size: size);
      // The button under the remote stands forward: measured at rest.
      if (ff == FormFactor.tv) {
        await pressKey(t, LogicalKeyboardKey.arrowDown);
        // Both buttons work there: one step more.
        if (!AppFlavor.isFull) {
          await pressKey(t, LogicalKeyboardKey.arrowDown);
        }
        await settle(t, 20);
      }
      Rect at(String k) => t.getRect(_key(k));
      final google = at('account-sign-in-google');
      final g = t.getRect(find.byKey(const ValueKey(AccountProvider.google)));
      final a = t.getRect(find.byKey(const ValueKey(AccountProvider.apple)));
      final words = t.getRect(find.text('Sign in with Google'));
      final appleWords = t.getRect(find.text('Sign in with Apple'));
      // Google: 12 before its mark, 10 after it.
      expect(g.left - google.left, moreOrLessEquals(12, epsilon: 1.5));
      expect(words.left - g.right, moreOrLessEquals(10, epsilon: 1.5));
      // Apple: the file is as tall as the button.
      expect(a.height, moreOrLessEquals(google.height, epsilon: .5));
      // One line for the marks, one for the words, one size.
      expect(a.center.dx, moreOrLessEquals(g.center.dx, epsilon: .5));
      expect(appleWords.left, moreOrLessEquals(words.left, epsilon: .5));
      double font(String s) => t.widget<Text>(find.text(s)).style!.fontSize!;
      expect(font('Sign in with Apple'), font('Sign in with Google'));
      expect(font('Sign in with Apple'), greaterThan(google.height * .33));
      expect(find.byType(Opacity).hitTestable(), findsNothing);
      await _end(t, c);
    });
  }

  test('the logo is the white one on the dark capsule', () {
    const soon = SignInWay(AccountProvider.apple, SignInWayState.soon);
    const ready = SignInWay(AccountProvider.apple, SignInWayState.ready);
    expect(SignInMarks.of(soon), SignInMarks.appleWhite);
    expect(SignInMarks.of(ready), SignInMarks.appleBlack);
  });

  testWidgets('nothing is promised that cannot be had yet', (t) async {
    final c = signInController(SignInBackend());
    await _open(t, c);
    expect(
      find.textContaining('subscription comes later'),
      AppFlavor.isFull ? findsOne : findsNothing,
    );
    expect(_key('account-privacy'), findsOne);
    expect(_key('account-terms'), findsNothing);
    debugKinolunePlusLaunched = true;
    await _press(t, 'account-sign-in-google');
    await _press(t, 'account-cancel-sign-in');
    expect(find.textContaining('subscription comes later'), findsNothing);
    await _end(t, c);
  });

  testWidgets('«Continue without an account» leaves the page', (t) async {
    final c = signInController(SignInBackend());
    await _open(t, c);
    await _press(t, 'account-skip');
    await settle(t, 12);
    expect(find.byType(AccountScreen), findsNothing);
    await _end(t, c);
  });

  testWidgets('the whole page stands above the mini player (BUG-445)', (
    t,
  ) async {
    // The tab bar and the mini player of an iPhone 17.
    const bars = 174.0;
    t.view.padding = const FakeViewPadding(top: 62, bottom: bars);
    addTearDown(t.view.resetPadding);
    final c = signInController(
      SignInBackend(offered: AccountProvider.values.toSet()),
    );
    await _open(t, c, size: const Size(402, 874));
    for (final key in ['account-skip', 'account-privacy']) {
      expect(t.getBottomLeft(_key(key)).dy, lessThanOrEqualTo(874 - bars));
    }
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
    expect(find.text('Copy and open the page'), findsOne);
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
                .widget<Text>(
                  find.text('Enter the code in\u00a0the\u00a0browser'),
                )
                .style!
                .fontSize! *
            1.2,
      ),
    );
    await _end(t, c);
  });

  testWidgets('no net while waiting: said quietly, the code stays', (t) async {
    final b = SignInBackend();
    final c = signInController(b);
    await _open(t, c);
    await _press(t, 'account-sign-in-google');
    expect(find.text('Waiting for you to sign in…'), findsNothing);
    await _press(t, 'account-open-browser');
    expect(find.text('Waiting for you to sign in…'), findsOne);
    b.pollError = 'network';
    await t.pump(const Duration(seconds: 3));
    await settle(t, 3);
    expect(c.reconnecting, isTrue);
    expect(find.textContaining('Still trying'), findsOne);
    expect(find.text('BCDF-GHJK'), findsOne);
    expect(find.text('Open the page again'), findsOne);
    b
      ..pollError = null
      ..done = true;
    await t.pump(const Duration(seconds: 30));
    await settle(t, 6);
    expect(_key('account-signed-in'), findsOne);
    await _end(t, c);
  });

  testWidgets('no net after the window has closed: said, and can be '
      'cancelled (BUG-794)', (t) async {
    final b = _Window()..pollError = 'network';
    final c = b.controller();
    await _open(t, c);
    bool busy() => t.widget<SignInButton>(_key('account-sign-in-google')).busy;
    await _press(t, 'account-sign-in-google');
    expect(c.phase, AccountPhase.signedOut);
    expect(find.textContaining('Still trying'), findsOne);
    expect(busy(), isTrue);
    await _press(t, 'account-cancel-sign-in');
    expect(c.busy, isFalse);
    expect(busy(), isFalse);
    expect(find.textContaining('Still trying'), findsNothing);
    expect(_key('account-cancel-sign-in'), findsNothing);

    await _press(t, 'account-sign-in-google');
    expect(b.calls, ['window google', 'window google']);
    // The end of the first one takes nothing from the second.
    await t.pump(const Duration(seconds: 3));
    await settle(t, 3);
    expect(busy(), isTrue);
    b
      ..pollError = null
      ..done = true;
    await t.pump(const Duration(seconds: 30));
    await settle(t, 6);
    expect(_key('account-signed-in'), findsOne);
    await _end(t, c);
  });

  testWidgets('back on the page while the session is asked for: the same way '
      'goes on, another one replaces it (BUG-794)', (t) async {
    final b = _Window()..pollError = 'network';
    final c = b.controller();
    await _open(t, c, start: AccountProvider.google);
    expect(b.calls, ['window google']);
    await _press(t, 'account-skip');
    await settle(t, 12);
    expect(find.byType(AccountScreen), findsNothing);

    await _push(t, c, start: AccountProvider.google);
    expect(b.calls, ['window google']);
    expect(find.textContaining('Still trying'), findsOne);
    expect(t.widget<SignInButton>(_key('account-sign-in-google')).busy, isTrue);
    await _press(t, 'account-skip');
    await settle(t, 12);

    await _push(t, c, start: AccountProvider.apple);
    expect(b.calls, ['window google', 'window apple']);
    expect(c.signingInWith, AccountProvider.apple);
    await _end(t, c);
  });

  testWidgets('the first try without a net keeps the button of Apple '
      '(BUG-794)', (t) async {
    final b = _NoNet();
    final c = signInController(b);
    List<AccountProvider> ready() => [
      for (final w in c.signInWays)
        if (w.ready) w.provider,
    ];
    await _open(t, c, start: AccountProvider.apple);
    expect(_key('account-sign-in-error'), findsOne);
    expect(ready(), [AccountProvider.apple, AccountProvider.google]);
    // The net is back: the press is a real one, and a failure asks again
    // which ways there are.
    b
      ..lost = false
      ..startError = 'provider_disabled';
    await _press(t, 'account-sign-in-apple');
    expect(b.calls, ['start apple', 'start apple']);
    expect(ready(), [AccountProvider.google]);
    await _end(t, c);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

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
    expect(find.text('Sign in on your phone'), findsOne);
    expect(find.text('Enter the code in\u00a0the\u00a0browser'), findsNothing);
    expect(find.text('2'), findsOne);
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

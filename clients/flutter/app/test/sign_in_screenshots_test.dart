// SPDX-License-Identifier: MPL-2.0
//
// Signing in, in glass and light (DSN-054): the ways in, the code, what goes
// wrong, the person, and where one finds it, on a phone, a tablet, a computer
// and a TV; tight windows, large text and long languages. The images go to
// $KINOLUNE_SCREENSHOTS_DIR when it is set. The glass needs Impeller:
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots \
//     flutter test --enable-impeller test/sign_in_screenshots_test.dart

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/account/account_entry.dart';
import 'package:kinolune/account/account_screen.dart';
import 'package:kinolune/account/sign_in_button.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/plus/plus_availability.dart';
import 'package:kinolune/screens/onboarding_screen.dart';
import 'package:kinolune/screens/settings_screen.dart';
import 'package:kinolune/widgets/tv_idle.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import 'support/sign_in_backend.dart';
import 'support/test_app.dart';

const _targets = <(String, FormFactor, Size, double, double, String)>[
  ('phone', FormFactor.phone, Size(390, 844), 2, 1, 'ru'),
  ('tablet', FormFactor.phone, Size(834, 1112), 1.5, 1, 'ru'),
  ('desktop', FormFactor.desktop, Size(1440, 900), 1, 1, 'ru'),
  ('tv', FormFactor.tv, Size(960, 540), 2, 1, 'ru'),
  ('uk-phone', FormFactor.phone, Size(320, 640), 2, 1, 'uk'),
  ('uk-tv', FormFactor.tv, Size(960, 540), 2, 1, 'uk'),
  ('uk-desktop', FormFactor.desktop, Size(1024, 640), 1.5, 1, 'uk'),
  ('en-side', FormFactor.phone, Size(844, 390), 2, 1, 'en'),
  ('en-phone', FormFactor.phone, Size(390, 844), 2, 1, 'en'),
  ('large-phone', FormFactor.phone, Size(390, 844), 2, 2, 'uk'),
  ('large-tv', FormFactor.tv, Size(960, 540), 2, 1.5, 'ru'),
];

Finder _key(String k) => find.byKey(ValueKey(k));

Future<void> _shot(WidgetTester t, String name) async {
  await precacheScreen(t);
  for (var i = 0; i < 3; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await settle(t, 4);
  }
  TvIdle.reset();
  await settle(t, 6);
  await capture(t, name);
  expect(t.takeException(), isNull, reason: name);
}

void main() {
  setUpAll(() async {
    await loadAppFonts();
    await PaLiquidGlass.preload();
    await PaSpectral.preload();
    await PaRoomShader.preload();
    await PaCrescentShader.preload();
    PaRoomField.synchronous = true;
  });
  setUp(() {
    PaAmbientLight.forceMode = PaAmbientMode.still;
    // Accounts are there, nothing is on sale: the first release with them.
    plusAvailability = PlusAvailability(
      mode: PlusMode.sandbox,
      accountUrl: 'https://api.example.org',
      problems: const ['not on sale'],
      remoteEnabled: true,
    );
    resetImageCache();
  });
  tearDown(() {
    PaAmbientLight.forceMode = PaAmbientMode.off;
    plusAvailability = PlusAvailability.fromBuild();
    debugSharedAccount = null;
    SignInMarks.debugDraw = null;
  });

  for (final (name, ff, size, dpr, scale, locale) in _targets) {
    testWidgets('sign in, $name', (t) async {
      debugDisableShadows = false;
      try {
        setSurface(t, size, dpr: dpr);
        t.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        final s = await demoServices();
        await s.setLocale(Locale(locale));
        await t.pumpWidget(testApp(s, formFactor: ff));
        await settle(t, 20);
        final nav = t.state<NavigatorState>(find.byType(Navigator).first);

        Future<void> page(
          SignInBackend backend,
          Future<void> Function(AccountController c) body,
        ) async {
          final c = signInController(backend);
          nav.push(
            MaterialPageRoute<void>(
              builder: (_) =>
                  AccountScreen(controller: c, openUrl: (_) async => true),
            ),
          );
          await settle(t, 40);
          await body(c);
          TvIdle.reset();
          await settle(t, 3);
          c.cancelSignIn();
          for (var i = 0; i < 6; i++) {
            TvIdle.reset();
            await t.pump(const Duration(seconds: 1));
          }
          nav.pop();
          await settle(t, 10);
        }

        Future<void> google() async {
          await t.ensureVisible(_key('account-sign-in-google'));
          await settle(t, 3);
          await t.tap(_key('account-sign-in-google'));
          await settle(t, 40);
        }

        final first = SignInBackend();
        await page(first, (c) async {
          await _shot(t, 'signin-$name');
          await google();
          expect(_key('account-waiting'), findsOneWidget);
          await _shot(t, 'waiting-$name');
          // A phone and a tablet: back from the browser.
          if (ff == FormFactor.phone) {
            await t.ensureVisible(_key('account-open-browser'));
            await settle(t, 3);
            await t.tap(_key('account-open-browser'));
            await settle(t, 6);
            Scrollable.of(t.element(_key('account-waiting'))).position
                .jumpTo(0);
            await settle(t, 3);
            await _shot(t, 'opened-$name');
          }
          first.pollError = 'network';
          for (var i = 0; i < 4 && !c.reconnecting; i++) {
            TvIdle.reset();
            await t.pump(const Duration(seconds: 1));
          }
          expect(c.reconnecting, isTrue);
          await settle(t, 4);
          await _shot(t, 'waiting-net-$name');
        });
        final opening = SignInBackend()..gate = Completer();
        await page(opening, (c) async {
          await google();
          await _shot(t, 'opening-$name');
          opening.gate!.complete();
          await settle(t, 6);
        });
        for (final e in ['network', 'denied', 'expired', 'server']) {
          await page(SignInBackend(startError: e), (c) async {
            await google();
            await _shot(t, 'error-$e-$name');
          });
        }
        await page(SignInBackend(offered: AccountProvider.values.toSet()), (
          c,
        ) async {
          await _shot(t, 'both-$name');
        });
        // Where the marks will stand: grey boxes, not artwork. Not a look
        // to show anybody, a check of the room.
        SignInMarks.debugDraw = (file) => SizedBox.fromSize(
          size: file == SignInMarks.google
              ? const Size(20, 20)
              : const Size(56, 56),
          child: file == SignInMarks.google
              ? const ColoredBox(color: Color(0xFF808080))
              : const Padding(
                  padding: EdgeInsets.all(17),
                  child: ColoredBox(color: Color(0xFF808080)),
                ),
        );
        await page(SignInBackend(), (c) async {
          await _shot(t, 'room-for-marks-$name');
        });
        SignInMarks.debugDraw = null;
        await page(SignInBackend()..done = true, (c) async {
          await google();
          await t.pump(const Duration(seconds: 6));
          await settle(t, 6);
          expect(_key('account-signed-in'), findsOneWidget);
          await _shot(t, 'person-$name');
          await t.ensureVisible(_key('account-delete'));
          await settle(t, 6);
          await _shot(t, 'person-end-$name');
          await t.tap(_key('account-delete'));
          await settle(t, 14);
          await _shot(t, 'delete-$name');
          await t.tap(_key('account-delete-cancel'));
          await settle(t, 8);
        });

        // Where one finds it.
        nav.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: SettingsScreen()),
          ),
        );
        await settle(t, 20);
        expect(find.byType(AccountCard), findsOneWidget);
        await _shot(t, 'settings-$name');
        nav.pop();
        await settle(t, 8);
        final known = signInController(SignInBackend()..done = true);
        await t.runAsync(
          () => known.signIn(AccountProvider.google, (_) async => true),
        );
        debugSharedAccount = known;
        nav.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: SettingsScreen()),
          ),
        );
        await settle(t, 20);
        await _shot(t, 'settings-in-$name');
        nav.pop();
        await settle(t, 8);
        debugSharedAccount = signInController(SignInBackend());
        await settle(t, 8);
        nav.push(
          MaterialPageRoute<void>(
            builder: (_) => OnboardingScreen(
              onFinish: () {},
              initialStep: OnboardingStep.done,
            ),
          ),
        );
        await settle(t, 40);
        expect(_key('onboarding-account'), findsOneWidget);
        await _shot(t, 'first-run-$name');
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
      } finally {
        debugDisableShadows = true;
      }
    });
  }
}

// SPDX-License-Identifier: MPL-2.0
//
// The first pages of the app in glass and light (DSN-054): the first run,
// Home without films, who is watching, the PIN, the profile editor, «Just
// watch», the account, Kinolune+ and the achievements, on a phone
// (390×844), a tablet, a computer (1440×900) and a TV (1920×1080 pixels).
// The images go to $KINOLUNE_SCREENSHOTS_DIR when it is set, without it only
// the walk through the pages is checked. The glass needs Impeller:
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots \
//     flutter test --enable-impeller test/start_screenshots_test.dart

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/account/account_screen.dart';
import 'package:kinolune/achievements/achievements_ui.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/plus/plus_entitlements.dart';
import 'package:kinolune/plus/plus_paywall.dart';
import 'package:kinolune/plus/plus_purchase_controller.dart';
import 'package:kinolune/profiles/profiles_screen.dart';
import 'package:kinolune/screens/onboarding_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/image_cache_control.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/discovery.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/plus/plus_store.dart';
import 'package:kinolune/widgets/kinolune_plus.dart';
import 'package:kinolune/widgets/tv_idle.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';
import 'package:pa_player/testing.dart';
import 'package:pa_purchases/pa_purchases.dart';

import 'support/test_app.dart';

const _targets = <(String, FormFactor, Size, double)>[
  ('phone', FormFactor.phone, Size(390, 844), 2),
  ('desktop', FormFactor.desktop, Size(1440, 900), 1),
  ('tablet', FormFactor.phone, Size(834, 1112), 1.5),
  ('tv', FormFactor.tv, Size(960, 540), 2),
];

const _found = [
  DiscoveredSource(
    type: SourceType.dlna,
    name: 'Living-room TV box',
    host: '192.168.1.40',
    port: 8200,
    url: 'http://192.168.1.40:8200/rootDesc.xml',
    stableName: 'uuid:4d696e69-444c-164e-9d41-b827eb000001',
  ),
  DiscoveredSource(
    type: SourceType.smb,
    name: 'Study PC',
    host: '192.168.1.31',
    url: 'smb://192.168.1.31/',
    stableName: 'STUDY-PC',
  ),
];

/// A device that has just been unpacked.
Future<AppServices> _fresh({
  SourceDiscovery discovery = const StaticSourceDiscovery(_found),
  bool paired = false,
  Preferences? preferences,
  String locale = 'ru',
  FakeLibrary? lib,
}) async {
  final library =
      lib ?? FakeLibrary(scanStepDelay: Duration.zero, openFilms: true);
  final s = AppServices(
    library: library,
    secureStore: MemorySecureStore(),
    preferences: preferences ?? MemoryPreferences(),
    playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    sourceManager: FakeSourceManager(library),
    discovery: discovery,
    sync: paired
        ? FakeDeviceSync.demo()
        : FakeDeviceSync(id: 'kdemo-new', name: 'New device'),
    clock: () => demoNow,
    imageCache: demoImageCache(),
  );
  await s.init();
  await s.setLocale(Locale(locale));
  return s;
}

/// A server that lets nobody in.
class _Refused extends FakeLibrary {
  @override
  Stream<ScanProgress> scan({String? sourceId}) async* {
    yield ScanProgress(
      phase: ScanPhase.connecting,
      sourceId: sourceId,
      error: 'NAS: authentication failed: /: the server requires a password',
    );
    yield ScanProgress(phase: ScanPhase.done, sourceId: sourceId);
  }
}

/// Real time for decoders and the light, a few rounds.
Future<void> _load(WidgetTester t) async {
  await precacheScreen(t);
  for (var i = 0; i < 4; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await settle(t, 4);
  }
}

Future<void> _shot(WidgetTester t, String name) async {
  await _load(t);
  // The page as it is under the hand, not after a while without the remote.
  TvIdle.reset();
  await settle(t, 6);
  await capture(t, name);
}

Future<void> _done(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

Finder _key(String k) => find.byKey(ValueKey(k));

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
    resetImageCache();
  });
  tearDown(() => PaAmbientLight.forceMode = PaAmbientMode.off);

  /// Real soft shadows: the test renderer draws them as hard shapes.
  void film(String name, Future<void> Function(WidgetTester t) body) =>
      testWidgets(name, (t) async {
        debugDisableShadows = false;
        try {
          await body(t);
        } finally {
          debugDisableShadows = true;
        }
      });

  _hard(film);

  for (final (name, ff, size, dpr) in _targets) {
    film('first run, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(testApp(await _fresh(), formFactor: ff));
      await settle(t, 20);
      expect(find.byType(OnboardingScreen), findsOneWidget);
      await _shot(t, 'welcome-$name');
      await t.tap(_key('onboarding-language'));
      await settle(t, 10);
      await _shot(t, 'welcome-language-$name');
      await t.tap(_key('onboarding-language-ru'));
      await settle(t, 10);
      await t.tap(_key('onboarding-next'));
      await settle(t, 14);
      await _shot(t, 'sources-$name');
      await t.tap(_key('onboarding-add-dlna-192.168.1.40'));
      await settle(t, 20);
      await _shot(t, 'sources-added-$name');
      await t.tap(_key('onboarding-next'));
      await settle(t, 14);
      await _shot(t, 'done-$name');
      await _done(t);
    });

    film('first run, nothing found, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(
          await _fresh(discovery: const StaticSourceDiscovery([])),
          formFactor: ff,
        ),
      );
      await settle(t, 20);
      await t.tap(_key('onboarding-next'));
      await settle(t, 14);
      await _shot(t, 'sources-none-$name');
      await t.tap(_key('onboarding-next'));
      await settle(t, 14);
      await _shot(t, 'done-later-$name');
      await _done(t);
    });

    film('first run, a source that failed, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(await _fresh(lib: _Refused()), formFactor: ff),
      );
      await settle(t, 20);
      await t.tap(_key('onboarding-next'));
      await settle(t, 14);
      await t.tap(_key('onboarding-add-dlna-192.168.1.40'));
      await settle(t, 20);
      await _shot(t, 'sources-failed-$name');
      await _done(t);
    });

    film('home without films, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      final prefs = MemoryPreferences()
        ..values[Preferences.onboardingDone] = 'true';
      await t.pumpWidget(
        testApp(await _fresh(preferences: prefs), formFactor: ff),
      );
      await settle(t, 20);
      expect(find.byType(AppShell), findsOneWidget);
      if (ff == FormFactor.tv) {
        await pressKey(t, LogicalKeyboardKey.arrowDown);
      }
      await _shot(t, 'home-empty-$name');
      await _done(t);
    });

    film('home without films, streams are live, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      final services = await demoServices(empty: true);
      await services.setLocale(const Locale('ru'));
      await services.setShowTwitch(true);
      await t.pumpWidget(testApp(services, formFactor: ff));
      await settle(t, 20);
      if (_key('onboarding-skip').evaluate().isNotEmpty) {
        await t.tap(_key('onboarding-skip'));
        await settle(t, 20);
      }
      await _shot(t, 'home-empty-live-$name');
      await _done(t);
    });

    film('who is watching, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(testApp(await _family(picker: true), formFactor: ff));
      await settle(t, 20);
      expect(_key('profile-picker-start'), findsOneWidget);
      await _shot(t, 'who-$name');
      if (ff == FormFactor.tv) {
        await pressKey(t, LogicalKeyboardKey.arrowLeft);
        await settle(t, 6);
        await _shot(t, 'who-next-$name');
        await pressKey(t, LogicalKeyboardKey.arrowRight);
        await settle(t, 6);
      }
      await t.tap(_key('profile-pick-1'));
      await settle(t, 10);
      for (final digit in ['9', '8', '7']) {
        await t.tap(_key('pin-key-$digit'));
        await settle(t, 4);
      }
      await _shot(t, 'pin-$name');
      await t.tap(_key('pin-key-0'));
      await settle(t, 2);
      await t.tap(_key('pin-key-ok'));
      await settle(t, 12);
      expect(_key('pin-error'), findsOneWidget);
      await _shot(t, 'pin-wrong-$name');
      for (var i = 0; i < 4; i++) {
        for (final digit in '9870'.split('')) {
          await t.tap(_key('pin-key-$digit'));
          await settle(t, 1);
        }
        await t.tap(_key('pin-key-ok'));
        await settle(t, 6);
      }
      await _shot(t, 'pin-locked-$name');
      await _done(t);
    });

    film('the app lock and the profile editor, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      final s = await _family(lock: true);
      await t.pumpWidget(testApp(s, formFactor: ff));
      await settle(t, 20);
      expect(_key('profiles-app-lock'), findsOneWidget);
      await _shot(t, 'app-lock-$name');
      for (final digit in '1234'.split('')) {
        await t.tap(_key('pin-key-$digit'));
        await settle(t, 1);
      }
      await t.tap(_key('pin-key-ok'));
      await settle(t, 20);
      final nav = _nav(t);
      nav.push(MaterialPageRoute<void>(builder: (_) => const ProfilesScreen()));
      await settle(t, 16);
      await _shot(t, 'profiles-$name');
      final mia = s.profileControl.all.firstWhere((p) => p.isKid);
      nav.push(
        MaterialPageRoute<void>(
          builder: (_) => ProfileEditorScreen(profile: mia),
        ),
      );
      await settle(t, 16);
      await _shot(t, 'editor-$name');
      await t.scrollUntilVisible(
        _key('profile-limits-more'),
        200,
        scrollable: find
            .descendant(
              of: _key('profile-editor'),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await t.ensureVisible(_key('profile-limits-more'));
      await settle(t, 8);
      await _shot(t, 'editor-limits-$name');
      nav.pop();
      await settle(t, 8);
      // A new child sees nothing until a folder is chosen: that is said.
      nav.push(
        MaterialPageRoute<void>(
          builder: (_) => const ProfileEditorScreen(kid: true),
        ),
      );
      await settle(t, 16);
      await t.scrollUntilVisible(
        _key('profile-add-folder'),
        200,
        scrollable: find
            .descendant(
              of: _key('profile-editor'),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await t.ensureVisible(_key('profile-add-folder'));
      await settle(t, 8);
      await _shot(t, 'editor-new-kid-$name');
      await t.tap(_key('profile-add-folder'));
      await settle(t, 12);
      await _shot(t, 'folder-picker-$name');
      final source = find.byWidgetPredicate(
        (w) => '${w.key}'.contains('profile-folder-source-'),
      );
      // The only one opens by itself.
      if (source.evaluate().isNotEmpty) await t.tap(source.first);
      await settle(t, 12);
      await _shot(t, 'folder-picker-inside-$name');
      await t.tap(_key('profile-folder-choose'));
      await settle(t, 12);
      await _shot(t, 'editor-new-kid-chosen-$name');
      await _done(t);
    });

    film('just watch, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(await _family(justWatch: true), formFactor: ff),
      );
      await settle(t, 20);
      expect(_key('just-watch-screen'), findsOneWidget);
      await _shot(t, 'just-watch-$name');
      await _done(t);
    });

    film('the account and Kinolune+, $name', (t) async {
      debugKinolunePlusLaunched = true;
      addTearDown(() => debugKinolunePlusLaunched = null);
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(testApp(await _family(), formFactor: ff));
      await settle(t, 20);
      final nav = _nav(t);
      final account = AccountController(
        backend: _Account(),
        store: MemorySecureStore(),
        entitlements: MemoryEntitlements(),
      );
      nav.push(
        MaterialPageRoute<void>(
          builder: (_) => AccountScreen(
            controller: account,
            openUrl: (_) async => true,
            subscribe: () {},
            giftCodes: true,
          ),
        ),
      );
      await settle(t, 16);
      await _shot(t, 'account-out-$name');
      await t.ensureVisible(_key('account-sign-in-google'));
      await settle(t, 3);
      await t.tap(_key('account-sign-in-google'));
      await settle(t, 60);
      expect(_key('account-signed-in'), findsOneWidget);
      await _shot(t, 'account-$name');
      await t.tap(_key('account-gift'));
      await settle(t, 12);
      await _shot(t, 'account-gift-$name');
      Navigator.of(t.element(_key('account-gift-dialog'))).pop();
      await settle(t, 8);
      await t.scrollUntilVisible(
        _key('account-delete'),
        200,
        scrollable: find
            .descendant(
              of: find.byType(AccountScreen),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await t.ensureVisible(_key('account-delete'));
      await settle(t, 6);
      await t.tap(_key('account-delete'));
      await settle(t, 12);
      await _shot(t, 'account-delete-$name');
      await t.tap(_key('account-delete-cancel'));
      await settle(t, 8);
      nav
        ..pop()
        ..push(
          MaterialPageRoute<void>(
            builder: (_) => PlusPaywall(
              controller: PlusPurchaseController(
                backend: FakePurchaseBackend(clock: () => demoNow),
                entitlements: PlusEntitlements(clock: () => demoNow),
              ),
            ),
          ),
        );
      await settle(t, 24);
      await _shot(t, 'plus-$name');
      await _done(t);
    });

    film('the account waits, is blocked; Kinolune+ loads, fails, is there, '
        '$name', (t) async {
      debugKinolunePlusLaunched = true;
      addTearDown(() => debugKinolunePlusLaunched = null);
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(testApp(await _family(), formFactor: ff));
      await settle(t, 20);
      final nav = _nav(t);
      Future<void> account(_Account backend, String shot) async {
        final c = AccountController(
          backend: backend,
          store: MemorySecureStore(),
          entitlements: MemoryEntitlements(),
        );
        nav.push(
          MaterialPageRoute<void>(
            builder: (_) =>
                AccountScreen(controller: c, openUrl: (_) async => true),
          ),
        );
        await settle(t, 16);
        await t.ensureVisible(_key('account-sign-in-google'));
        await settle(t, 3);
        await t.tap(_key('account-sign-in-google'));
        await settle(t, 60);
        await _shot(t, '$shot-$name');
        if (backend.waits) {
          expect(_key('account-waiting'), findsOneWidget);
          c.cancelSignIn();
          await t.pump(const Duration(seconds: 6));
        }
        nav.pop();
        await settle(t, 10);
      }

      await account(_Account(waits: true), 'account-waiting');
      await account(
        _Account(
          ban: const AccountBan(
            reason: 'возврат платежа',
            cancelInStore: ['app_store'],
          ),
        ),
        'account-banned',
      );

      Future<void> plus(PurchaseBackend backend, String shot) async {
        nav.push(
          MaterialPageRoute<void>(
            builder: (_) => PlusPaywall(
              controller: PlusPurchaseController(
                backend: backend,
                entitlements: PlusEntitlements(clock: () => demoNow),
              ),
            ),
          ),
        );
        await settle(t, 24);
        await _shot(t, '$shot-$name');
        nav.pop();
        await settle(t, 10);
      }

      final slow = _SlowStore();
      await plus(slow, 'plus-loading');
      slow.gate.complete();
      await settle(t, 4);
      await plus(
        FakePurchaseBackend(clock: () => demoNow)
          ..plansError = const PurchaseException(PurchaseErrorKind.network),
        'plus-failed',
      );
      await plus(
        FakePurchaseBackend(
          clock: () => demoNow,
          status: PlusStatus(
            active: true,
            expiresAt: demoNow.add(const Duration(days: 200)),
            willRenew: true,
          ),
        ),
        'plus-active',
      );
      await _done(t);
    });

    film('achievements, $name', (t) async {
      debugKinolunePlusLaunched = true;
      debugPlusBillingFactory = () => FakePurchaseBackend(clock: () => demoNow);
      plusEntitlements.value = PlusGrant(
        source: PlusGrantSource.store,
        features: kPlusFeatures.toSet(),
      );
      addTearDown(() {
        debugKinolunePlusLaunched = null;
        debugPlusBillingFactory = null;
        plusEntitlements.value = PlusGrant.none;
      });
      setSurface(t, size, dpr: dpr);
      final s = await _family(achievements: true);
      final library = s.library as FakeLibrary..achievementList = _awards;
      await t.pumpWidget(testApp(s, formFactor: ff));
      await settle(t, 20);
      _nav(t).push(
        MaterialPageRoute<void>(builder: (_) => const AchievementsScreen()),
      );
      await settle(t, 16);
      await _shot(t, 'achievements-$name');
      plusEntitlements.value = PlusGrant.none;
      library.achievementList = [..._awards];
      _nav(t).pop();
      await settle(t, 8);
      _nav(t).push(
        MaterialPageRoute<void>(builder: (_) => const AchievementsScreen()),
      );
      await settle(t, 24);
      await _shot(t, 'achievements-locked-$name');
      await _done(t);
    });
  }
}

/// The same pages where it is tight or quiet.
void _hard(
  void Function(String name, Future<void> Function(WidgetTester t) body) film,
) {
  Future<void> walk(WidgetTester t, String name, AppServices s) async {
    await _shot(t, '$name-welcome');
    await t.ensureVisible(_key('onboarding-next'));
    await settle(t, 3);
    await t.tap(_key('onboarding-next'));
    await settle(t, 14);
    await _shot(t, '$name-sources');
    await t.tap(_key('onboarding-next'));
    await settle(t, 14);
    await _shot(t, '$name-done');
    expect(t.takeException(), isNull);
  }

  for (final (name, ff, size, scale, locale) in const [
    ('narrow-uk', FormFactor.phone, Size(320, 640), 1.0, 'uk'),
    ('large-uk', FormFactor.phone, Size(390, 844), 2.0, 'uk'),
    ('side-en', FormFactor.phone, Size(844, 390), 1.0, 'en'),
    ('window-ru', FormFactor.desktop, Size(700, 620), 1.0, 'ru'),
    ('large-tv-ru', FormFactor.tv, Size(960, 540), 1.5, 'ru'),
  ]) {
    film('first run, $name', (t) async {
      setSurface(t, size, dpr: 2);
      t.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final s = await _fresh(locale: locale);
      await t.pumpWidget(testApp(s, formFactor: ff));
      await settle(t, 20);
      await walk(t, name, s);
      await _done(t);
    });

    film('home, people and Kinolune+, $name', (t) async {
      setSurface(t, size, dpr: 2);
      t.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final prefs = MemoryPreferences()
        ..values[Preferences.onboardingDone] = 'true';
      await t.pumpWidget(
        testApp(
          await _fresh(preferences: prefs, locale: locale),
          formFactor: ff,
        ),
      );
      await settle(t, 20);
      await _shot(t, '$name-home');
      await _done(t);
      final s = await _family(picker: true);
      await s.setLocale(Locale(locale));
      await t.pumpWidget(testApp(s, formFactor: ff));
      await settle(t, 20);
      await _shot(t, '$name-who');
      await t.ensureVisible(_key('profile-pick-1'));
      await settle(t, 3);
      await t.tap(_key('profile-pick-1'));
      await settle(t, 10);
      await _shot(t, '$name-pin');
      await _done(t);
      final again = await _family();
      await again.setLocale(Locale(locale));
      await t.pumpWidget(testApp(again, formFactor: ff));
      await settle(t, 16);
      _nav(t).push(
        MaterialPageRoute<void>(
          builder: (_) => PlusPaywall(
            controller: PlusPurchaseController(
              backend: FakePurchaseBackend(clock: () => demoNow),
              entitlements: PlusEntitlements(clock: () => demoNow),
            ),
          ),
        ),
      );
      await settle(t, 24);
      await _shot(t, '$name-plus');
      expect(t.takeException(), isNull);
      final c = AccountController(
        backend: _Account(waits: true),
        store: MemorySecureStore(),
        entitlements: MemoryEntitlements(),
      );
      _nav(t)
        ..pop()
        ..push(
          MaterialPageRoute<void>(
            builder: (_) =>
                AccountScreen(controller: c, openUrl: (_) async => true),
          ),
        );
      await settle(t, 16);
      await t.ensureVisible(_key('account-sign-in-google'));
      await settle(t, 3);
      await t.tap(_key('account-sign-in-google'));
      await settle(t, 60);
      await _shot(t, '$name-account-waiting');
      expect(t.takeException(), isNull);
      c.cancelSignIn();
      await t.pump(const Duration(seconds: 6));
      await _done(t);
    });
  }

  for (final (name, ff, size, scale, locale) in const [
    ('narrow-uk', FormFactor.phone, Size(320, 640), 1.0, 'uk'),
    ('large-uk', FormFactor.phone, Size(390, 844), 2.0, 'uk'),
    ('side-en', FormFactor.phone, Size(844, 390), 1.0, 'en'),
    ('large-tv-ru', FormFactor.tv, Size(960, 540), 1.5, 'ru'),
  ]) {
    film('nothing found and a new child, $name', (t) async {
      setSurface(t, size, dpr: 2);
      t.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await t.pumpWidget(
        testApp(
          await _fresh(
            locale: locale,
            discovery: const StaticSourceDiscovery([]),
          ),
          formFactor: ff,
        ),
      );
      await settle(t, 20);
      await t.ensureVisible(_key('onboarding-next'));
      await settle(t, 3);
      await t.tap(_key('onboarding-next'));
      await settle(t, 14);
      await _shot(t, '$name-sources-none');
      expect(t.takeException(), isNull);
      await _done(t);
      final s = await _family();
      await s.setLocale(Locale(locale));
      await t.pumpWidget(testApp(s, formFactor: ff));
      await settle(t, 16);
      _nav(t).push(
        MaterialPageRoute<void>(
          builder: (_) => const ProfileEditorScreen(kid: true),
        ),
      );
      await settle(t, 16);
      await t.scrollUntilVisible(
        _key('profile-add-folder'),
        200,
        scrollable: find
            .descendant(
              of: _key('profile-editor'),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await t.ensureVisible(_key('profile-add-folder'));
      await settle(t, 6);
      await _shot(t, '$name-new-kid');
      await t.tap(_key('profile-add-folder'));
      await settle(t, 12);
      await _shot(t, '$name-folder-picker');
      expect(t.takeException(), isNull);
      await _done(t);
    });
  }

  film('first run on a weak TV', (t) async {
    PaAmbientLight.forceMode = null;
    setSurface(t, const Size(960, 540), dpr: 2);
    final s = await _fresh();
    await t.pumpWidget(
      testApp(
        s,
        formFactor: FormFactor.tv,
        performance: PaPerformanceProfile.reduced,
      ),
    );
    await settle(t, 20);
    await walk(t, 'weak-tv', s);
    await _done(t);
  });

  film('first run with less transparency and motion', (t) async {
    PaAmbientLight.forceMode = null;
    t.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(
          disableAnimations: true,
          highContrast: true,
        );
    addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
    setSurface(t, const Size(1440, 900));
    final s = await _fresh();
    await t.pumpWidget(testApp(s));
    await settle(t, 20);
    await walk(t, 'quiet-desktop', s);
    await _done(t);
  });

  // The moon on its way from the hello to the search and to the films.
  for (final (name, ff, size) in const [
    ('phone', FormFactor.phone, Size(390, 844)),
    ('desktop', FormFactor.desktop, Size(1440, 900)),
  ]) {
    film('the moon travels, $name', (t) async {
      setSurface(t, size);
      final s = await _fresh();
      await t.pumpWidget(testApp(s, formFactor: ff));
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(milliseconds: 260));
        await _frame(t, 'strip-rise-$name/$i');
      }
      await settle(t, 10);
      await t.tap(_key('onboarding-next'));
      for (var i = 0; i < 8; i++) {
        await t.pump(Duration(milliseconds: i == 0 ? 0 : 100));
        await _frame(t, 'strip-step-$name/$i');
      }
      await settle(t, 10);
      await t.tap(_key('onboarding-add-dlna-192.168.1.40'));
      await settle(t, 20);
      await _load(t);
      await t.tap(_key('onboarding-next'));
      for (var i = 0; i < 8; i++) {
        await t.pump(Duration(milliseconds: i == 0 ? 0 : 110));
        await _frame(t, 'strip-films-$name/$i');
      }
      await _done(t);
    });
  }
}

/// One frame as it is now, without letting time pass.
Future<void> _frame(WidgetTester t, String name) async {
  final dir = Platform.environment['KINOLUNE_SCREENSHOTS_DIR'] ?? '';
  if (dir.isEmpty) return;
  final boundary =
      screenshotKey.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
  final bytes = await t.runAsync(() async {
    final image = await boundary.toImage();
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  });
  File('$dir/$name.png')
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(bytes!);
}

NavigatorState _nav(WidgetTester t) =>
    t.state<NavigatorState>(find.byType(Navigator).first);

/// Three people with the demo library and the open films.
Future<AppServices> _family({
  bool picker = false,
  bool lock = false,
  bool justWatch = false,
  bool achievements = false,
}) async {
  final prefs = MemoryPreferences();
  if (!picker) prefs.values[Preferences.profilesPickerOnStart] = 'false';
  if (lock) prefs.values[Preferences.profilesAppLock] = 'true';
  if (justWatch) {
    prefs.values[Preferences.profileJustWatch('p-sam')] = 'true';
  }
  if (achievements) {
    prefs.values[Preferences.experimentalAchievements] = 'true';
  }
  final library = FakeLibrary.demo(
    scanStepDelay: Duration.zero,
    openFilms: true,
  );
  final s = await demoServices(
    library: library,
    preferences: prefs,
    profiles: FakeProfiles.demo(kidActive: picker),
  );
  await s.setLocale(const Locale('ru'));
  if (justWatch) {
    final c = s.profileControl;
    await c.switchTo(c.all.firstWhere((p) => p.name == 'Sam'));
  }
  return s;
}

/// A store that has not answered yet.
class _SlowStore extends FakePurchaseBackend {
  final gate = Completer<void>();

  @override
  Future<List<PlusPlan>> plans() async {
    await gate.future;
    return super.plans();
  }
}

/// An account service that knows one person.
class _Account implements AccountBackend {
  _Account({this.waits = false, this.ban});

  /// The user is still in the browser.
  final bool waits;
  final AccountBan? ban;

  CloudAccount get _me => CloudAccount(
    id: 'acc-1',
    provider: AccountProvider.apple,
    email: 'hidden@privaterelay.example',
    ban: ban,
  );

  @override
  Future<BrowserSignIn> startBrowserSignIn(AccountProvider p) async =>
      BrowserSignIn(
        requestId: 'r',
        url: Uri.parse('https://accounts.example.org/r'),
        interval: waits ? const Duration(seconds: 5) : Duration.zero,
        userCode: waits ? 'BCDF-GHJK' : null,
      );

  @override
  Future<AccountSession?> pollBrowserSignIn(BrowserSignIn r) async =>
      waits ? null : AccountSession(token: 't', account: _me);

  @override
  Future<CloudAccount> account(String token) async => _me;

  @override
  Future<AccountSubscription> subscription(
    String token, {
    RequestProver? prove,
  }) async => const AccountSubscription();

  @override
  dynamic noSuchMethod(Invocation i) =>
      throw const AccountException('not_configured');
}

Achievement _award(
  String id,
  String title,
  String text, {
  String icon = 'film',
  AchievementLevel level = AchievementLevel.common,
  DateTime? at,
  int have = 0,
  int need = 1,
  bool hidden = false,
}) => Achievement(
  id: id,
  icon: icon,
  title: title,
  text: text,
  level: level,
  unlockedAt: at,
  have: have,
  need: need,
  hidden: hidden,
  ladder: null,
);

final _awards = [
  _award('a', 'Гаснет свет', 'Досмотреть первый фильм', at: demoNow),
  _award(
    'b',
    'Ночной сеанс',
    'Начать фильм после полуночи',
    icon: 'moon',
    level: AchievementLevel.rare,
    at: demoNow,
  ),
  _award(
    'c',
    'Вокруг света',
    'Фильмы из десяти стран',
    icon: 'globe',
    level: AchievementLevel.uncommon,
    at: demoNow,
  ),
  _award(
    'd',
    'Сто вечеров',
    'Сто дней с фильмом',
    icon: 'calendar',
    level: AchievementLevel.legendary,
    at: demoNow,
  ),
  _award(
    'e',
    'На одном дыхании',
    'Сезон за выходные',
    icon: 'sofa',
    level: AchievementLevel.epic,
    at: demoNow,
  ),
  _award('f', 'Киноман', 'Посмотреть десять фильмов', have: 7, need: 10),
  _award(
    'g',
    'Синефил',
    'Посмотреть пятьдесят фильмов',
    icon: 'tickets',
    level: AchievementLevel.uncommon,
    have: 7,
    need: 50,
  ),
  _award(
    'h',
    'Время вспять',
    'Пересмотреть любимый фильм',
    icon: 'return',
    level: AchievementLevel.rare,
  ),
  _award('i', 'Тайна', 'Тайна', hidden: true, level: AchievementLevel.epic),
];

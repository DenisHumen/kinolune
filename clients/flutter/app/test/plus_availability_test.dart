// SPDX-License-Identifier: MPL-2.0
//
// SUB-035 (ADR-0233): Kinolune+ payment modes and the remote sale switch.
// Kinolune+ is on sale only with an account backend that fits the build's
// mode AND the signed remote flag `plus.enabled`; the flag stops sales but
// never takes away what was paid for. Checked on phone, desktop and TV.
//   flutter test test/plus_availability_test.dart

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/endpoints.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/plus/plus_availability.dart';
import 'package:kinolune/plus/plus_store.dart';
import 'package:kinolune/screens/settings_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/kinolune_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_purchases/pa_purchases.dart';

import 'support/test_app.dart';

const _backend = KinoluneEndpoints.api;

final _account = find.byKey(const ValueKey('kinolune-plus-account'));
final _badge = find.byKey(const ValueKey('kinolune-plus-badge'));
final _sandbox = find.byKey(const ValueKey('kinolune-plus-sandbox'));
final _open = find.byKey(const ValueKey('kinolune-plus-open'));
final _get = find.byKey(const ValueKey('kinolune-plus-get'));

PlusAvailability _availability({
  String url = _backend,
  bool remote = false,
  PlusMode mode = PlusMode.sandbox,
}) => PlusAvailability(mode: mode, accountUrl: url, remoteEnabled: remote);

Widget _host(Widget child) => MaterialApp(
  locale: const Locale('ru'),
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: kLocalizationsDelegates,
  home: Scaffold(body: child),
);

void _active(DateTime until) => plusEntitlements.applyStore(
  PlusStatus(active: true, expiresAt: until, productId: 'plus_annual'),
);

void main() {
  final original = plusAvailability;
  tearDown(() {
    plusAvailability = original;
    debugKinolunePlusLaunched = null;
    debugPlusBillingFactory = null;
    plusEntitlements.clear();
  });

  group('mode', () {
    test('sandbox unless the build says exactly "live"', () {
      expect(plusModeOf(''), PlusMode.sandbox);
      expect(plusModeOf('sandbox'), PlusMode.sandbox);
      expect(plusModeOf('live'), PlusMode.live);
      expect(plusModeOf(' live '), PlusMode.live);
      expect(plusModeOf('LIVE'), PlusMode.sandbox);
      expect(plusModeOf('production'), PlusMode.sandbox);
    });

    test('this test build is sandbox and sells nothing', () {
      expect(plusModeOf(kPlusModeDefine), PlusMode.sandbox);
      expect(original.mode, PlusMode.sandbox);
      expect(original.selling, isFalse);
      expect(original.remoteEnabled, isFalse);
    });

    test('a sandbox build may use a test backend and test store keys', () {
      expect(
        plusConfigProblems(
          mode: PlusMode.sandbox,
          accountUrl: 'http://127.0.0.1:8080',
          billing: const StoreBillingConfig(appleApiKey: 'test_abc'),
          releaseBuild: false,
        ),
        isEmpty,
      );
      expect(
        plusConfigProblems(mode: PlusMode.sandbox, accountUrl: ''),
        isEmpty,
      );
    });

    test('a live build needs a release build, our backend, real keys', () {
      expect(
        plusConfigProblems(
          mode: PlusMode.live,
          accountUrl: _backend,
          billing: const StoreBillingConfig(
            appleApiKey: 'appl_x',
            googleApiKey: 'goog_x',
          ),
          releaseBuild: true,
          modeDefine: 'live',
        ),
        isEmpty,
      );
      List<String> live({
        String url = _backend,
        String apple = 'appl_x',
        bool release = true,
      }) => plusConfigProblems(
        mode: PlusMode.live,
        accountUrl: url,
        billing: StoreBillingConfig(appleApiKey: apple),
        releaseBuild: release,
        modeDefine: 'live',
      );
      expect(live(release: false), isNotEmpty);
      expect(live(url: 'http://127.0.0.1:8080'), isNotEmpty);
      expect(live(url: 'https://example.org'), isNotEmpty);
      expect(live(url: ''), isNotEmpty);
      expect(live(apple: 'test_abc'), isNotEmpty);
    });

    test('a typo in the mode or an insecure backend turns Kinolune+ off', () {
      expect(
        plusConfigProblems(
          mode: PlusMode.sandbox,
          accountUrl: _backend,
          modeDefine: 'production',
        ),
        isNotEmpty,
      );
      final problems = plusConfigProblems(
        mode: PlusMode.sandbox,
        accountUrl: 'http://example.org',
      );
      expect(problems, isNotEmpty);
      final a = PlusAvailability(
        mode: PlusMode.sandbox,
        accountUrl: 'http://example.org',
        problems: problems,
        remoteEnabled: true,
      );
      expect(a.backendConfigured, isFalse);
      expect(a.selling, isFalse);
      expect(a.active, isFalse);
    });
  });

  group('availability', () {
    test('on sale only with a backend and the remote flag', () {
      expect(_availability(url: '', remote: true).selling, isFalse);
      expect(_availability(remote: false).selling, isFalse);
      expect(_availability(remote: true).selling, isTrue);
    });

    test('the remote flag never turns entitlements off', () {
      final a = _availability(remote: true);
      expect(a.active, isTrue);
      a.remoteEnabled = false;
      expect(a.selling, isFalse);
      expect(a.active, isTrue);
      expect(_availability(url: '').active, isFalse);
    });

    test('a change of the flag notifies once', () {
      final a = _availability();
      var calls = 0;
      a.addListener(() => calls++);
      a.remoteEnabled = true;
      a.remoteEnabled = true;
      a.remoteEnabled = false;
      expect(calls, 2);
    });

    test('kill-switch: a paid user keeps the features', () {
      plusAvailability = _availability(remote: true);
      _active(DateTime.now().add(const Duration(days: 30)));
      expect(kinolunePlusAllows('remote_relay'), isTrue);
      plusAvailability.remoteEnabled = false;
      expect(kinolunePlusLaunched, isFalse);
      expect(kinolunePlusActive, isTrue);
      expect(kinolunePlusAllows('remote_relay'), isTrue);
      expect(kinolunePlusAllows('cloud_sync'), isTrue);
    });

    test('without a backend nothing is allowed, even with a grant', () {
      plusAvailability = _availability(url: '', remote: true);
      _active(DateTime.now().add(const Duration(days: 30)));
      expect(kinolunePlusAllows('remote_relay'), isFalse);
    });
  });

  group('account place', () {
    testWidgets('on sale: account, badge, sandbox note', (t) async {
      plusAvailability = _availability(remote: true);
      await t.pumpWidget(
        _host(
          const Column(
            children: [KinolunePlusBadge(), KinolunePlusAccountSlot()],
          ),
        ),
      );
      expect(_account, findsOneWidget);
      expect(_badge, findsWidgets);
      expect(_sandbox, findsOneWidget);
      expect(
        find.text('Тестовый режим: деньги не списываются.'),
        findsOneWidget,
      );
    });

    testWidgets('a live build shows no test-mode note', (t) async {
      plusAvailability = _availability(remote: true, mode: PlusMode.live);
      await t.pumpWidget(_host(const KinolunePlusAccountSlot()));
      expect(_account, findsOneWidget);
      expect(_sandbox, findsNothing);
    });

    testWidgets('no backend: nothing, whatever the flag says', (t) async {
      plusAvailability = _availability(url: '', remote: true);
      await t.pumpWidget(
        _host(
          const Column(
            children: [KinolunePlusBadge(), KinolunePlusAccountSlot()],
          ),
        ),
      );
      expect(_account, findsNothing);
      expect(_badge, findsNothing);
    });

    testWidgets('the kill-switch hides selling at once, without a restart', (
      t,
    ) async {
      plusAvailability = _availability(remote: true);
      debugPlusBillingFactory = () => null;
      await t.pumpWidget(
        _host(
          const Column(
            children: [KinolunePlusBadge(), KinolunePlusAccountSlot()],
          ),
        ),
      );
      expect(_account, findsOneWidget);

      plusAvailability.remoteEnabled = false;
      await t.pump();
      expect(_account, findsNothing);
      expect(_badge, findsNothing);
      expect(_sandbox, findsNothing);

      plusAvailability.remoteEnabled = true;
      await t.pump();
      expect(_account, findsOneWidget);
    });

    testWidgets('kill-switch with a subscription: account stays, no buying', (
      t,
    ) async {
      plusAvailability = _availability(remote: false);
      _active(DateTime.now().add(const Duration(days: 30)));
      await t.pumpWidget(
        _host(
          const Column(
            children: [KinolunePlusBadge(), KinolunePlusAccountSlot()],
          ),
        ),
      );
      expect(_account, findsOneWidget);
      expect(_open, findsNothing);
      expect(_get, findsNothing);
      expect(_sandbox, findsNothing);
      expect(_badge, findsNothing);
      expect(plusEntitlements.allows('cloud_sync'), isTrue);

      // The subscription ends: the place goes away with it.
      plusEntitlements.clear();
      await t.pump();
      expect(_account, findsNothing);
    });
  });

  group('Settings on every form factor', () {
    for (final (name, factor, size) in [
      ('phone', FormFactor.phone, const Size(390, 844)),
      ('desktop', FormFactor.desktop, const Size(1280, 800)),
      ('TV', FormFactor.tv, const Size(1920, 1080)),
    ]) {
      testWidgets('$name: shown on sale, hidden by the kill-switch', (t) async {
        setSurface(t, size);
        plusAvailability = _availability(remote: true);
        debugPlusBillingFactory = () => null;
        final s = await demoServices();
        await t.pumpWidget(
          testApp(s, formFactor: factor, section: Section.settings),
        );
        await settle(t, 8);
        expect(find.byType(SettingsScreen), findsOneWidget);
        expect(_account, findsOneWidget);

        plusAvailability.remoteEnabled = false;
        await settle(t, 2);
        expect(_account, findsNothing);
        expect(_open, findsNothing);
        expect(_get, findsNothing);
        expect(find.textContaining('Kinolune+'), findsNothing);

        _active(DateTime.now().add(const Duration(days: 30)));
        await settle(t, 2);
        expect(_account, findsOneWidget);
        expect(_open, findsNothing);
        expect(_get, findsNothing);
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
      });
    }
  });
}

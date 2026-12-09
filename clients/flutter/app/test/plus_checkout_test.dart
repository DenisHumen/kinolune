// SPDX-License-Identifier: MPL-2.0
// SUB-010 (ADR-0218): the full build opens the site's Paddle checkout with a
// one-time account-link token; the store build has neither the link nor the
// button (ADR-0208). Runs in both flavors:
//   flutter test test/plus_checkout_test.dart
//   flutter test test/plus_checkout_test.dart --dart-define=KINOLUNE_FLAVOR=full

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/billing/plus_checkout.dart';
import 'package:kinolune/flavor.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/plus/plus_availability.dart';
import 'package:kinolune/services/external_links.dart';
import 'package:kinolune/widgets/kinolune_plus.dart';
import 'package:material_ui/material_ui.dart';

const _token = 'AbCdEfGhIjKlMnOpQrStUv_-12'; // gitleaks:allow (fake token)
final _get = find.byKey(const ValueKey('kinolune-plus-get'));

Widget _host(Widget child, {Locale locale = const Locale('ru')}) => MaterialApp(
  locale: locale,
  localizationsDelegates: kLocalizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: child),
);

void main() {
  final realOpener = openExternalLink;
  final opened = <Uri>[];
  var openResult = true;

  setUp(() {
    opened.clear();
    openResult = true;
    openExternalLink = (url) async {
      opened.add(url);
      return openResult;
    };
  });
  tearDown(() {
    openExternalLink = realOpener;
    debugKinolunePlusLaunched = null;
    plusCheckoutLinkIssuer = null;
  });

  group('checkout URL', () {
    test('store builds have no web checkout', () {
      if (AppFlavor.isFull) return;
      expect(plusWebCheckoutAllowed, isFalse);
      expect(plusCheckoutUri(linkToken: _token, languageCode: 'ru'), isNull);
    });

    test('full builds open the site page with the token in the fragment', () {
      if (!AppFlavor.isFull) return;
      expect(plusWebCheckoutAllowed, isTrue);
      final url = plusCheckoutUri(linkToken: _token, languageCode: 'uk')!;
      expect(url.scheme, 'https');
      expect(url.path, endsWith('/uk/plus/checkout/'));
      // Nothing in the query: the site's host never sees the token.
      expect(url.query, isEmpty);
      final fragment = Uri.splitQueryString(url.fragment);
      // Sandbox unless the build says live (SUB-035): the page compares it
      // with its own mode and refuses a mismatch.
      expect(fragment, {'plan': 'annual', 'mode': 'sandbox', 'link': _token});

      final monthly = plusCheckoutUri(
        linkToken: _token,
        languageCode: 'de',
        plan: PlusPlan.monthly,
      )!;
      expect(monthly.path, endsWith('/en/plus/checkout/'));
      expect(Uri.splitQueryString(monthly.fragment)['plan'], 'monthly');
    });

    test('the fragment carries the payment mode of the build', () {
      if (!AppFlavor.isFull) return;
      for (final mode in PlusMode.values) {
        final url = plusCheckoutUri(
          linkToken: _token,
          languageCode: 'en',
          mode: mode,
        )!;
        expect(Uri.splitQueryString(url.fragment)['mode'], mode.name);
      }
    });

    test('a token the backend would not issue is refused', () {
      for (final bad in [
        '',
        'short',
        'has space in it 1234567890',
        'a/b' * 10,
      ]) {
        expect(plusCheckoutUri(linkToken: bad, languageCode: 'en'), isNull);
      }
    });
  });

  group('get button', () {
    testWidgets('hidden before the launch and without an account', (t) async {
      await t.pumpWidget(
        _host(KinolunePlusAccountSlot(checkoutLink: () async => _token)),
      );
      expect(_get, findsNothing);

      debugKinolunePlusLaunched = true;
      await t.pumpWidget(_host(const KinolunePlusAccountSlot()));
      expect(_get, findsNothing);
    });

    testWidgets('store builds never show it', (t) async {
      if (AppFlavor.isFull) return;
      debugKinolunePlusLaunched = true;
      plusCheckoutLinkIssuer = () async => _token;
      await t.pumpWidget(_host(const KinolunePlusAccountSlot()));
      expect(_get, findsNothing);
    });

    testWidgets('full builds open the checkout in the browser', (t) async {
      if (!AppFlavor.isFull) return;
      debugKinolunePlusLaunched = true;
      plusCheckoutLinkIssuer = () async => _token;
      await t.pumpWidget(_host(const KinolunePlusAccountSlot()));
      expect(_get, findsOneWidget);
      expect(find.text('Оформить Kinolune+'), findsOneWidget);

      await t.tap(_get);
      await t.pumpAndSettle();
      expect(opened, hasLength(1));
      expect(opened.single.path, endsWith('/ru/plus/checkout/'));
      expect(Uri.splitQueryString(opened.single.fragment)['link'], _token);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('full builds explain when the page cannot open', (t) async {
      if (!AppFlavor.isFull) return;
      debugKinolunePlusLaunched = true;
      await t.pumpWidget(
        _host(
          KinolunePlusAccountSlot(checkoutLink: () async => null),
          locale: const Locale('en'),
        ),
      );
      await t.tap(_get);
      await t.pumpAndSettle();
      expect(opened, isEmpty);
      expect(find.textContaining("Couldn't open the checkout"), findsOneWidget);

      openResult = false;
      await t.pumpWidget(
        _host(
          KinolunePlusAccountSlot(checkoutLink: () async => _token),
          locale: const Locale('en'),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(_get);
      await t.pumpAndSettle();
      expect(opened, hasLength(1));
      expect(find.textContaining("Couldn't open the checkout"), findsOneWidget);
    });
  });
}

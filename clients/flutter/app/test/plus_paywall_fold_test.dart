// SPDX-License-Identifier: MPL-2.0
//
// PKG-013: the price and the button that buys are in sight as soon as the
// page opens, on the iPhones the store sells and in every language, with the
// app's own fonts.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/plus/plus_paywall.dart';
import 'package:kinolune/plus/plus_store_button.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_purchases/pa_purchases.dart';

import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);

  for (final (phone, size, top, bottom) in const [
    ('iPhone 17 Pro Max', Size(440, 956), 62.0, 34.0),
    ('iPhone 17', Size(402, 874), 62.0, 34.0),
    ('iPhone 16e', Size(390, 844), 47.0, 34.0),
    ('iPhone SE', Size(375, 667), 20.0, 0.0),
  ]) {
    for (final language in ['en', 'ru', 'uk']) {
      testWidgets('the button is in sight: $phone, $language', (t) async {
        setSurface(t, size);
        t.view.padding = FakeViewPadding(top: top, bottom: bottom);
        t.view.viewPadding = t.view.padding;
        final services = await demoServices();
        await services.setLocale(Locale(language));
        await t.pumpWidget(testApp(services, formFactor: FormFactor.phone));
        await settle(t, 10);
        openPlusPaywall(
          t.state<AppShellState>(find.byType(AppShell)).context,
          FakePurchaseBackend(store: BillingStore.appStore),
        );
        await settle(t, 20);
        expect(find.byType(PlusPaywall), findsOneWidget);
        final buy = t.getRect(find.byKey(const ValueKey('plus-paywall-buy')));
        final back = t.getRect(find.byType(BackButtonIcon));
        await capture(t, 'fold-$phone-$language');
        expect(buy.bottom, lessThanOrEqualTo(size.height - bottom));
        expect(back.top, greaterThanOrEqualTo(top));
        await t.pumpWidget(const SizedBox());
        await settle(t, 3);
      });
    }
  }
}

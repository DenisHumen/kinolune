// SPDX-License-Identifier: MPL-2.0

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/qr_scan_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);

  testWidgets('a refused camera is told of, the page is not just black', (
    t,
  ) async {
    setSurface(t, const Size(375, 667));
    final services = await demoServices();
    await t.pumpWidget(testApp(services, formFactor: FormFactor.phone));
    await settle(t, 4);
    final nav = t.state<NavigatorState>(find.byType(Navigator).first);
    nav.push(
      MaterialPageRoute<void>(
        builder: (_) => const QrScanScreen(refused: true),
      ),
    );
    await settle(t, 6);
    final l = lookupAppLocalizations(const Locale('en'));
    expect(find.text(l.devicesScanRefused), findsOneWidget);
    expect(find.text(l.devicesScanRefusedHint), findsOneWidget);
    // Nothing to point.
    expect(find.text(l.devicesScanHint), findsNothing);
    expect(t.takeException(), isNull);
  });
}

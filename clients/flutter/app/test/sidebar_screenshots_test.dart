// SPDX-License-Identifier: MPL-2.0
//
// Screenshots of the compact sidebar (DSN-035): Home on a desktop
// (1440×900), the sidebar shrunk to icons, a tablet in landscape
// (1180×820) and the TV menu, which stays as it is (960×540 logical,
// 1920×1080 pixels). Only the demo library and the app fonts. Nothing is
// asserted beyond the screens building: the images go to
// $KINOLUNE_SCREENSHOTS_DIR when it is set
// (docs/qa/redesign-2026-12-10/dsn-035/), otherwise the test only renders
// them.
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots flutter test test/sidebar_screenshots_test.dart

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaAmbientLight, PaAmbientMode;

import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);
  // The ambient light is part of the look (off in the other tests).
  setUp(() => PaAmbientLight.forceMode = PaAmbientMode.still);
  tearDown(() => PaAmbientLight.forceMode = PaAmbientMode.off);

  final targets = <(String, FormFactor, Size, double)>[
    ('desktop', FormFactor.desktop, const Size(1440, 900), 1),
    ('tablet', FormFactor.phone, const Size(1180, 820), 2),
    ('tv', FormFactor.tv, const Size(960, 540), 2),
  ];

  for (final (name, ff, size, dpr) in targets) {
    testWidgets('sidebar, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(testApp(await demoServices(), formFactor: ff));
      await settle(t, 20);
      expect(find.byType(AppShell), findsOneWidget);
      await capture(t, 'sidebar-$name');

      // Shrunk to icons, where the build has the button (not on TV).
      final toggle = find.byKey(const ValueKey('nav-sidebar-toggle'));
      if (toggle.evaluate().isNotEmpty) {
        await t.tap(toggle);
        await settle(t, 10);
        await capture(t, 'sidebar-$name-collapsed');
      }
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }
}

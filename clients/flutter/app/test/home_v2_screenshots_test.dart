// SPDX-License-Identifier: MPL-2.0
//
// Screenshots of the one smart Home of redesign v2 (DSN-030): the hero and
// the first rows, the rows further down, and an empty Home on a phone
// (390×844), a desktop (1440×900) and a TV (960×540 logical, 1920×1080
// pixels). Only the demo library. Nothing is asserted beyond the screens
// building: the images go to $KINOLUNE_SCREENSHOTS_DIR when it is set
// (docs/qa/redesign-2026-12-09/home/), otherwise the test only renders them.
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots flutter test test/home_v2_screenshots_test.dart

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/home_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaAmbientLight, PaAmbientMode;

import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);
  // The ambient light is part of the look (off in the other tests).
  setUp(() => PaAmbientLight.forceMode = PaAmbientMode.still);
  tearDown(() => PaAmbientLight.forceMode = PaAmbientMode.off);

  final targets = <(String, FormFactor, Size, double)>[
    ('phone', FormFactor.phone, const Size(390, 844), 1),
    ('desktop', FormFactor.desktop, const Size(1440, 900), 1),
    ('tv', FormFactor.tv, const Size(960, 540), 2),
  ];

  for (final (name, ff, size, dpr) in targets) {
    testWidgets('home, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(testApp(await demoServices(), formFactor: ff));
      await settle(t, 20);
      expect(
        find.byKey(
          ValueKey(ff == FormFactor.tv ? 'tv-home-first' : 'home-hero'),
        ),
        findsOneWidget,
      );
      // TV: Down from the menu lands on the main action.
      if (ff == FormFactor.tv) await pressKey(t, LogicalKeyboardKey.arrowDown);
      await capture(t, 'after-home-$name');
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('home rows, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(testApp(await demoServices(), formFactor: ff));
      await settle(t, 20);
      await scrollHomeTo(t, find.byKey(const ValueKey('home-row-movies')));
      await settle(t, 10);
      await capture(t, 'after-home-rows-$name');
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('empty home, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      final s = await demoServices(empty: true);
      // A user who skipped the first-run setup.
      await s.completeOnboarding();
      await t.pumpWidget(testApp(s, formFactor: ff));
      await settle(t, 20);
      expect(find.byType(HomeScreen), findsOneWidget);
      // TV: Down from the menu lands on the main action.
      if (ff == FormFactor.tv) await pressKey(t, LogicalKeyboardKey.arrowDown);
      await capture(t, 'after-home-empty-$name');
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }
}

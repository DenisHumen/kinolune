// SPDX-License-Identifier: MPL-2.0
//
// Before/after screenshots of the redesign v2 foundation (DSN-030): Home, the
// Movies grid and a card in its hover / focus / long-press state on a phone
// (390×844), a desktop (1440×900) and a TV (960×540 logical, 1920×1080
// pixels). Only the demo library. Nothing is asserted beyond the screens
// building: the images go to $KINOLUNE_SCREENSHOTS_DIR when it is set
// (docs/qa/redesign-2026-12-09/), otherwise the test only renders them.
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots flutter test test/redesign_v2_screenshots_test.dart

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/cards.dart';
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
      expect(find.byType(AppShell), findsOneWidget);
      await capture(t, 'home-$name');
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('grid, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(await demoServices(), formFactor: ff, section: Section.movies),
      );
      await settle(t, 20);
      expect(find.byType(PosterCard), findsWidgets);
      await capture(t, 'grid-$name');
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('card state, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(await demoServices(), formFactor: ff, section: Section.movies),
      );
      await settle(t, 20);
      final card = find.byType(PosterCard).at(1);
      switch (ff) {
        case FormFactor.desktop:
          // A mouse resting on the second poster for longer than the
          // preview delay (3 s). A desktop shows hover highlights.
          FocusManager.instance.highlightStrategy =
              FocusHighlightStrategy.alwaysTraditional;
          addTearDown(
            () => FocusManager.instance.highlightStrategy =
                FocusHighlightStrategy.automatic,
          );
          final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
          await mouse.addPointer(location: Offset.zero);
          addTearDown(mouse.removePointer);
          await mouse.moveTo(t.getCenter(card));
          await settle(t, 40);
        case FormFactor.tv:
          // From the menu down past the filters into the grid, one step
          // right, then wait.
          await pressKey(t, LogicalKeyboardKey.arrowDown);
          await pressKey(t, LogicalKeyboardKey.arrowDown);
          await pressKey(t, LogicalKeyboardKey.arrowRight);
          await settle(t, 40);
        case FormFactor.phone:
          // Long press: the card menu (UI-063).
          await t.longPress(card);
          await settle(t, 10);
      }
      await capture(t, 'card-$name');
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }
}

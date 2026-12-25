// SPDX-License-Identifier: MPL-2.0
//
// Screenshots of the stills strip of a title (DSN-037): in the quick look
// at a show of the demo library on a desktop (1440×900; BUG-203: Space on
// the poster under the mouse), before and after the strip moves on. On a TV
// the picture above Home is the preview (DSN-053): no window opens over it.
// A phone has none either (a long press opens the card menu, UI-063). The
// images go to
// $KINOLUNE_SCREENSHOTS_DIR when it is set (docs/qa/redesign-2026-12-10/
// dsn-037/), named with $KINOLUNE_SHOTS_PREFIX (default `after`).
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots flutter test test/preview_stills_screenshots_test.dart

import 'dart:io';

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
  setUp(() => PaAmbientLight.forceMode = PaAmbientMode.still);
  tearDown(() => PaAmbientLight.forceMode = PaAmbientMode.off);
  final prefix = Platform.environment['KINOLUNE_SHOTS_PREFIX'] ?? 'after';
  final before = prefix == 'before';

  final targets = <(String, FormFactor, Size, double)>[
    ('desktop', FormFactor.desktop, const Size(1440, 900), 1),
    ('tv', FormFactor.tv, const Size(960, 540), 2),
  ];

  for (final (name, ff, size, dpr) in targets) {
    testWidgets('show preview with stills, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(
          await demoServices(),
          formFactor: ff,
          section: ff == FormFactor.tv ? Section.home : Section.shows,
        ),
      );
      await settle(t, 20);
      if (ff == FormFactor.desktop) {
        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.alwaysTraditional;
        addTearDown(
          () => FocusManager.instance.highlightStrategy =
              FocusHighlightStrategy.automatic,
        );
        final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        addTearDown(mouse.removePointer);
        await mouse.moveTo(t.getCenter(find.byType(PosterCard).at(1)));
        await settle(t, 3);
        await t.sendKeyEvent(LogicalKeyboardKey.space);
      } else {
        await pressKey(t, LogicalKeyboardKey.arrowDown);
        await pressKey(t, LogicalKeyboardKey.arrowDown);
        await pressKey(t, LogicalKeyboardKey.arrowRight);
      }
      // The quick look shows at once, a popup would after 3 s; captured
      // between two steps of the strip.
      await settle(t, 40);
      if (ff == FormFactor.tv) {
        expect(find.byKey(const ValueKey('card-preview')), findsNothing);
        await capture(t, '$prefix-preview-$name');
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
        return;
      }
      expect(find.byKey(const ValueKey('card-preview')), findsOneWidget);
      if (!before) {
        expect(
          find.byKey(const ValueKey('card-preview-stills')),
          findsOneWidget,
        );
      }
      await capture(t, '$prefix-preview-$name');
      if (!before) {
        // 2 s later the strip has moved on by one.
        await settle(t, 20);
        await capture(t, '$prefix-preview-$name-next');
      }
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }
}

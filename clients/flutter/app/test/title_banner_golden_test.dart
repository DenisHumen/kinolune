// SPDX-License-Identifier: MPL-2.0
//
// Goldens of Movies with the banner (BUG-203): the poster under the pointer
// and the quick look on a desktop (1280×800 and 1920×1080), the focused
// poster on a TV (960×540 logical, 1920×1080 pixels).

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);
  setUp(
    () => FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional,
  );
  tearDown(
    () => FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.automatic,
  );

  Future<void> golden(WidgetTester t, String name) async {
    await precacheScreen(t);
    await expectLater(
      find.byKey(screenshotKey),
      matchesGoldenFile('goldens/library_banner_$name.png'),
    );
  }

  for (final size in const [Size(1280, 800), Size(1920, 1080)]) {
    final name = 'desktop_${size.width.toInt()}';
    testWidgets('golden: Movies, $name', (t) async {
      setSurface(t, size);
      await t.pumpWidget(
        testApp(await demoServices(), section: Section.movies),
      );
      await settle(t, 10);
      final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(t.getCenter(posterOf('Harbor Lights')));
      await settle(t, 50);
      await golden(t, '${name}_hover');
      await t.sendKeyEvent(LogicalKeyboardKey.space);
      await settle(t, 8);
      expect(find.byKey(const ValueKey('quick-look')), findsOneWidget);
      await golden(t, '${name}_quick_look');
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }

  testWidgets('golden: Movies on a TV, a poster in the focus', (t) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    await t.pumpWidget(
      testApp(
        // The hint about holding OK was seen this evening (DSN-073).
        await demoServices(
          preferences: MemoryPreferences()
            ..values[Preferences.tvHoldHintAt] = demoNow.toIso8601String(),
        ),
        formFactor: FormFactor.tv,
        section: Section.movies,
      ),
    );
    await settle(t, 10);
    await pressKey(t, LogicalKeyboardKey.arrowDown, times: 3);
    await settle(t, 50);
    // DSN-066: a wall of posters, no banner; the one in the focus stands
    // whole with its name.
    final focused = t.getRect(
      find.byWidgetPredicate((w) => w is PosterCard && w.captioned),
    );
    expect(focused.top, greaterThan(0));
    expect(focused.bottom, lessThan(540));
    await golden(t, 'tv_focus');
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });
}

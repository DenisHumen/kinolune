// SPDX-License-Identifier: MPL-2.0
//
// Screenshots of Settings v2 (DSN-029) on a phone (390×844), a desktop
// (1440×900) and a TV (960×540 logical, 1920×1080 pixels): the top level and
// the Playback group with its «Дополнительно» part open. Only the demo
// library. Nothing is asserted beyond the screens building: the images go to
// $KINOLUNE_SCREENSHOTS_DIR when it is set (docs/qa/redesign-2026-12-09/
// settings/), otherwise the test only renders them.
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots flutter test test/settings_v2_screenshots_test.dart

import 'package:flutter/services.dart';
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
    ('phone', FormFactor.phone, const Size(390, 844), 1),
    ('desktop', FormFactor.desktop, const Size(1440, 900), 1),
    ('tv', FormFactor.tv, const Size(960, 540), 2),
  ];

  for (final (name, ff, size, dpr) in targets) {
    testWidgets('settings, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      final s = await demoServices(advancedSettings: true);
      await t.pumpWidget(testApp(s, formFactor: ff, section: Section.settings));
      await settle(t, 20);
      await capture(t, 'settings-$name');
      if (ff == FormFactor.tv) {
        // The remote: search field, then the first group — the plaque.
        await pressKey(t, LogicalKeyboardKey.arrowDown);
        await pressKey(t, LogicalKeyboardKey.arrowDown);
        await pressKey(t, LogicalKeyboardKey.arrowDown);
        await settle(t, 6);
        await capture(t, 'settings-focus-$name');
      }

      // The Playback group (v2); before v2 — the playback panel of the one
      // long page.
      final group = find.byKey(const ValueKey('settings-group-playback'));
      final target = group.evaluate().isNotEmpty
          ? group
          : find.byKey(const ValueKey('settings-section-playback'));
      await t.ensureVisible(target);
      await settle(t, 4);
      if (group.evaluate().isNotEmpty) {
        await t.tap(group);
        await settle(t, 20);
      }
      await capture(t, 'settings-playback-$name');
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }
}

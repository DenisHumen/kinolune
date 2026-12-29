// SPDX-License-Identifier: MPL-2.0
//
// The page of the devices with the largest text of a phone: the title leaves
// room for the page, every device is a row of its own, words beside its
// picture. With KINOLUNE_SCREENSHOTS_DIR set the frames are written there.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/devices_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/device_art.dart';
import 'package:kinolune/widgets/device_tile.dart';
import 'package:kinolune/widgets/whole_words.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);

  for (final scale in const [1.0, 2.0, 3.0]) {
    testWidgets('phone, text ×$scale', (t) async {
      setSurface(t, const Size(390, 844), dpr: 2);
      t.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final s = await demoServices(advancedSettings: true);
      await s.setLocale(const Locale('ru'));
      await t.pumpWidget(
        testApp(s, formFactor: FormFactor.phone, section: Section.settings),
      );
      await settle(t, 6);
      await openSettingsGroup(t, 'devices');
      if (find.byType(DevicesScreen).evaluate().isEmpty) {
        fail('the page of the devices is not open');
      }
      await capture(t, 'devices-text-$scale');
      final tiles = find.byType(DeviceTile);
      final first = t.getRect(tiles.at(0)), second = t.getRect(tiles.at(1));
      final art = t.getRect(
        find.descendant(of: tiles.at(0), matching: find.byType(DeviceArt)),
      );
      final name = t.getRect(
        find
            .descendant(of: tiles.at(0), matching: find.byType(WholeWords))
            .first,
      );
      if (scale == 1) {
        expect(second.top, first.top, reason: 'side by side');
        expect(name.top, greaterThan(art.bottom));
      } else {
        expect(second.top, greaterThanOrEqualTo(first.bottom));
        expect(name.left, greaterThan(art.right));
      }
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }
}

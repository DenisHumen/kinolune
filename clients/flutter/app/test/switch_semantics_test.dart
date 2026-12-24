// SPDX-License-Identifier: MPL-2.0
//
// BUG-190: a switch row says «on» or «off» to a screen reader. Flutter's
// accessibility bridge for Windows and macOS gives a node one role and a
// «button» wins over a switch, so the row must not be both.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/settings_tiles.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final on in [true, false]) {
    testWidgets('a switch row is a switch, ${on ? 'on' : 'off'}', (t) async {
      final handle = t.ensureSemantics();
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SettingsSwitchTile(
              icon: Icons.lock,
              title: 'App Lock',
              value: on,
              onChanged: (_) {},
            ),
          ),
        ),
      );
      expect(
        t.getSemantics(find.bySemanticsLabel('App Lock')),
        isSemantics(
          label: 'App Lock',
          hasToggledState: true,
          isToggled: on,
          isButton: false,
          hasTapAction: true,
        ),
      );
      handle.dispose();
    });

    // TWI-053: under the remote the row is a light plaque, where the light
    // track of a switch that is on was white on white.
    testWidgets('its track is seen on the plaque of a TV, on: $on', (t) async {
      await t.pumpWidget(
        FormFactorScope(
          formFactor: FormFactor.tv,
          child: MaterialApp(
            home: Scaffold(
              body: SettingsSwitchTile(
                icon: Icons.lock,
                title: 'App Lock',
                value: on,
                autofocus: true,
                onChanged: (_) {},
              ),
            ),
          ),
        ),
      );
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      final s = t.widget<Switch>(find.byType(Switch));
      final states = {if (on) WidgetState.selected};
      double against(Color? c) {
        final (a, b) = (
          c!.computeLuminance(),
          KColors.focusFill.computeLuminance(),
        );
        return (a > b ? a + .05 : b + .05) / (a > b ? b + .05 : a + .05);
      }

      final track = s.trackColor!.resolve(states)!;
      expect(
        against(on ? track : s.trackOutlineColor!.resolve(states)),
        greaterThan(3),
      );
      expect(track == KColors.focusLabel, on, reason: 'on and off differ');
      expect(s.thumbColor!.resolve(states), isNot(track));
    });
  }
}

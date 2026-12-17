// SPDX-License-Identifier: MPL-2.0
//
// BUG-190: a switch row says «on» or «off» to a screen reader. Flutter's
// accessibility bridge for Windows and macOS gives a node one role and a
// «button» wins over a switch, so the row must not be both.

import 'package:flutter_test/flutter_test.dart';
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
  }
}

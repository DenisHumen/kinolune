// SPDX-License-Identifier: MPL-2.0
//
// BUG-181: the container roles of the theme come from the palette, not from
// Material's default scheme, whose lilac and teal showed on the «Upload»
// button and in the SMB setup.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final b in Brightness.values) {
    testWidgets('container roles, ${b.name}', (t) async {
      final c = KColors.schemeFor(b);
      final s = buildKinoluneTheme(
        FormFactor.desktop,
        brightness: b,
      ).colorScheme;
      expect(s.primaryContainer, s.primary);
      expect(s.onPrimaryContainer, s.onPrimary);
      expect(s.secondaryContainer, c.bgElevated2);
      expect(s.onSecondaryContainer, c.textPrimary);
    });
  }
}

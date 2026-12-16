// SPDX-License-Identifier: MPL-2.0
//
// BUG-147: the selected part of a segmented button has the palette's
// colours, with readable text, in both themes.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final b in Brightness.values) {
    testWidgets('segmented button, ${b.name}', (t) async {
      final c = KColors.schemeFor(b);
      final style = buildKinoluneTheme(
        FormFactor.desktop,
        brightness: b,
      ).segmentedButtonTheme.style!;
      const selected = {WidgetState.selected};
      final fill = style.backgroundColor!.resolve(selected)!;
      final text = style.foregroundColor!.resolve(selected)!;
      expect(fill, c.focusFill);
      final (hi, lo) = (text.computeLuminance(), fill.computeLuminance());
      final ratio = hi > lo ? (hi + .05) / (lo + .05) : (lo + .05) / (hi + .05);
      expect(ratio, greaterThan(4.5));
    });
  }
}

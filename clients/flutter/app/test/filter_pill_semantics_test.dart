// SPDX-License-Identifier: MPL-2.0
//
// BUG-438: a row of pills says to a screen reader which one is chosen, not
// only shows it.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/widgets/glass_pill.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);

  testWidgets('the chosen pill is selected, the others are plain buttons', (
    t,
  ) async {
    final handle = t.ensureSemantics();
    var chosen = '12+';
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => Wrap(
              children: [
                for (final a in ['6+', '12+', '16+'])
                  FilterPill(
                    key: ValueKey(a),
                    label: a,
                    semanticLabel: 'Up to $a',
                    selected: a == chosen,
                    onTap: () => setState(() => chosen = a),
                  ),
              ],
            ),
          ),
        ),
      ),
    );

    void expectChosen(String which) {
      for (final a in ['6+', '12+', '16+']) {
        expect(
          t.getSemantics(find.bySemanticsLabel('Up to $a')),
          isSemantics(
            label: 'Up to $a',
            isButton: true,
            hasTapAction: true,
            hasSelectedState: a == which,
            isSelected: a == which,
          ),
          reason: a,
        );
      }
    }

    expectChosen('12+');
    await t.tap(find.byKey(const ValueKey('16+')));
    await t.pumpAndSettle();
    expectChosen('16+');
    handle.dispose();
  });
}

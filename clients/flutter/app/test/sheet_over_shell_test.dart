// SPDX-License-Identifier: MPL-2.0
//
// BUG-148: a sheet opened from a section covers what the shell docks at the
// bottom of the window (the mini player, the tab bar), so its last row can
// be pressed.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/k_overlays.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final ff in [FormFactor.phone, FormFactor.desktop]) {
    testWidgets('the last row of a sheet is above the bar, ${ff.name}', (
      t,
    ) async {
      late BuildContext section;
      String? picked;
      await t.pumpWidget(
        MaterialApp(
          theme: buildKinoluneTheme(ff),
          home: Stack(
            children: [
              Navigator(
                onGenerateRoute: (_) => MaterialPageRoute<void>(
                  builder: (context) {
                    section = context;
                    return const Scaffold(body: SizedBox.expand());
                  },
                ),
              ),
              const Align(
                alignment: Alignment.bottomCenter,
                child: ColoredBox(
                  color: Color(0xFF888888),
                  child: SizedBox(width: double.infinity, height: 90),
                ),
              ),
            ],
          ),
        ),
      );
      showKSheet<String>(
        context: section,
        builder: (context) => ListTile(
          title: const Text('Last'),
          onTap: () => Navigator.pop(context, 'last'),
        ),
      ).then((v) => picked = v);
      await t.pumpAndSettle();
      await t.tap(find.text('Last'));
      await t.pumpAndSettle();
      expect(picked, 'last');
      expect(find.text('Last'), findsNothing);
    });
  }
}

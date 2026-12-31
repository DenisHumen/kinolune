// SPDX-License-Identifier: MPL-2.0
//
// BUG-456: an offer with nothing to offer kept its room at the top of Home.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/widgets/pad_unless_empty.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('no room round nothing, the room comes with the child', (
    t,
  ) async {
    Future<Size> withHeight(double height) async {
      await t.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Column(
            children: [
              PadUnlessEmpty(
                padding: const EdgeInsets.fromLTRB(16, 84, 16, 8),
                child: SizedBox(
                  key: const ValueKey('card'),
                  width: double.infinity,
                  height: height,
                ),
              ),
            ],
          ),
        ),
      );
      return t.getSize(find.byType(PadUnlessEmpty));
    }

    expect((await withHeight(0)).height, 0);
    expect(await withHeight(100), const Size(800, 192));
    expect(t.getTopLeft(find.byKey(const ValueKey('card'))).dy, 84);
    expect((await withHeight(0)).height, 0);
  });
}

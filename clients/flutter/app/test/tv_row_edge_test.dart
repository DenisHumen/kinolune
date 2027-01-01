// SPDX-License-Identifier: MPL-2.0
//
// BUG-684: the card in focus stands whole at the end of the screen: a row
// that follows the remote stops where the page has its edge.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);

  testWidgets('along a row of Home and back, the card in focus is clear of '
      'both edges', (t) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    await t.pumpWidget(
      testApp(await demoServices(), formFactor: FormFactor.tv),
    );
    await settle(t);
    BuildContext focus() => FocusManager.instance.primaryFocus!.context!;
    Rect card() {
      final box = focus().findRenderObject()! as RenderBox;
      return box.localToGlobal(Offset.zero) & box.size;
    }

    ScrollableState? row() =>
        focus().findAncestorWidgetOfExactType<MediaRow>() == null
        ? null
        : Scrollable.maybeOf(focus(), axis: Axis.horizontal);
    for (
      var i = 0;
      i < 30 && (row()?.position.maxScrollExtent ?? 0) < 300;
      i++
    ) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(t, 6);
    }
    expect(row()!.position.maxScrollExtent, greaterThanOrEqualTo(300));
    final edge = KDensity.of(focus()).pageInsets;

    Future<void> walk(LogicalKeyboardKey key) async {
      for (var i = 0; i < 8; i++) {
        await t.sendKeyEvent(key);
        await settle(t, 20);
        expect(card().left, greaterThanOrEqualTo(edge.left - 1));
        expect(card().right, lessThanOrEqualTo(960 - edge.right + 1));
      }
    }

    await walk(LogicalKeyboardKey.arrowRight);
    expect(row()!.position.pixels, greaterThan(0));
    await walk(LogicalKeyboardKey.arrowLeft);
  });
}

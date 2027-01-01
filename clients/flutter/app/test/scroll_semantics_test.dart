// SPDX-License-Identifier: MPL-2.0
//
// BUG-713: Windows places a node from the rectangle of the node around it. A
// node around all the rows of a page is cut at the edge while they scroll, so
// for a screen reader the rows stood still.

import 'dart:async';

import 'package:flutter/semantics.dart' show SemanticsNode;
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/screens/about_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

/// Where Windows finds the node: from the corner of each node around it.
double _top(WidgetTester t, Finder f) {
  final node = t.getSemantics(f);
  var rect = node.rect;
  for (SemanticsNode? n = node; n != null; n = n.parent) {
    if (n.transform case final m?) rect = MatrixUtils.transformRect(m, rect);
    if (n.parent case final around?) {
      rect = rect.shift(around.rect.topLeft);
    }
  }
  return rect.top / t.view.devicePixelRatio;
}

void main() {
  testWidgets('the rows of a page scroll for a screen reader too', (t) async {
    final handle = t.ensureSemantics();
    setSurface(t, const Size(964, 651));
    await t.pumpWidget(
      testApp(await demoServices(), section: Section.settings),
    );
    await settle(t, 8);
    unawaited(
      Navigator.of(t.element(find.byType(Scaffold).last))
          .push(MaterialPageRoute<void>(builder: (_) => const AboutScreen())),
    );
    await settle(t, 12);
    final row = find.byKey(const ValueKey('about-repo'));
    final before = (t.getTopLeft(row).dy, _top(t, row));
    await t.drag(
      find
          .descendant(
            of: find.byType(AboutScreen),
            matching: find.byType(Scrollable),
          )
          .first,
      const Offset(0, -200),
    );
    await settle(t, 8);
    final drawn = before.$1 - t.getTopLeft(row).dy;
    expect(drawn, greaterThan(150));
    expect(before.$2 - _top(t, row), closeTo(drawn, 1));
    handle.dispose();
  });
}

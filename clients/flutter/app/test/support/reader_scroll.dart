// SPDX-License-Identifier: MPL-2.0
//
// BUG-713, BUG-756: whether the rows of a page move for a screen reader on
// Windows when the page is scrolled.

import 'package:flutter/semantics.dart' show SemanticsNode;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Where Windows finds the node: from the corner of each node around it.
double _readerTop(WidgetTester t, Finder f) {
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

/// Scrolls [page] and expects [row] to move for the reader as it is drawn.
Future<void> expectReaderScrolls(
  WidgetTester t, {
  required Finder page,
  required Finder row,
}) async {
  final before = (t.getTopLeft(row).dy, _readerTop(t, row));
  await t.drag(
    find.descendant(of: page, matching: find.byType(Scrollable)).first,
    const Offset(0, -200),
  );
  for (var i = 0; i < 8; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
  final drawn = before.$1 - t.getTopLeft(row).dy;
  expect(drawn, greaterThan(150));
  expect(before.$2 - _readerTop(t, row), closeTo(drawn, 1));
}

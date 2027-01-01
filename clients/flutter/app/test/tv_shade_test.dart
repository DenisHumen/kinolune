// SPDX-License-Identifier: MPL-2.0
//
// DSN-062 (docs/design/tv-mode.md 3.4): on a TV every picture but the one in
// the focus is darker, a step changes two of them, and a watched one loses its
// colour and not its brightness as well.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/tv_mode/parts/tv_shade.dart';
import 'package:kinolune/widgets/watched_dim.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart' hide pressKey;

/// The dark over each card, by its place on the screen.
Map<Rect, double> _dark(WidgetTester t) => {
  for (final e in find.byType(TvShade).evaluate())
    t.getRect(find.byWidget(e.widget)): switch (t
        .widget<DecoratedBox>(
          find
              .descendant(
                of: find.byWidget(e.widget),
                matching: find.byType(DecoratedBox),
              )
              .first,
        )
        .decoration) {
      BoxDecoration(:final color?) => color.a,
      _ => 0,
    },
};

void main() {
  setUpAll(loadAppFonts);

  for (final section in [Section.home, Section.movies]) {
    testWidgets('${section.name}: one card is light', (t) async {
      setSurface(t, const Size(960, 540), dpr: 2);
      final s = await demoServices();
      await t.pumpWidget(
        testApp(s, formFactor: FormFactor.tv, section: section),
      );
      await settle(t, 20);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(t, 20);
      final before = _dark(t);
      expect(before.length, greaterThan(4));
      final light = before.entries.where((e) => e.value == 0).toList();
      expect(light, hasLength(1));
      expect(
        before.values.where((v) => v > 0),
        everyElement(closeTo(TvShade.depth, .001)),
      );
      await capture(t, 'dsn-062-shade-${section.name}');
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await settle(t, 20);
      final after = _dark(t).entries.where((e) => e.value == 0).toList();
      expect(after, hasLength(1));
      expect(after.single.key.left, greaterThan(light.single.key.left));
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }

  testWidgets('a computer: no card is darker', (t) async {
    setSurface(t, const Size(1280, 800));
    final s = await demoServices();
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.desktop, section: Section.movies),
    );
    await settle(t, 20);
    expect(_dark(t).values, everyElement(0));
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  test('a watched one on a TV keeps its brightness', () {
    final m = watchedDimMatrixTv(1);
    double row(int r) => m[r * 5] + m[r * 5 + 1] + m[r * 5 + 2];
    for (var r = 0; r < 3; r++) {
      expect(row(r), closeTo(1, 1e-9), reason: 'white stays white');
    }
    // The colour goes as elsewhere.
    expect(m[0], closeTo(watchedDimMatrix(1)[0] / watchedDimBrightness, 1e-9));
    expect(watchedDimMatrixTv(0), watchedDimMatrix(0));
  });
}

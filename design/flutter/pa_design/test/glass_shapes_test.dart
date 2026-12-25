// SPDX-License-Identifier: MPL-2.0
//
// DSN-053: a sheet at the bottom of the window is a lens too (the plain blur
// left a grid of squares under it), glass on glass is matte, and a pane in a
// layer that fades in keeps its edge instead of turning black.

import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_design/pa_design.dart';

void main() {
  setUp(() => PaLiquidGlass.debugFilter = ui.ImageFilter.blur(sigmaX: 1));
  tearDown(() => PaLiquidGlass.debugFilter = null);

  const r = Radius.circular(20);
  Widget at(Widget child) => Directionality(
        textDirection: TextDirection.ltr,
        child: Center(child: child),
      );
  const inner = SizedBox(width: 200, height: 100);

  testWidgets('a sheet is the upper part of a larger pane', (t) async {
    await t.pumpWidget(at(const PaGlass(
      borderRadius: BorderRadius.vertical(top: r),
      child: inner,
    )));
    final box =
        t.renderObject<RenderPaLiquidBackdrop>(find.byType(PaLiquidBackdrop));
    final dpr = t.view.devicePixelRatio;
    final own = (box.localToGlobal(Offset.zero) & box.size);
    final lens = box.debugLensRect!;
    expect(lens.top, moreOrLessEquals(own.top * dpr, epsilon: .01));
    expect(lens.width, moreOrLessEquals(own.width * dpr, epsilon: .01));
    // Past the bevel, which is no wider than 1.2 radii.
    expect(lens.bottom, greaterThan((own.bottom + 24) * dpr));
  });

  testWidgets('corners no pane has keep the plain recipe', (t) async {
    await t.pumpWidget(at(const PaGlass(
      borderRadius: BorderRadius.only(topLeft: r),
      child: inner,
    )));
    expect(find.byType(PaLiquidBackdrop), findsNothing);
    expect(find.byType(BackdropFilter), findsOneWidget);
  });

  testWidgets('glass on glass is matte', (t) async {
    await t.pumpWidget(at(const PaGlass(
      borderRadius: BorderRadius.all(r),
      child: Padding(
        padding: EdgeInsets.all(20),
        child: PaGlass(
          borderRadius: BorderRadius.all(r),
          child: inner,
        ),
      ),
    )));
    expect(find.byType(PaLiquidBackdrop), findsOneWidget);
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets('no lens inside a fading layer', (t) async {
    Widget page(bool still) => at(PaGlassStill(
          still: still,
          child: const SizedBox(
            width: 200,
            height: 60,
            child: PaGlass(borderRadius: BorderRadius.all(r)),
          ),
        ));
    await t.pumpWidget(page(true));
    expect(find.byType(PaLiquidBackdrop), findsNothing);
    expect(find.byType(PaSpectralEdge), findsOneWidget);
    await t.pumpWidget(page(false));
    expect(find.byType(PaLiquidBackdrop), findsOneWidget);
  });
}

// SPDX-License-Identifier: MPL-2.0
//
// The lens of liquid glass is told where its box is on the screen (DSN-053).
// While something above moves the box - a page growing, a list scrolling,
// neither of which paints it again - the two must agree in every frame, or
// the body of the glass is drawn beside its content.

import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_design/pa_design.dart';

void main() {
  setUp(() => PaLiquidGlass.debugFilter = ui.ImageFilter.blur(sigmaX: 1));
  tearDown(() => PaLiquidGlass.debugFilter = null);

  const glass = RepaintBoundary(
    child: PaGlass(
      borderRadius: BorderRadius.all(Radius.circular(20)),
      child: SizedBox(width: 100, height: 40),
    ),
  );

  void agree(WidgetTester t, String when) {
    final box =
        t.renderObject<RenderPaLiquidBackdrop>(find.byType(PaLiquidBackdrop));
    final r = MatrixUtils.transformRect(
        box.getTransformTo(null), Offset.zero & box.size);
    final dpr = t.view.devicePixelRatio;
    final lens = box.debugLensRect!;
    for (final (a, b) in [
      (lens.left, r.left * dpr),
      (lens.top, r.top * dpr),
      (lens.width, r.width * dpr),
      (lens.height, r.height * dpr),
    ]) {
      expect(a, moreOrLessEquals(b, epsilon: .01), reason: when);
    }
  }

  testWidgets('it grows and moves with a transition', (t) async {
    final c = AnimationController(
        vsync: t, duration: const Duration(milliseconds: 400));
    addTearDown(c.dispose);
    await t.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: SlideTransition(
        position:
            Tween(begin: const Offset(.5, .2), end: Offset.zero).animate(c),
        child: ScaleTransition(
          scale: Tween(begin: .3, end: 1.0).animate(c),
          child: const Center(child: glass),
        ),
      ),
    ));
    agree(t, 'at the start');
    c.forward();
    for (var i = 0; i < 30; i++) {
      await t.pump(const Duration(milliseconds: 16));
      agree(t, 'frame $i');
    }
  });

  testWidgets('it scrolls with a list', (t) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await t.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: ListView(controller: scroll, children: const [
        SizedBox(height: 500),
        Align(child: glass),
        SizedBox(height: 2000),
      ]),
    ));
    for (var i = 1; i <= 20; i++) {
      scroll.jumpTo(i * 13.0);
      await t.pump();
      agree(t, 'scrolled to ${scroll.offset}');
    }
  });

  testWidgets('it is on an enlarged canvas where its glass is', (t) async {
    // «TV mode» of a computer: the canvas is drawn larger and says so in the
    // pixel ratio of its pages.
    await t.pumpWidget(MediaQuery(
      data: MediaQueryData(devicePixelRatio: t.view.devicePixelRatio * 2),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: FittedBox(
          alignment: Alignment.topLeft,
          child: SizedBox.fromSize(
            size: t.view.physicalSize / t.view.devicePixelRatio / 2,
            child: const Align(alignment: Alignment(.4, .2), child: glass),
          ),
        ),
      ),
    ));
    agree(t, 'drawn twice as large');
  });
}

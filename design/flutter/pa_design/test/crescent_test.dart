// SPDX-License-Identifier: MPL-2.0
//
// The glass crescent (DSN-054): its light comes up once and then nothing
// repaints; Reduce Motion and a weak device have it at once.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_design/pa_design.dart';

void main() {
  Widget app({
    bool still = false,
    bool rise = true,
    bool seeking = false,
    PaPerformanceProfile performance = PaPerformanceProfile.full,
  }) =>
      MediaQuery(
        data: MediaQueryData(disableAnimations: still),
        child: PaGlassSettings(
          performance: performance,
          child: Center(
            child: PaCrescent(size: 200, rise: rise, seeking: seeking),
          ),
        ),
      );

  testWidgets('the light comes up once, then nothing repaints', (t) async {
    await t.pumpWidget(app());
    expect(t.hasRunningAnimations, isTrue);
    await t.pumpAndSettle();
    expect(t.hasRunningAnimations, isFalse);
    // Built again (another step of a flow): it is there already.
    await t.pumpWidget(app());
    expect(t.hasRunningAnimations, isFalse);
  });

  // UI-076: the first frame on Windows has no lens, no shader, no blur.
  testWidgets('before the lens the moon is unlit, then its light comes up',
      (t) async {
    addTearDown(PaLiquidGlass.reset);
    final moon = find.descendant(
        of: find.byType(PaCrescent), matching: find.byType(CustomPaint));
    PaLiquidGlass.strength.value = 0;
    await t.pumpWidget(app());
    await t.pump(const Duration(seconds: 2));
    expect(t.hasRunningAnimations, isFalse, reason: 'it waits');
    expect(moon, paints..path());
    expect(moon, isNot(paints..arc()), reason: 'the light is made of arcs');

    PaLiquidGlass.strength.value = 1;
    await t.pump();
    await t.pump(const Duration(milliseconds: 16));
    expect(t.hasRunningAnimations, isTrue);
    await t.pumpAndSettle();
    expect(moon, paints..arc());
  });

  testWidgets('Reduce Motion: the light is there with the lens', (t) async {
    addTearDown(PaLiquidGlass.reset);
    final moon = find.descendant(
        of: find.byType(PaCrescent), matching: find.byType(CustomPaint));
    PaLiquidGlass.strength.value = 0;
    await t.pumpWidget(app(still: true));
    expect(moon, isNot(paints..arc()));
    PaLiquidGlass.strength.value = 1;
    await t.pump();
    expect(moon, paints..arc());
    expect(t.hasRunningAnimations, isFalse);
  });

  testWidgets('without rise it is simply there', (t) async {
    await t.pumpWidget(app(rise: false));
    expect(t.hasRunningAnimations, isFalse);
  });

  testWidgets('while something is looked for the light sways, then rests',
      (t) async {
    await t.pumpWidget(app(rise: false, seeking: true));
    await t.pump(const Duration(seconds: 10));
    expect(t.hasRunningAnimations, isTrue);
    await t.pumpWidget(app(rise: false));
    await t.pumpAndSettle();
    expect(t.hasRunningAnimations, isFalse);
  });

  testWidgets('Reduce Motion and a weak device: at once, and it stands',
      (t) async {
    await t.pumpWidget(app(still: true, seeking: true));
    expect(t.hasRunningAnimations, isFalse);
    await t.pumpWidget(
        app(seeking: true, performance: PaPerformanceProfile.reduced));
    expect(t.hasRunningAnimations, isFalse);
  });

  testWidgets('a screen reader skips it', (t) async {
    final semantics = t.ensureSemantics();
    await t.pumpWidget(app(still: true));
    expect(
      find.descendant(
        of: find.byType(PaCrescent),
        matching: find.byType(ExcludeSemantics),
      ),
      findsOneWidget,
    );
    semantics.dispose();
  });
}

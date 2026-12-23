// SPDX-License-Identifier: MPL-2.0
//
// DSN-050: liquid glass with refraction. The test renderer cannot run a
// shader as an image filter, so PaGlass keeps its frosted recipe here; the
// lens itself is checked on devices (docs/checks/done/macos-DSN-050.md).
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_design/pa_design.dart';

void main() {
  tearDown(PaLiquidGlass.reset);

  test('each level has its lens, clearer for controls than for sheets', () {
    expect(PaGlass.opticsOf(PaGlassLevel.thin), PaLiquidOptics.thin);
    expect(PaGlass.opticsOf(PaGlassLevel.regular), PaLiquidOptics.regular);
    expect(PaGlass.opticsOf(PaGlassLevel.thick), PaLiquidOptics.thick);
    expect(PaLiquidOptics.thin.frost, lessThan(PaLiquidOptics.regular.frost));
    expect(PaLiquidOptics.regular.frost, lessThan(PaLiquidOptics.thick.frost));
    expect(PaLiquidOptics.thick.refract, lessThan(PaLiquidOptics.thin.refract));
  });

  test('not available without a shader filter or when turned off', () async {
    await PaLiquidGlass.preload();
    // The test renderer has no shader image filters.
    expect(ui.ImageFilter.isShaderFilterSupported, isFalse);
    expect(PaLiquidGlass.available, isFalse);
    PaLiquidGlass.enabled = false;
    expect(PaLiquidGlass.available, isFalse);
  });

  testWidgets('without the lens PaGlass keeps the frosted recipe',
      (tester) async {
    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: PaGlass(
          borderRadius: BorderRadius.circular(20),
          child: const SizedBox(width: 100, height: 40),
        ),
      ),
    ));
    expect(find.byType(PaLiquidBackdrop), findsNothing);
    expect(find.byType(BackdropFilter), findsOneWidget);
  });

  testWidgets('a lens without its shader still paints what is on it',
      (tester) async {
    await tester.pumpWidget(const Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: PaLiquidBackdrop(
          radius: 16,
          optics: PaLiquidOptics.regular,
          blurSigma: 4,
          saturation: 1.7,
          tint: Color(0x1FFFFFFF),
          child: SizedBox(width: 80, height: 40, child: Text('on glass')),
        ),
      ),
    ));
    expect(find.text('on glass'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

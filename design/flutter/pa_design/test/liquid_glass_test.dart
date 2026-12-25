// SPDX-License-Identifier: MPL-2.0
//
// DSN-050: liquid glass with refraction. The test renderer cannot run a
// shader as an image filter, so PaGlass keeps its frosted recipe here; the
// lens itself is checked on devices (docs/checks/done/macos-DSN-050.md).
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show BackdropFilterLayer;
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

  testWidgets('without the lens a panel keeps its place, veil and content',
      (tester) async {
    addTearDown(PaLiquidGlass.reset);
    PaLiquidGlass.strength.value = 0;
    const veil = Color(0x80102030);
    await tester.pumpWidget(const Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: PaLiquidBackdrop(
          radius: 12,
          optics: PaLiquidOptics.regular,
          blurSigma: 8,
          saturation: 1.4,
          tint: Color(0x20102030),
          plain: veil,
          child: SizedBox(width: 120, height: 60, child: Text('on glass')),
        ),
      ),
    ));
    final panel = find.byType(PaLiquidBackdrop);
    final place = tester.getRect(panel);
    expect(panel, paints..rrect(color: veil));
    expect(tester.layers.whereType<BackdropFilterLayer>().isEmpty, isTrue);

    // The panel follows the strength by itself, without a rebuild.
    PaLiquidGlass.strength.value = 1;
    expect(tester.renderObject(panel).debugNeedsPaint, isTrue);
    await tester.pump();
    expect(panel, isNot(paints..rrect(color: veil)));
    expect(tester.getRect(panel), place);
    expect(find.text('on glass'), findsOneWidget);

    // A panel that is gone does not listen any more.
    await tester.pumpWidget(const SizedBox());
    PaLiquidGlass.strength.value = 0;
    expect(tester.takeException(), isNull);
  });

  testWidgets('without the lens text panels are solid, thin glass is a veil',
      (tester) async {
    addTearDown(PaLiquidGlass.reset);
    PaLiquidGlass.debugAvailable = true;
    PaLiquidGlass.strength.value = 0;
    for (final (level, tokens) in [
      (PaGlassLevel.thin, PaGlassScheme.dark.thin),
      (PaGlassLevel.regular, PaGlassScheme.dark.regular),
      (PaGlassLevel.thick, PaGlassScheme.dark.thick),
    ]) {
      await tester.pumpWidget(Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: PaGlass(
            level: level,
            child: const SizedBox(width: 120, height: 60),
          ),
        ),
      ));
      expect(
        find.byType(PaLiquidBackdrop),
        paints
          ..rrect(
              color: level == PaGlassLevel.thin
                  ? PaGlassScheme.dark.regular.tint
                      .withValues(alpha: PaGlassDrops.plainVeil)
                  : tokens.fallback),
      );
    }
  });

  testWidgets('without the lens drops keep their shape', (tester) async {
    addTearDown(PaLiquidGlass.reset);
    PaLiquidGlass.debugAvailable = true;
    PaLiquidGlass.strength.value = 0;
    const drop = PaDrop(Rect.fromLTWH(10, 10, 100, 40), radius: 20);
    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: SizedBox(
          width: 200,
          height: 60,
          child: PaGlassDrops(drops: const [drop]),
        ),
      ),
    ));
    expect(
      find.byType(PaLiquidBackdrop),
      paints
        ..path(
          color: PaGlassScheme.dark.regular.tint
              .withValues(alpha: PaGlassDrops.plainVeil),
          includes: [const Offset(60, 30)],
          excludes: [const Offset(150, 30), const Offset(11, 11)],
        ),
    );
  });

  test('a lens at no power neither bends nor lights', () {
    final o = PaLiquidOptics.regular.scaled(0);
    expect([
      o.refract, o.magnify, o.dispersion, o.rim, o.fresnel, o.inner, //
      o.caustic, o.topReflection, o.topBase, o.spectral,
    ], everyElement(0));
    // Brighter than white: nothing is held back.
    expect(o.ceiling, greaterThan(1));
    final whole = PaLiquidOptics.regular.scaled(1);
    expect(whole.refract, PaLiquidOptics.regular.refract);
    expect(whole.rim, PaLiquidOptics.regular.rim);
    expect(whole.frost, PaLiquidOptics.regular.frost);
    expect(whole.ceiling, PaLiquidOptics.regular.ceiling);
  });
}

// SPDX-License-Identifier: MPL-2.0
//
// The text on real glass (DSN-053): the lens is drawn by its shader over
// plain bright pages and the colours of the text are measured against what
// comes out. Refraction needs Impeller, without it there is nothing to
// measure and the test is skipped. CI runs it on a software Vulkan driver
// (.github/workflows/design.yml); there KINOLUNE_IMPELLER=1 makes a skip a
// failure:
//   flutter test --enable-impeller test/glass_contrast_test.dart
// On Linux it takes the package mesa-vulkan-drivers.

import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_design/pa_design.dart';

const _pages = {
  'white': Color(0xFFFFFFFF),
  'grey': Color(0xFF9E9E9E),
  'yellow': Color(0xFFFFFF00),
  'green': Color(0xFF00FF00),
  'cyan': Color(0xFF00FFFF),
  'red': Color(0xFFFF0000),
  'black': Color(0xFF000000),
};

double _contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return (math.max(x, y) + .05) / (math.min(x, y) + .05);
}

void main() {
  setUpAll(
    () => PaLiquidGlass.preload(asset: 'shaders/liquid_glass.frag'),
  );
  tearDownAll(PaLiquidGlass.reset);

  // The palettes a user can choose; the app has no light theme.
  for (final palette in PaPalette.values.keys) {
    final glass = PaGlassScheme.values[palette]!;
    final text = PaColorScheme.values[palette]!;
    testWidgets('text on glass, $palette', (t) async {
      if (!PaLiquidGlass.available) {
        if (Platform.environment['KINOLUNE_IMPELLER'] == '1') {
          fail('no Impeller here: the lens is not drawn');
        }
        markTestSkipped('needs --enable-impeller');
        return;
      }
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetDevicePixelRatio);
      final key = GlobalKey();
      for (final level in PaGlassLevel.values) {
        for (final MapEntry(key: name, value: page) in _pages.entries) {
          await t.pumpWidget(
            Directionality(
              textDirection: TextDirection.ltr,
              child: PaGlassSettings(
                scheme: glass,
                child: RepaintBoundary(
                  key: key,
                  child: ColoredBox(
                    color: page,
                    child: Center(
                      child: PaGlass(
                        level: level,
                        borderRadius: BorderRadius.circular(24),
                        child: const SizedBox(width: 400, height: 240),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          final centre = t.getCenter(find.byType(PaGlass));
          final body = (await t.runAsync(() async {
            final boundary = key.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
            final image = await boundary.toImage();
            final data = (await image.toByteData(
              format: ui.ImageByteFormat.rawStraightRgba,
            ))!;
            // The mean of a few pixels: the glass has a grain of one step.
            final sum = [0.0, 0.0, 0.0];
            for (var y = -2; y <= 2; y++) {
              for (var x = -2; x <= 2; x++) {
                final p = ((centre.dy.round() + y) * image.width +
                        centre.dx.round() +
                        x) *
                    4;
                for (var c = 0; c < 3; c++) {
                  sum[c] += data.getUint8(p + c) / 255 / 25;
                }
              }
            }
            image.dispose();
            return Color.from(
              alpha: 1,
              red: sum[0],
              green: sum[1],
              blue: sum[2],
            );
          }))!;
          final why = '$palette, ${level.name} over $name: $body';
          // The glass is really there: neither the page nor nothing.
          if (name == 'white') {
            expect(body.computeLuminance(), inExclusiveRange(.01, .2));
          }
          expect(
            _contrast(text.textPrimary, body),
            greaterThanOrEqualTo(7),
            reason: why,
          );
          // Grey words stand on panels and sheets only, never on thin glass.
          if (level == PaGlassLevel.thin) continue;
          expect(
            _contrast(text.textSecondary, body),
            greaterThanOrEqualTo(4.5),
            reason: why,
          );
        }
      }
    });
  }

  testWidgets('a pill far wider than the screen is glass to its edge', (
    t,
  ) async {
    if (!PaLiquidGlass.available) {
      markTestSkipped('needs --enable-impeller');
      return;
    }
    t.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(360, 200);
    addTearDown(t.view.reset);
    final key = GlobalKey();
    await t.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: RepaintBoundary(
          key: key,
          child: ColoredBox(
            color: const Color(0xFFFFFFFF),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(12, 70, 12, 70),
              child: PaGlass(
                level: PaGlassLevel.thin,
                borderRadius: BorderRadius.circular(30),
                child: const SizedBox(width: 1400, height: 60),
              ),
            ),
          ),
        ),
      ),
    );
    final (inside, edge) = (await t.runAsync(() async {
      final image =
          await (key.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage();
      final data = (await image.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      ))!;
      double green(int x) => data.getUint8((100 * image.width + x) * 4 + 1) / 1;
      final seen = (green(180), green(356));
      image.dispose();
      return seen;
    }))!;
    expect(edge, closeTo(inside, 12));
  });
}

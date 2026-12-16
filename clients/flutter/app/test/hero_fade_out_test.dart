// SPDX-License-Identifier: MPL-2.0
//
// BUG-141: a hero of a fractional height ends without a bright line.

import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/widgets/hero_art.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final height in [200.0, 200.2, 200.4, 200.5, 200.6, 200.8]) {
    testWidgets('no line under a hero $height high', (t) async {
      final key = GlobalKey();
      await t.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Align(
            alignment: Alignment.topLeft,
            child: RepaintBoundary(
              key: key,
              child: ColoredBox(
                color: const Color(0xFF000000),
                child: SizedBox(
                  width: 20,
                  height: 220,
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      width: 20,
                      height: height,
                      child: const HeroFadeOut(
                        from: .55,
                        child: ColoredBox(
                          color: Color(0xFFFFFFFF),
                          child: SizedBox.expand(),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final box = key.currentContext!.findRenderObject()!;
      final bytes = await t.runAsync(() async {
        final image = await (box as RenderRepaintBoundary).toImage();
        return image.toByteData(format: ui.ImageByteFormat.rawRgba);
      });
      int red(int y) => bytes!.getUint8((y * 20 + 10) * 4);
      expect(red(50), 255, reason: 'the picture itself is there');
      for (var y = 190; y < 205; y++) {
        expect(red(y), lessThan(40), reason: 'row $y');
      }
    });
  }
}

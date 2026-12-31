// SPDX-License-Identifier: MPL-2.0
//
// DSN-062 (docs/design/tv-mode.md 3.1): on a TV the card in the focus shines
// on the floor of its page in its own colours; the light goes with the focus
// and with the scrolling, and the words on it stay readable.

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/theme/room.dart';
import 'package:kinolune/tv_mode/parts/tv_floor.dart';
import 'package:kinolune/tv_mode/parts/tv_light.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaAmbientLight, PaAmbientMode;

void main() {
  setUp(() => PaAmbientLight.forceMode = PaAmbientMode.still);
  tearDown(() => PaAmbientLight.forceMode = PaAmbientMode.off);

  final page = GlobalKey();
  final scroll = ScrollController();

  Widget host(int? focused, {FormFactor ff = FormFactor.tv}) => FormFactorScope(
    formFactor: ff,
    child: MediaQuery(
      data: const MediaQueryData(size: Size(800, 600)),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: RepaintBoundary(
          key: page,
          child: KRoomBackdrop(
            base: const Color(0xFF000000),
            child: SingleChildScrollView(
              controller: scroll,
              child: Column(
                children: [
                  for (var i = 0; i < 4; i++)
                    Padding(
                      padding: const EdgeInsets.all(100),
                      child: TvFloorLamp(
                        focused: i == focused,
                        url: null,
                        seed: 'floor-$i',
                        child: const SizedBox(width: 120, height: 180),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );

  /// The brightest part of the page's rows from [top] to [bottom].
  Future<int> bright(WidgetTester t, double top, double bottom) async {
    final box = page.currentContext!.findRenderObject()!;
    late final ByteData bytes;
    late final int w;
    await t.runAsync(() async {
      final image = await (box as RenderRepaintBoundary).toImage();
      w = image.width;
      bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      image.dispose();
    });
    var most = 0;
    for (var y = top.round(); y < bottom; y++) {
      for (var x = 0; x < w; x++) {
        for (var c = 0; c < 3; c++) {
          final v = bytes.getUint8((y * w + x) * 4 + c);
          if (v > most) most = v;
        }
      }
    }
    return most;
  }

  Future<void> frames(WidgetTester t) async {
    for (var i = 0; i < 20; i++) {
      await t.pump(const Duration(milliseconds: 20));
    }
  }

  testWidgets('it lies round the card in the focus, goes with the focus and '
      'with the page', (t) async {
    await t.runAsync(() async {
      for (var i = 0; i < 4; i++) {
        await TvSoftMap.of(null, 'floor-$i');
      }
    });
    await t.pumpWidget(host(null));
    await frames(t);
    expect(await bright(t, 0, 600), 0);

    // Cards at 100 and at 480; the light lies round their lower edges.
    await t.pumpWidget(host(0));
    await frames(t);
    expect(await bright(t, 250, 330), greaterThan(12));
    expect(await bright(t, 440, 600), 0);

    scroll.jumpTo(150);
    await t.pump();
    expect(await bright(t, 100, 180), greaterThan(12));
    expect(await bright(t, 290, 600), 0);
    scroll.jumpTo(0);

    await t.pumpWidget(host(1));
    await frames(t);
    expect(await bright(t, 100, 440), 0, reason: 'the first one is out');
    expect(await bright(t, 520, 600), greaterThan(12));

    await t.pumpWidget(host(null));
    await frames(t);
    expect(await bright(t, 0, 600), 0);
    expect(t.binding.hasScheduledFrame, isFalse);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a computer has none', (t) async {
    await t.runAsync(() => TvSoftMap.of(null, 'floor-0'));
    await t.pumpWidget(host(0, ff: FormFactor.desktop));
    await frames(t);
    expect(await bright(t, 0, 600), 0);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the words of the caption are readable on a white one', (
    t,
  ) async {
    await t.runAsync(() async {
      final map = (await TvSoftMap.of(null, 'floor-0'))!;
      final white = TvSoftMap(map.image, 1);
      final a = TvFloor.strengthOf(white);
      final floor = Color.from(alpha: 1, red: a, green: a, blue: a);
      // `#C7C7CC`, the quiet words of a TV.
      const words = Color(0xFFC7C7CC);
      final ratio =
          (words.computeLuminance() + .05) / (floor.computeLuminance() + .05);
      expect(ratio, greaterThan(4.5));
      expect(TvFloor.strengthOf(TvSoftMap(map.image, .02)), TvFloor.strength);
    });
  });
}

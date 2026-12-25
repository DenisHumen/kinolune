// SPDX-License-Identifier: MPL-2.0
//
// DSN-040: under the floating sidebar only a hero's art shows; the page
// stays clipped, so a card of a row scrolled to the start never slides
// under the panel's labels (their contrast holds over any card).

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/shell/section_active.dart';
import 'package:kinolune/shell/shell_bleed.dart';
import 'package:kinolune/widgets/hero_scrim.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaArtGlare;

const _bg = Color(0xFF000000);
const _art = Color(0xFFFF0000);
const _card = Color(0xFFFFFFFF);
const _bleed = 100.0;

/// A shell-like row: a [_bleed] px strip (the panel's place) and a page
/// clipped to its box with a hero at the top and an overflowing card row
/// below it.
Widget _shell(ShellBleedHost host, {bool hero = true, PaArtGlare? glare}) =>
    Directionality(
      textDirection: TextDirection.ltr,
      child: ColoredBox(
        color: _bg,
        child: Padding(
          padding: const EdgeInsets.only(left: _bleed),
          child: ShellBleed(
            start: _bleed,
            host: host,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(
                  child: ClipRect(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(
                          height: 100,
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              if (hero)
                                Positioned(
                                  left: -_bleed,
                                  top: 0,
                                  right: 0,
                                  bottom: 0,
                                  child: glare == null
                                      ? const ShellBleedArt(
                                          child: ColoredBox(color: _art),
                                        )
                                      : HeroGlare(
                                          glare: glare,
                                          child: ShellBleedArt(
                                            child: Builder(
                                              builder: (context) => ColoredBox(
                                                color: Color.lerp(
                                                  _bg,
                                                  _art,
                                                  HeroGlare.of(context).start,
                                                )!,
                                              ),
                                            ),
                                          ),
                                        ),
                                ),
                            ],
                          ),
                        ),
                        // A row scrolled to the start: its card hangs past the
                        // page's start edge (rows do not clip, for focus).
                        SizedBox(
                          height: 100,
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: const [
                              Positioned(
                                left: -_bleed,
                                top: 0,
                                width: 2 * _bleed,
                                bottom: 0,
                                child: ColoredBox(color: _card),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                ShellBleedLayer(host: host, start: _bleed),
              ],
            ),
          ),
        ),
      ),
    );

Future<Color> _pixel(WidgetTester t, Offset at) async {
  final boundary = t.renderObject(
    find.byKey(const ValueKey('shot')),
  ) as RenderRepaintBoundary;
  final bytes = await t.runAsync(() async {
    final img = await boundary.toImage();
    final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    return (data!.buffer.asUint8List(), img.width);
  });
  final (Uint8List px, int w) = bytes!;
  final i = (at.dy.toInt() * w + at.dx.toInt()) * 4;
  return Color.fromARGB(px[i + 3], px[i], px[i + 1], px[i + 2]);
}

void main() {
  testWidgets('the hero runs under the panel, the cards do not', (t) async {
    t.view.physicalSize = const Size(400, 200);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final host = ShellBleedHost();
    addTearDown(host.dispose);
    await t.pumpWidget(
      RepaintBoundary(key: const ValueKey('shot'), child: _shell(host)),
    );
    await t.pump();
    await t.pump();
    expect(host.length, 1);
    // Under the panel: the hero's art…
    expect(await _pixel(t, const Offset(50, 50)), _art);
    // …but not the card of the row below (the page background).
    expect(await _pixel(t, const Offset(50, 150)), _bg);
    // On the page both are as usual.
    expect(await _pixel(t, const Offset(150, 50)), _art);
    expect(await _pixel(t, const Offset(150, 150)), _card);

    // The hero leaves: nothing of it stays under the panel.
    await t.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot'),
        child: _shell(host, hero: false),
      ),
    );
    await t.pump();
    expect(host.length, 0);
    expect(await _pixel(t, const Offset(50, 50)), _bg);
  });

  // DSN-053: the shade over the picture depends on how bright it is; the
  // strip under the panel had it at full strength and ended in a hard edge.
  testWidgets('the art under the panel knows how bright the picture is', (
    t,
  ) async {
    t.view.physicalSize = const Size(400, 200);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final host = ShellBleedHost();
    addTearDown(host.dispose);
    // Measured only after the picture is on screen, and again for the next.
    for (final glare in const [
      PaArtGlare.unknown,
      PaArtGlare(start: .2, all: .2),
      PaArtGlare(start: .6, all: .6),
    ]) {
      await t.pumpWidget(
        RepaintBoundary(
          key: const ValueKey('shot'),
          child: _shell(host, glare: glare),
        ),
      );
      await t.pump();
      await t.pump();
      expect(
        await _pixel(t, const Offset(50, 50)),
        await _pixel(t, const Offset(150, 50)),
        reason: '${glare.start}',
      );
    }
  });

  testWidgets('a hero of a hidden section is not drawn twice', (t) async {
    final host = ShellBleedHost();
    addTearDown(host.dispose);
    await t.pumpWidget(SectionActive(active: false, child: _shell(host)));
    await t.pump();
    expect(host.length, 0);
    await t.pumpWidget(SectionActive(active: true, child: _shell(host)));
    await t.pump();
    expect(host.length, 1);
  });

  testWidgets('without a panel the art is drawn once', (t) async {
    await t.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: ShellBleedArt(child: SizedBox(width: 10, height: 10)),
      ),
    );
    expect(find.byType(CompositedTransformTarget), findsNothing);
  });
}

// SPDX-License-Identifier: MPL-2.0
//
// Drops of glass (DSN-053): the outline joins and tears, the quiet version
// has no blur, the ring comes to rest.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_design/pa_design.dart';

void main() {
  PaDrop at(double left, double width) =>
      PaDrop.capsule(Rect.fromLTWH(left, 0, width, 50));

  test('drops far apart are separate, close ones grow a neck', () {
    final apart = PaDrop.outline([at(0, 100), at(200, 50)], 24);
    expect(apart.contains(const Offset(150, 25)), isFalse);
    final close = PaDrop.outline([at(0, 100), at(108, 50)], 40);
    expect(close.contains(const Offset(104, 25)), isTrue);
    expect(close.contains(const Offset(50, 25)), isTrue);
    expect(close.contains(const Offset(133, 25)), isTrue);
    // At rest the same drops stand apart.
    final rest = PaDrop.outline([at(0, 100), at(108, 50)], 5);
    expect(rest.contains(const Offset(104, 25)), isFalse);
  });

  test('the outline follows the signed distance', () {
    final drops = [at(0, 90), at(96, 60)];
    final path = PaDrop.outline(drops, 30);
    for (final p in const [
      Offset(45, 25),
      Offset(93, 25),
      Offset(93, 48),
      Offset(120, 10),
      Offset(170, 25),
    ]) {
      expect(path.contains(p), PaDrop.distance(drops, 30, p) < 0, reason: '$p');
    }
  });

  test('the outline is exact all along the glass, necks and ends', () {
    for (final (drops, blend) in [
      ([at(0, 90), at(96, 60)], 30.0),
      ([at(4, 600), at(616, 120), at(560, 70)], 22.0),
      (
        [
          PaDrop.capsule(const Rect.fromLTWH(0, 4, 300, 42)),
          PaDrop.capsule(const Rect.fromLTWH(306, 0, 50, 50)),
        ],
        18.0
      ),
    ]) {
      final path = PaDrop.outline(drops, blend);
      for (var x = -2.0; x < 760; x += 1.7) {
        for (var y = 25.5; y < 52; y += 2.1) {
          final d = PaDrop.distance(drops, blend, Offset(x, y));
          if (d.abs() < .35) continue;
          expect(path.contains(Offset(x, y)), d < 0, reason: '$x, $y: $d');
        }
      }
    }
  });

  test('one surface works its outline out once', () {
    final a = PaDrop.outline([at(0, 90), at(96, 60)], 31);
    expect(PaDrop.outline([at(0, 90), at(96, 60)], 31), same(a));
    expect(PaDrop.outline([at(0, 91), at(96, 60)], 31), isNot(same(a)));
  });

  // UI-076: a blurred path takes render passes the first frame has to wait
  // for, a blurred box does not.
  testWidgets('before the lens separate drops cast the shadows of boxes',
      (t) async {
    addTearDown(PaLiquidGlass.reset);
    PaLiquidGlass.debugAvailable = true;
    PaLiquidGlass.strength.value = 0;
    Widget bar(double gap) => Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: 300,
              height: 40,
              child: PaGlassDrops(drops: [
                PaDrop.capsule(const Rect.fromLTWH(0, 0, 100, 40)),
                PaDrop.capsule(Rect.fromLTWH(100 + gap, 0, 80, 40)),
              ]),
            ),
          ),
        );
    final drops = find.byType(PaGlassDrops);
    await t.pumpWidget(bar(60));
    expect(
        drops,
        paints
          ..rrect()
          ..rrect());
    // Joined by a neck it is one shape.
    await t.pumpWidget(bar(6));
    expect(drops, isNot(paints..rrect()));
  });

  testWidgets('reduced transparency draws the same shape without a blur',
      (t) async {
    Widget glass({required bool reduce}) => Directionality(
          textDirection: TextDirection.ltr,
          child: PaGlassSettings(
            reduceTransparency: reduce,
            child: SizedBox(
              width: 300,
              height: 50,
              child: PaGlassDrops(drops: [at(0, 200), at(210, 50)]),
            ),
          ),
        );
    await t.pumpWidget(glass(reduce: false));
    expect(find.byType(BackdropFilter), findsOneWidget);
    await t.pumpWidget(glass(reduce: true));
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets('the ring turns for a while and rests', (t) async {
    await t.pumpWidget(const Center(
      child: SizedBox.square(dimension: 44, child: PaMoonRing(greet: true)),
    ));
    await t.pump(const Duration(milliseconds: 100));
    expect(t.binding.hasScheduledFrame, isTrue);
    await t.pumpAndSettle();
    expect(t.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('Reduce Motion: the ring does not turn', (t) async {
    await t.pumpWidget(const MediaQuery(
      data: MediaQueryData(disableAnimations: true),
      child: Center(
        child: SizedBox.square(
          dimension: 44,
          child: PaMoonRing(greet: true),
        ),
      ),
    ));
    await t.pump();
    await t.pump();
    expect(t.binding.hasScheduledFrame, isFalse);
  });
}

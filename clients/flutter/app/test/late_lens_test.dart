// SPDX-License-Identifier: MPL-2.0
//
// UI-076: on Windows the lens of the glass comes after the first screen.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/start/late_lens.dart';
import 'package:pa_design/pa_design.dart';

void main() {
  tearDown(PaLiquidGlass.reset);
  double strength() => PaLiquidGlass.strength.value;

  testWidgets('Windows: no lens in the first frame, whole soon after it', (
    tester,
  ) async {
    final firstFrame = Completer<void>();
    var whole = false;
    unawaited(
      lensAfterFirstScreen(
        platform: TargetPlatform.windows,
        firstFrame: firstFrame.future,
      ).then((_) => whole = true),
    );
    expect(strength(), 0, reason: 'before runApp');
    await tester.pump(const Duration(seconds: 5));
    expect(strength(), 0, reason: 'the first frame is not on the screen yet');

    firstFrame.complete();
    await tester.pump();
    await tester.pump(lensWait - const Duration(milliseconds: 1));
    expect(strength(), 0, reason: 'the engine still compiles its shaders');

    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump(); // the ticker starts
    await tester.pump(lensGrows ~/ 2);
    expect(strength(), inExclusiveRange(0, 1), reason: 'it grows, no jump');
    await tester.pump(lensGrows);
    await tester.pump();
    expect(strength(), 1);
    expect(whole, isTrue);
  });

  testWidgets('the light of an edge comes up with the lens', (tester) async {
    addTearDown(PaSpectral.reset);
    await tester.runAsync(PaSpectral.preload);
    expect(PaSpectral.available, isTrue);
    PaLiquidGlass.strength.value = 0;
    await tester.pumpWidget(
      const Center(
        child: SizedBox.square(dimension: 60, child: PaMoonRing(progress: .4)),
      ),
    );
    final ring = find.byWidgetPredicate((w) => '${w.runtimeType}' == '_Edge');
    final shader = paints
      ..something((_, args) => args.any((a) => a is Paint && a.shader != null));
    expect(ring, paints..arc(), reason: 'a plain line in the first frame');
    expect(ring, isNot(shader));

    PaLiquidGlass.strength.value = .5;
    await tester.pump();
    expect(ring, paints..arc(), reason: 'the line goes out');
    expect(ring, shader, reason: 'and the light comes up');

    PaLiquidGlass.strength.value = 1;
    await tester.pump();
    expect(ring, isNot(paints..arc()));
    expect(ring, shader);
  });

  for (final platform in TargetPlatform.values) {
    if (platform == TargetPlatform.windows) continue;
    test('${platform.name}: the lens is there from the first frame', () async {
      await lensAfterFirstScreen(
        platform: platform,
        firstFrame: Completer<void>().future,
      );
      expect(strength(), 1);
    });
  }
}

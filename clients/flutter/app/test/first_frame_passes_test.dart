// SPDX-License-Identifier: MPL-2.0
//
// UI-076: what the first frame of Home asks of the graphics. On Windows the
// engine builds its shaders while the app starts, and each render pass of
// the first frame waits for its turn between them: a blur in it costs the
// start a quarter of a second. What needs one comes with the lens of the
// glass (lib/start/late_lens.dart). docs/dev/app-start.md.

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaLiquidGlass;

import 'support/test_app.dart';

/// The layers under [layer] that the engine draws in a pass of their own.
List<String> _passes(Layer? layer) => [
  if (layer is ImageFilterLayer ||
      layer is BackdropFilterLayer ||
      layer is ShaderMaskLayer ||
      layer is ColorFilterLayer ||
      layer is OpacityLayer && (layer.alpha ?? 255) < 255)
    '${layer.runtimeType}',
  if (layer is ContainerLayer)
    for (Layer? c = layer.firstChild; c != null; c = c.nextSibling)
      ..._passes(c),
];

void main() {
  tearDown(PaLiquidGlass.reset);

  for (final form in [FormFactor.desktop, FormFactor.phone]) {
    testWidgets('${form.name}: the first frame of Home has no blur', (t) async {
      setSurface(
        t,
        form == FormFactor.desktop
            ? const Size(1280, 800)
            : const Size(390, 844),
      );
      // As lensAfterFirstScreen leaves it before `runApp`. No shader runs in
      // tests: without this the glass would be drawn the plain way.
      PaLiquidGlass.debugAvailable = true;
      PaLiquidGlass.strength.value = 0;
      final services = await demoServices();
      await t.pumpWidget(testApp(services, formFactor: form));
      await settle(t);

      List<String> passes() => _passes(t.binding.renderViews.single.debugLayer);
      final first = passes();
      expect(first, isNot(contains('ImageFilterLayer')));
      expect(first, isNot(contains('BackdropFilterLayer')));
      // The art of the hero goes out into the page; a phone may have the
      // fade of its top as well.
      expect(first.length, lessThanOrEqualTo(2), reason: '$first');

      if (form == FormFactor.desktop) {
        // And then it does come: the shade of the logo over the picture.
        PaLiquidGlass.debugAvailable = false;
        PaLiquidGlass.strength.value = 1;
        await t.pump();
        expect(
          passes().where((l) => l == 'ImageFilterLayer'),
          hasLength(2),
          reason: 'the shade of the logo',
        );
      }
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }
}

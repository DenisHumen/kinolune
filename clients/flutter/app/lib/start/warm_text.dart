// SPDX-License-Identifier: MPL-2.0
//
// UI-076: the first words drawn in a typeface are slow: the engine looks for
// every family of the list among the fonts of the system, once per weight.
// While the library opens on another thread the main one has nothing to do,
// so that is the time for it, and the first frame finds the work done.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../platform/form_factor.dart';
import '../theme/kinolune_theme.dart';
import 'start_trace.dart';

/// Lays a word out in each weight of Home, as soon as the main thread is
/// free. Nobody waits for it.
void warmTextSoon(FormFactor formFactor) =>
    Timer.run(() => StartTrace.instance.sync('text', () => _warm(formFactor)));

void _warm(FormFactor formFactor) {
  final t = buildKinoluneTheme(formFactor).textTheme;
  final weights = <FontWeight?>{};
  for (final style in [
    t.bodyMedium,
    t.labelMedium,
    t.titleMedium,
    t.displayLarge,
  ]) {
    if (!weights.add(style?.fontWeight)) continue;
    TextPainter(
        text: TextSpan(text: 'Kinolune', style: style),
        textDirection: TextDirection.ltr,
      )
      ..layout()
      ..dispose();
  }
}

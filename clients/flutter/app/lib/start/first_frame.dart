// SPDX-License-Identifier: MPL-2.0
//
// UI-076: the first frame anyone sees is the first screen with the library
// in it. The app is built before that, but an empty frame is not drawn: it
// would flash, and Home would wait behind it for the graphics to warm up.

import 'package:flutter/widgets.dart';

import 'start_trace.dart';

/// A library that answers slower than this is shown loading.
const firstFrameWaitsAtMost = Duration(seconds: 1);

/// Runs [show] (it calls `runApp`) and holds the drawing back until the mark
/// `home` of [trace] (the first screen has its content), [atMost] that
/// long. Ends when the frame is on its way.
///
/// In the trace this is the step `home`. `runApp` must stay in the zone of
/// the binding, so the step measures the main thread by how late its timer
/// comes: a busy computer counts too.
Future<void> drawFirstScreen(
  void Function() show, {
  StartTrace? trace,
  Duration atMost = firstFrameWaitsAtMost,
}) async {
  final t = trace ?? StartTrace.instance;
  final home = t.begin('home');
  final binding = WidgetsBinding.instance..deferFirstFrame();
  try {
    show();
    home.held(t.now - home.beginUs);
    const step = Duration(milliseconds: 4);
    for (var waited = Duration.zero; waited < atMost; waited += step) {
      if (t.marks.containsKey('home')) break;
      final from = t.now;
      await Future<void>.delayed(step);
      home.held(t.now - from - step.inMicroseconds);
      // Not `scheduleFrame`: a window that is not shown yet (Windows shows
      // it with the first frame) may be given no frames.
      binding.scheduleWarmUpFrame();
    }
  } finally {
    binding.allowFirstFrame();
    home.endUs = t.now;
    t.screenShown = true;
  }
}

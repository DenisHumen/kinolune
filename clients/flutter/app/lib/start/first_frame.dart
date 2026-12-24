// SPDX-License-Identifier: MPL-2.0
//
// UI-076: the first frame anyone sees is the first screen with the library
// in it. The app is built before that, but an empty frame is not drawn: it
// would flash, and Home would wait behind it for the graphics to warm up.

import 'package:flutter/widgets.dart';

import 'start_trace.dart';

/// A library that answers slower than this is shown loading.
const firstFrameWaitsAtMost = Duration(seconds: 1);

/// How long a ready Home waits for its parts ([FirstFramePart]).
const firstFramePartsAtMost = Duration(milliseconds: 300);

/// A part of the first screen that reads this device on its own: a notice,
/// a row. While it reads, the first frame waits, so that what people see
/// first is what stays: no other row in its place, no notice that pushes
/// the page down a moment later.
///
/// Only for what is on this device: never for a server or the network.
mixin FirstFramePart<T extends StatefulWidget> on State<T> {
  static final _reading = <State>{};

  /// Parts of the screen that are still being read.
  static bool get allRead => _reading.isEmpty;

  @override
  void initState() {
    super.initState();
    _reading.add(this);
  }

  /// The part knows what it shows (or that it cannot be read).
  void partRead() => _reading.remove(this);

  @override
  void dispose() {
    _reading.remove(this);
    super.dispose();
  }
}

/// Runs [show] (it calls `runApp`) and holds the drawing back until the mark
/// `home` of [trace] (the first screen has its content), [atMost] that
/// long, and then until its parts are read, [partsAtMost] that long. Ends
/// when the frame is on its way.
///
/// In the trace this is the step `home`. `runApp` must stay in the zone of
/// the binding, so the step measures the main thread by how late its timer
/// comes: a busy computer counts too.
Future<void> drawFirstScreen(
  void Function() show, {
  StartTrace? trace,
  Duration atMost = firstFrameWaitsAtMost,
  Duration partsAtMost = firstFramePartsAtMost,
}) async {
  final t = trace ?? StartTrace.instance;
  final home = t.begin('home');
  final binding = WidgetsBinding.instance..deferFirstFrame();
  try {
    show();
    home.held(t.now - home.beginUs);
    const step = Duration(milliseconds: 4);
    int? homeUs;
    var parts = Duration.zero;
    // A part that has been read is built in the next frame, and may bring
    // other parts with it: ready is a frame without news.
    var quiet = false;
    // Timers of Windows come late: the clock counts as well as the steps.
    bool within(Duration waited, int sinceUs, Duration most) =>
        waited < most && t.now - sinceUs < most.inMicroseconds;
    for (
      var waited = Duration.zero;
      within(waited, home.beginUs, atMost);
      waited += step
    ) {
      if (t.marks.containsKey('home')) {
        if (!within(parts, homeUs ??= t.now, partsAtMost)) break;
        parts += step;
        if (!FirstFramePart.allRead) {
          quiet = false;
        } else if (quiet) {
          break;
        } else {
          quiet = true;
        }
      }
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

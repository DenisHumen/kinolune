// SPDX-License-Identifier: MPL-2.0
//
// QA-006, UI-076: cold-start probe. With KINOLUNE_STARTUP_PROBE=1 (or
// `exit`) in the environment, or as a dart-define, the app prints once how
// long after the process started the first frame, the first frame with the
// real Home, and the first frame with library artwork in it (a poster, a
// card, the Home hero) finished rasterizing, then the trace of the start
// (lib/start/start_trace.dart):
//
//   KINOLUNE_STARTUP first_frame_ms=412 library_visible_ms=655
//   KINOLUNE_START home_ms=640
//   KINOLUNE_START step library.open at=210.4 took=35.0 busy=1.2 …
//
// Frames of the start screen (DSN-058), shown when the start is slow, do not
// count: the first frame is the first one built after the app was handed to
// runApp. After a slow start the mark still melts away over it.
//
// An empty library has no artwork: only the KINOLUNE_START lines come, with
// `first_frame_ms` among them. With `exit` it quits right after
// (tool/perf_bench.sh starts it in a loop). Linux, Android and Windows take
// the process start from the system and the frame ends from the engine's
// frame timings (same monotonic clock); elsewhere the clock starts at
// main(). Off by default: nothing is registered.

import 'dart:async';
import 'dart:developer' show Timeline;
import 'dart:io';
import 'dart:ui' show FramePhase;

import 'package:flutter/rendering.dart' show RendererBinding;
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../start/start_trace.dart';
import '../widgets/artwork.dart';

const _defined = String.fromEnvironment('KINOLUNE_STARTUP_PROBE');

/// Arms the probe when the environment asks for it; call before runApp.
void armStartupProbe() {
  // The environment (desktop) or a dart-define (Android, where an app gets
  // no environment from `am start`).
  final env = Platform.environment['KINOLUNE_STARTUP_PROBE'];
  final mode = env == null || env.isEmpty ? _defined : env;
  if (mode.isEmpty || mode == '0') return;
  _StartupProbe(StartTrace.instance, exitAfter: mode == 'exit');
}

class _StartupProbe {
  _StartupProbe(this.trace, {required this.exitAfter}) {
    final b = SchedulerBinding.instance;
    b.addTimingsCallback(_onTimings);
    b.addPersistentFrameCallback((_) {
      if (_posterUs == null) b.addPostFrameCallback(_check);
    });
    // The engine reports frame timings in batches, on later rendered
    // frames: repaint until the ones asked for are reported (a still screen
    // renders nothing, and a frame with nothing to paint is not
    // rasterized).
    _tick = Timer.periodic(const Duration(milliseconds: 100), (_) => _look());
  }

  final StartTrace trace;
  final bool exitAfter;

  /// Frames built before this belong to the start screen (DSN-058).
  final int _armedUs = Timeline.now;

  int? _posterUs;
  late final Timer _tick;
  final _timings = <FrameTiming>[];

  /// After Home is there: how long to wait for a poster and for the
  /// services that join after the first screen.
  static const _posterWaitUs = 3000000, _joinWaitUs = 15000000;

  void _onTimings(List<FrameTiming> timings) => _timings.addAll(
    timings.where(
      (t) => t.timestampInMicroseconds(FramePhase.buildStart) >= _armedUs,
    ),
  );

  void _check(Duration _) {
    if (_posterUs == null && _hasPoster()) _posterUs = Timeline.now;
  }

  /// The end of the frame that showed what was built at [us]; null while
  /// it is not reported. Frames overlap (one is drawn while the next is
  /// built), so it is the one whose build [us] is in, or the next one when
  /// that build was not drawn (start/first_frame.dart).
  int? _shown(int us) {
    // A post-frame callback runs right after the build.
    const after = 2000;
    for (final t in _timings) {
      if (us <= t.timestampInMicroseconds(FramePhase.buildFinish) + after) {
        return t.timestampInMicroseconds(FramePhase.rasterFinish);
      }
    }
    return null;
  }

  void _look() {
    final home = trace.marks['home'];
    if (home == null) return;
    for (final view in RendererBinding.instance.renderViews) {
      view.markNeedsPaint();
    }
    SchedulerBinding.instance.scheduleFrame();
    final since = Timeline.now - home;
    final poster = _posterUs;
    if (poster == null && since < _posterWaitUs) return;
    if (!trace.marks.containsKey('joined') && since < _joinWaitUs) return;
    final homeShown = _shown(home);
    final posterShown = poster == null ? null : _shown(poster);
    if (homeShown == null || (poster != null && posterShown == null)) return;
    _tick.cancel();
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    int ms(int us) => ((us - trace.startUs) / 1000).round();
    final first = ms(
      _timings.first.timestampInMicroseconds(FramePhase.rasterFinish),
    );
    // print, not stdout: on Android only print reaches the log (logcat).
    void out(String line) => print(line); // ignore: avoid_print
    if (posterShown != null) {
      out(
        'KINOLUNE_STARTUP first_frame_ms=$first '
        'library_visible_ms=${ms(posterShown)}',
      );
    }
    out('KINOLUNE_START first_frame_ms=$first');
    out('KINOLUNE_START home_ms=${ms(homeShown)}');
    // Where the first frames went: building, or drawing on the GPU thread.
    for (final (i, t) in _timings.take(8).indexed) {
      final at = t.timestampInMicroseconds(FramePhase.buildStart);
      out(
        'KINOLUNE_START frame ${i + 1} at=${ms(at)} '
        'build=${t.buildDuration.inMilliseconds} '
        'wait=${(t.timestampInMicroseconds(FramePhase.rasterStart) - t.timestampInMicroseconds(FramePhase.buildFinish)) ~/ 1000} '
        'raster=${t.rasterDuration.inMilliseconds}',
      );
    }
    for (final line in trace.report()) {
      out('KINOLUNE_START $line');
    }
    if (exitAfter) unawaited(_leave());
  }

  /// In order, as when a person closes the window: after that the next start
  /// need not check the library first (UI-076), and that is the start people
  /// have.
  static Future<void> _leave() async {
    try {
      await WidgetsBinding.instance.handleRequestAppExit();
      await stdout.flush();
    } finally {
      exit(0);
    }
  }
}

/// True when library [Artwork] is in the tree: the Home hero, a card of a
/// row or the grid (on a phone the poster rows start below the fold).
bool _hasPoster() {
  var found = false;
  void visit(Element e) {
    if (found) return;
    if (e.widget is Artwork) {
      found = true;
      return;
    }
    e.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement?.visitChildren(visit);
  return found;
}

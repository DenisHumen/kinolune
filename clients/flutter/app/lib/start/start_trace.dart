// SPDX-License-Identifier: MPL-2.0
//
// UI-076: the trace of a start. Every step of the start has a name and goes
// through [StartTrace.step] (or [StartTrace.sync]); the trace keeps when it
// began and ended and how long it held the main thread. A few numbers per
// step: cheap enough to stay in release builds. The report goes only into
// the local diagnostics log (CORE-008, off by default) and, for
// measurements, to the console with KINOLUNE_STARTUP_PROBE.
//
// The order of the start and the rule for new services:
// docs/dev/app-start.md.

import 'dart:async';
import 'dart:developer' show Timeline;

import 'process_start.dart';

/// One named step of the start.
class StartStep {
  StartStep._(this.name, this.beginUs, {required this.beforeScreen});

  final String name;

  /// On the clock of [Timeline.now].
  final int beginUs;

  /// Begun before the first screen: the user waits for it.
  final bool beforeScreen;

  /// Null while the step runs.
  int? endUs;

  /// How long the step's code ran on the main thread, all together and at
  /// one go (what a frame would have waited for).
  int busyUs = 0, longestUs = 0;

  /// The step ended with an error.
  bool failed = false;
}

class StartTrace {
  StartTrace({int Function()? clock, int? processStart})
    : _clock = clock ?? (() => Timeline.now),
      _startUs = processStart;

  /// The app's own start; tests make theirs.
  static StartTrace instance = StartTrace();

  final int Function() _clock;
  int? _startUs;

  /// The process start on the trace's clock.
  int get startUs => _startUs ??= processStartMicros();

  final List<StartStep> steps = [];

  /// Moments by name (`main`, `run_app`, `home`), the first time only.
  final Map<String, int> marks = {};

  /// Set by the start right before `runApp`.
  bool screenShown = false;

  bool _reported = false;

  final _home = Completer<void>();

  void mark(String name) {
    marks.putIfAbsent(name, _clock);
    if (name == 'home' && !_home.isCompleted) _home.complete();
  }

  /// The first screen is built (the mark `home`). [atMost]: a start in the
  /// background builds none, and the services must come all the same.
  Future<void> homeBuilt({Duration atMost = const Duration(seconds: 1)}) =>
      _home.future.timeout(atMost, onTimeout: () {});

  /// Runs [body] as the step [name]. The zone counts the main thread time
  /// of everything the step starts, until the step ends.
  Future<T> step<T>(String name, Future<T> Function() body) async {
    final s = _begin(name);
    // Since when the step's code runs now; null while it waits.
    int? running;
    void count() {
      final from = running;
      if (from == null) return;
      running = null;
      final took = _clock() - from;
      s.busyUs += took;
      if (took > s.longestUs) s.longestUs = took;
    }

    R timed<R>(R Function() f) {
      if (s.endUs != null || running != null) return f();
      running = _clock();
      try {
        return f();
      } finally {
        count();
      }
    }

    final zone = Zone.current.fork(
      specification: ZoneSpecification(
        run: <R>(self, parent, zone, f) => timed(() => parent.run(zone, f)),
        runUnary: <R, A>(self, parent, zone, f, a) =>
            timed(() => parent.runUnary(zone, f, a)),
        runBinary: <R, A, B>(self, parent, zone, f, a, b) =>
            timed(() => parent.runBinary(zone, f, a, b)),
      ),
    );
    try {
      return await zone.run(body);
    } catch (_) {
      s.failed = true;
      rethrow;
    } finally {
      // What waited for the step may go on within the same call: that is
      // not its time any more.
      count();
      s.endUs = _clock();
    }
  }

  /// Runs [body], which holds the main thread, as the step [name].
  T sync<T>(String name, T Function() body) {
    final s = _begin(name);
    try {
      return body();
    } catch (_) {
      s.failed = true;
      rethrow;
    } finally {
      final end = s.endUs = _clock();
      s.busyUs = s.longestUs = end - s.beginUs;
    }
  }

  StartStep _begin(String name) {
    final s = StartStep._(name, _clock(), beforeScreen: !screenShown);
    steps.add(s);
    return s;
  }

  /// The report, one line per moment and step, times in milliseconds since
  /// the process started: names and numbers only, nothing of the user's.
  List<String> report() {
    String ms(int us) => (us / 1000).toStringAsFixed(1);
    String at(int us) => ms(us - startUs);
    return [
      for (final m in marks.entries) 'mark ${m.key} at=${at(m.value)}',
      for (final s in steps)
        'step ${s.name} at=${at(s.beginUs)} '
            'took=${s.endUs == null ? 'running' : ms(s.endUs! - s.beginUs)} '
            'busy=${ms(s.busyUs)} longest=${ms(s.longestUs)} '
            '${s.beforeScreen ? 'before' : 'after'}'
            '${s.failed ? ' failed' : ''}',
    ];
  }

  /// Gives the report to [write], once.
  void reportTo(void Function(String line) write) {
    if (_reported) return;
    _reported = true;
    report().forEach(write);
  }
}

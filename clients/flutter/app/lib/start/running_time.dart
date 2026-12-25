// SPDX-License-Identifier: MPL-2.0
//
// UI-076: a deadline that counts only while the app runs. A phone stops an
// app that is not on screen; its timers are due at once when it comes back,
// and a plain `timeout` gives up work that had no time to go on.

import 'dart:async';

const _tick = Duration(seconds: 1);

/// [work], or a [TimeoutException] after [atMost] of running time. [clock]
/// is replaceable in tests.
Future<T> withinRunningTime<T>(
  Future<T> work,
  Duration atMost, {
  Duration Function()? clock,
}) {
  final watch = Stopwatch()..start();
  final now = clock ?? () => watch.elapsed;
  final done = Completer<T>();
  var left = atMost;
  Timer? timer;
  void wait() {
    if (left <= Duration.zero) {
      done.completeError(TimeoutException('No answer', atMost));
      return;
    }
    final part = left < _tick ? left : _tick;
    final since = now();
    timer = Timer(part, () {
      // A tick much too late: the app was stopped, that time is not counted.
      if (now() - since < part + _tick) left -= part;
      wait();
    });
  }

  work.then(
    (v) {
      timer?.cancel();
      if (!done.isCompleted) done.complete(v);
    },
    onError: (Object e, StackTrace s) {
      timer?.cancel();
      if (!done.isCompleted) done.completeError(e, s);
    },
  );
  wait();
  return done.future;
}

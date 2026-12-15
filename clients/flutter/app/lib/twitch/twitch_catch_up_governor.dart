// SPDX-License-Identifier: MPL-2.0
//
// Steady live catch-up (BUG-069, TWI-048, ADR-0052). The owner saw the
// native live player hunt: «Задержка 4,5 с · 1,05×», then 1×, then 1,05×
// again every few seconds. The measured latency is a sawtooth (2 s
// segments: the program date-time under the playhead moves in steps) and
// the old policy reacted to every sample: above target + 1 s it sped up,
// at the target it stopped, and the next segment boundary started it again.
//
// [TwitchCatchUpGovernor] decides the rate from a smoothed latency:
// - the median of the last [TwitchCatchUpGovernor.window] of samples (the
//   sawtooth and single outliers do not move it);
// - a dead band: it starts only when the median stays above
//   `target + startMargin` for [TwitchCatchUpGovernor.startHold] (far
//   behind, above `target + fastMargin`: [TwitchCatchUpGovernor.farHold])
//   and stops at the target: in between nothing changes;
// - a smooth ramp: 1× → 1.025× → 1.05× and back, one step at most every
//   [TwitchCatchUpGovernor.stepEvery]; never above 1.05×, never below 1×;
// - after the last step down it does not speed up again for
//   [TwitchCatchUpGovernor.restartCooldown], even far behind, so speeding
//   up never follows slowing down within a short window (far behind,
//   «К эфиру» is offered anyway).
//
// Off, during an ad, after a rewind, with no latency or at a speed the
// user chose: 1× (or the user's speed) and the state starts over.

import 'dart:collection';

import 'package:flutter/foundation.dart';

import 'twitch_latency.dart';

/// The rate decision of one live player, fed one latency sample per poll.
class TwitchCatchUpGovernor {
  TwitchCatchUpGovernor({
    this.window = const Duration(seconds: 6),
    this.startHold = const Duration(seconds: 5),
    this.farHold = const Duration(seconds: 2),
    this.stepEvery = const Duration(seconds: 2),
    this.restartCooldown = const Duration(seconds: 30),
  });

  /// The rates of the ramp, slowest first. Never above 1.05× (pitch kept by
  /// mpv), never below 1×.
  static const steps = <double>[1.0, 1.025, 1.05];

  /// The highest catch-up rate.
  static double get maxRate => steps.last;

  /// Samples the median is taken over.
  final Duration window;

  /// The median stays above the band this long before catch-up starts.
  final Duration startHold;

  /// …or this long when far behind (above `target + fastMargin`).
  final Duration farHold;

  /// At most one rate step this often.
  final Duration stepEvery;

  /// After a step down, no step up this long.
  final Duration restartCooldown;

  final _samples = Queue<(DateTime, Duration)>();
  var _level = 0;
  var _catching = false;
  DateTime? _aboveSince;
  DateTime? _lastStep;
  DateTime? _steppedDownAt;

  /// Catching up (ramping up, at the top or about to ramp down).
  bool get catching => _catching;

  /// The smoothed latency the decision used last; null before 3 samples.
  Duration? get smoothed => _samples.length < 3 ? null : _median();

  /// [rate] is 1× or one of the ramp's (not a speed the user chose).
  static bool isOurs(double rate) => steps.any((r) => (r - rate).abs() < 1e-3);

  /// Forgets the samples and stops catching up (1×).
  void reset() {
    _samples.clear();
    _level = 0;
    _catching = false;
    _aboveSince = null;
    _lastStep = null;
  }

  /// The rate for the poll at [now]: [latency] is the latest sample,
  /// [current] the engine's rate, [active] false when catch-up must not
  /// run (switched off, an ad, a rewind).
  double next({
    required DateTime now,
    required Duration? latency,
    required TwitchCatchUpPolicy policy,
    required double current,
    required bool active,
  }) {
    if (!isOurs(current)) {
      // The user's speed: not ours to touch.
      reset();
      return current;
    }
    if (!active || latency == null) {
      reset();
      return 1.0;
    }
    if ((steps[_level] - current).abs() > 1e-3) {
      // Someone else set the rate ("go live" plays at 1× from the edge):
      // the old samples describe another position.
      reset();
      _level = steps.indexWhere((r) => (r - current).abs() < 1e-3);
    }
    _samples.addLast((now, latency));
    while (_samples.isNotEmpty && now.difference(_samples.first.$1) > window) {
      _samples.removeFirst();
    }
    final median = smoothed;
    if (median == null) return steps[_level];

    final far = median > policy.target + policy.fastMargin;
    if (!_catching) {
      if (median > policy.target + policy.startMargin) {
        final since = _aboveSince ??= now;
        final held = now.difference(since) >= (far ? farHold : startHold);
        final down = _steppedDownAt;
        final rested = down == null || now.difference(down) >= restartCooldown;
        if (held && rested) _catching = true;
      } else {
        _aboveSince = null;
      }
    } else if (median <= policy.target) {
      _catching = false;
      _aboveSince = null;
    }

    final want = _catching ? steps.length - 1 : 0;
    if (want != _level) {
      final last = _lastStep;
      if (last == null || now.difference(last) >= stepEvery) {
        final up = want > _level;
        _level += up ? 1 : -1;
        _lastStep = now;
        if (!up) _steppedDownAt = now;
      }
    }
    return steps[_level];
  }

  Duration _median() {
    final sorted = _samples.map((s) => s.$2.inMicroseconds).toList()..sort();
    final n = sorted.length;
    final m = n.isOdd
        ? sorted[n ~/ 2]
        : (sorted[n ~/ 2 - 1] + sorted[n ~/ 2]) ~/ 2;
    return Duration(microseconds: m);
  }

  @visibleForTesting
  int get level => _level;
}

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
// BUG-158: catching up plays what the player has loaded ahead, and nothing
// else. Most of the delay of many streams is not in the player: the
// streamer's encoder and Twitch hold it, and the low-latency target cannot
// be reached. Speeding up there emptied the cache, the picture stopped for
// a moment, the delay grew back and it all began again. So:
// - it speeds up only while the cache never falls below a reserve
//   ([TwitchCatchUpPolicy.reserve]) within [TwitchCatchUpGovernor.window],
//   with [TwitchCatchUpGovernor.startSpare] to spare, and stops when the
//   spare is used up;
// - a cache that ran dry raises the reserve for the rest of the session and
//   keeps 1× for [TwitchCatchUpGovernor.stallCooldown];
// - [TwitchCatchUpGovernor.reachable] is the delay this stream can get to:
//   the live bar measures «behind» from it.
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
    this.startSpare = const Duration(milliseconds: 1500),
    this.stallCooldown = const Duration(minutes: 2),
  });

  /// A cache shorter than this is a stall.
  static const dry = Duration(milliseconds: 200);

  /// The reserve grows by this with every stall, up to [maxExtra].
  static const extraStep = Duration(seconds: 1);
  static const maxExtra = Duration(seconds: 4);

  /// Catch-up starts with at least this much loaded over the reserve.
  final Duration startSpare;

  /// After the cache ran dry, no step up this long.
  final Duration stallCooldown;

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
  final _ahead = Queue<(DateTime, Duration)>();
  var _extra = Duration.zero;
  var _wasDry = false;
  DateTime? _stalledAt;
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

  /// What stalls have added to the reserve in this session.
  Duration get extraReserve => _extra;

  /// Loaded over the reserve at the lowest point of the window; null while
  /// the player does not say how much it holds.
  Duration? spare(TwitchCatchUpPolicy policy) {
    if (_ahead.isEmpty) return null;
    final least = _ahead.map((a) => a.$2).reduce((a, b) => a < b ? a : b);
    return least - policy.reserve - _extra;
  }

  /// The smallest delay this stream can be played with: the target, or what
  /// remains of the delay once the spare is played.
  Duration reachable(TwitchCatchUpPolicy policy) {
    final median = smoothed;
    final left = spare(policy);
    if (median == null || left == null) return policy.target;
    final floor = left.isNegative ? median : median - left;
    return floor > policy.target ? floor : policy.target;
  }

  /// Forgets the samples and stops catching up (1×). What stalls taught
  /// about the reserve stays.
  void reset() {
    _samples.clear();
    _ahead.clear();
    // A player that loads again starts empty: not a stall.
    _wasDry = true;
    _level = 0;
    _catching = false;
    _aboveSince = null;
    _lastStep = null;
  }

  /// The rate for the poll at [now]: [latency] is the latest sample,
  /// [current] the engine's rate, [active] false when catch-up must not
  /// run (switched off, an ad, a rewind). [ahead] is what the player has
  /// loaded ahead of the playhead; null when it does not say.
  double next({
    required DateTime now,
    required Duration? latency,
    required TwitchCatchUpPolicy policy,
    required double current,
    required bool active,
    Duration? ahead,
  }) {
    _watchCache(now, ahead);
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
    if (ahead != null) _ahead.addLast((now, ahead));
    while (_ahead.isNotEmpty && now.difference(_ahead.first.$1) > window) {
      _ahead.removeFirst();
    }
    while (_samples.isNotEmpty && now.difference(_samples.first.$1) > window) {
      _samples.removeFirst();
    }
    final median = smoothed;
    if (median == null) return steps[_level];

    final left = spare(policy);
    final far = median > policy.target + policy.fastMargin;
    if (!_catching) {
      if (median > policy.target + policy.startMargin &&
          (left == null || left >= startSpare)) {
        final since = _aboveSince ??= now;
        final held = now.difference(since) >= (far ? farHold : startHold);
        final down = _steppedDownAt;
        final rested = down == null || now.difference(down) >= restartCooldown;
        final stalled = _stalledAt;
        final calm =
            stalled == null || now.difference(stalled) >= stallCooldown;
        if (held && rested && calm) _catching = true;
      } else {
        _aboveSince = null;
      }
    } else if (median <= policy.target ||
        (left != null && left <= Duration.zero)) {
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

  /// Once per stall: the reserve was too small for this connection.
  void _watchCache(DateTime now, Duration? ahead) {
    if (ahead == null) return;
    final isDry = ahead < dry;
    if (isDry && !_wasDry && _samples.isNotEmpty) {
      _stalledAt = now;
      _catching = false;
      _aboveSince = null;
      if (_extra < maxExtra) _extra += extraStep;
    }
    _wasDry = isDry;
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

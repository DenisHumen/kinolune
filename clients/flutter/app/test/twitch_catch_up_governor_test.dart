// SPDX-License-Identifier: MPL-2.0
//
// BUG-069: the native live player must not hunt (1× ↔ 1.05× every few
// seconds) while catching up. Deterministic latency traces on a fake clock:
// a true latency that the rate pulls down, plus the 2 s segment sawtooth,
// seeded noise, single outliers, step changes (a rebuffer) and a slow
// drift. The assertions: no change near the band, one smooth cycle per
// real lag, bounded rate changes per minute, no speed-up shortly after a
// slow-down, never above 1.05× or below 1×.

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/twitch/twitch_latency.dart';

const _tick = Duration(milliseconds: 500);
const _policy = TwitchCatchUpPolicy.lowLatency; // target 3 s, band +1.5 s

/// One run of the governor over a simulated stream.
class _Sim {
  _Sim({
    required this.latency,
    this.jitter = 1.0,
    this.noise = 0.3,
    this.outlierEvery = 0,
    int seed = 7,
  }) : _random = Random(seed);

  /// The true latency in seconds (the rate pulls it down).
  double latency;

  /// Half the sawtooth of 2 s segments, seconds.
  final double jitter;

  /// ± uniform noise, seconds.
  final double noise;

  /// Every N-th sample is +3 s (0: none).
  final int outlierEvery;
  final Random _random;
  final governor = TwitchCatchUpGovernor();
  var now = DateTime.utc(2026, 12, 4, 12);
  var rate = 1.0;
  var _n = 0;

  /// (seconds since start, rate) after every tick.
  final rates = <(double, double)>[];
  final measured = <double>[];

  double get _t => rates.length * _tick.inMilliseconds / 1000;

  /// Plays [d]; [drift] seconds of latency added per second of play (a
  /// slow network); [step] added once at the start.
  void play(Duration d, {double drift = 0, double step = 0}) {
    latency += step;
    final ticks = d.inMilliseconds ~/ _tick.inMilliseconds;
    for (var i = 0; i < ticks; i++) {
      final dt = _tick.inMilliseconds / 1000;
      now = now.add(_tick);
      latency += (1 - rate) * dt + drift * dt;
      _n++;
      final phase = (_t % 2.0) - 1.0; // the segment sawtooth
      var m =
          latency +
          phase * jitter +
          (_random.nextDouble() * 2 - 1) * noise;
      if (outlierEvery > 0 && _n % outlierEvery == 0) m += 3;
      measured.add(m);
      rate = governor.next(
        now: now,
        latency: Duration(microseconds: (m * 1e6).round()),
        policy: _policy,
        current: rate,
        active: true,
      );
      rates.add((_t, rate));
    }
  }

  /// The moments the rate changed: (time, from, to).
  List<(double, double, double)> get changes {
    final out = <(double, double, double)>[];
    var last = 1.0;
    for (final (t, r) in rates) {
      if ((r - last).abs() > 1e-9) out.add((t, last, r));
      last = r;
    }
    return out;
  }

  /// The most changes within any 60 s.
  int get maxChangesPerMinute {
    final c = changes;
    var most = 0;
    for (var i = 0; i < c.length; i++) {
      final n = c.where((x) => x.$1 >= c[i].$1 && x.$1 < c[i].$1 + 60).length;
      most = max(most, n);
    }
    return most;
  }

  /// No speed-up within [window] seconds after a slow-down.
  bool noReversalWithin(double window) {
    final c = changes;
    for (var i = 0; i < c.length; i++) {
      final down = c[i].$3 < c[i].$2;
      if (!down) continue;
      for (final x in c.skip(i + 1)) {
        if (x.$1 - c[i].$1 >= window) break;
        if (x.$3 > x.$2) return false;
      }
    }
    return true;
  }

  void expectBounded() {
    for (final (_, r) in rates) {
      expect(r, inInclusiveRange(1.0, 1.05));
    }
    for (final (_, from, to) in changes) {
      expect((to - from).abs(), lessThanOrEqualTo(0.025 + 1e-9));
    }
  }
}

void main() {
  test('near the band: jitter and outliers never change the rate', () {
    // 4.2 s true latency (band ends at 4.5 s), ±1 s sawtooth, noise and a
    // +3 s outlier every 9th sample: the old policy flipped here every
    // couple of seconds.
    final s = _Sim(latency: 4.2, outlierEvery: 9)
      ..play(const Duration(minutes: 10));
    expect(s.changes, isEmpty);
    expect(s.measured.where((m) => m > 4.0).length, greaterThan(100));
  });

  test('a step to 5.5 s: one smooth cycle back to the target', () {
    final s = _Sim(latency: 3)
      ..play(const Duration(seconds: 60))
      ..play(const Duration(minutes: 4), step: 2.5);
    s.expectBounded();
    final c = s.changes;
    expect(c.map((x) => x.$3).toList(), [1.025, 1.05, 1.025, 1.0]);
    // It waits for the hold, not the first high sample.
    expect(c.first.$1, greaterThanOrEqualTo(60 + 5));
    expect(s.latency, inInclusiveRange(2.6, 3.2));
    expect(s.rates.last.$2, 1.0);
  });

  test('far behind: starts after the short hold', () {
    final s = _Sim(latency: 15)..play(const Duration(seconds: 6));
    expect(s.changes.first.$1, lessThanOrEqualTo(4.0));
    expect(s.rates.last.$2, greaterThan(1.0));
  });

  test('slow drift: bounded changes per minute, no hunting', () {
    // The network loses 0.02 s per second: catch-up cycles come back, but
    // each is a whole ramp and they never alternate quickly.
    final s = _Sim(latency: 3, outlierEvery: 13)
      ..play(const Duration(minutes: 15), drift: 0.02);
    s.expectBounded();
    expect(s.changes, isNotEmpty);
    expect(s.maxChangesPerMinute, lessThanOrEqualTo(4));
    expect(s.noReversalWithin(30), isTrue);
    // The latency stays near the band (it never runs away).
    expect(s.latency, lessThan(3 + 1.5 + 1.5));
  });

  test('repeated steps: no speed-up within 30 s of a slow-down', () {
    final s = _Sim(latency: 3);
    for (var i = 0; i < 6; i++) {
      s.play(const Duration(seconds: 50), step: 2.0);
    }
    s.expectBounded();
    expect(s.noReversalWithin(30), isTrue);
    expect(s.maxChangesPerMinute, lessThanOrEqualTo(4));
  });

  group('the rules around it', () {
    final t0 = DateTime.utc(2026, 12, 4, 12);
    Duration sec(double s) => Duration(milliseconds: (s * 1000).round());

    double feed(
      TwitchCatchUpGovernor g,
      double seconds, {
      required double current,
      bool active = true,
      double latency = 12,
      double start = 0,
    }) {
      var r = current;
      for (var t = start; t < start + seconds; t += 0.5) {
        r = g.next(
          now: t0.add(sec(t)),
          latency: sec(latency),
          policy: _policy,
          current: r,
          active: active,
        );
      }
      return r;
    }

    test('a speed the user chose stays', () {
      final g = TwitchCatchUpGovernor();
      expect(feed(g, 10, current: 1.5), 1.5);
      expect(feed(g, 10, current: 0.75), 0.75);
    });

    test('off, an ad or no latency: 1× at once', () {
      final g = TwitchCatchUpGovernor();
      expect(feed(g, 6, current: 1.0), 1.05);
      expect(feed(g, 0.5, current: 1.05, active: false, start: 6), 1.0);
      expect(g.catching, isFalse);
      final h = TwitchCatchUpGovernor();
      expect(feed(h, 6, current: 1.0), 1.05);
      expect(
        h.next(
          now: t0.add(sec(7)),
          latency: null,
          policy: _policy,
          current: 1.05,
          active: true,
        ),
        1.0,
      );
    });

    test('"go live" set 1× from outside: starts over', () {
      final g = TwitchCatchUpGovernor();
      expect(feed(g, 6, current: 1.0), 1.05);
      // At the edge now: 3 s, the engine plays 1×.
      expect(feed(g, 20, current: 1.0, latency: 3, start: 6), 1.0);
      expect(g.catching, isFalse);
    });

    test('isOurs', () {
      expect(TwitchCatchUpGovernor.isOurs(1.0), isTrue);
      expect(TwitchCatchUpGovernor.isOurs(1.025), isTrue);
      expect(TwitchCatchUpGovernor.isOurs(1.05), isTrue);
      expect(TwitchCatchUpGovernor.isOurs(1.1), isFalse);
      expect(TwitchCatchUpGovernor.maxRate, 1.05);
    });
  });
}

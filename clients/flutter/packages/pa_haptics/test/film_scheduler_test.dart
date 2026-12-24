// SPDX-License-Identifier: MPL-2.0
//
// PLAY-023: the vibration against a made-up clock of the sound.

import 'package:flutter_test/flutter_test.dart';
import 'package:pa_haptics/pa_haptics.dart';

HapticFrame frame(double t, {double intensity = 0.5, bool hit = false}) =>
    HapticFrame(
      HapticPoint(t, intensity, 0.2),
      hit ? HapticPoint(t, 0.9, 0.5) : null,
    );

void main() {
  late HapticScheduler s;

  /// Frames every 10 ms from [from] to [to].
  void fill(double from, double to, {double intensity = 0.5}) {
    for (var t = from; t < to - 1e-9; t += 0.01) {
      s.add(frame(t, intensity: intensity));
    }
  }

  void play(double media, double at, {double rate = 1}) =>
      s.clock(media: media, at: at, rate: rate, running: true);

  setUp(() => s = HapticScheduler());

  test('nothing before the clock is known', () {
    fill(0, 1);
    expect(s.pump(0), isNull);
    expect(s.heardAt(0), isNull);
  });

  test('gives out 100 ms ahead, each frame once, without a gap', () {
    play(0, 100);
    fill(0, 0.3);
    final a = s.pump(100)!;
    expect(a.points.first.time, 100);
    expect(a.points.last.time, closeTo(100.1, 1e-6));
    final b = s.pump(100.035)!;
    expect(b.points.first, a.points.last, reason: 'the curve goes on');
    expect(b.points[1].time, closeTo(100.11, 1e-6));
    expect(b.points.last.time, closeTo(100.13, 1e-6));
    expect(s.pump(100.035), isNull);
  });

  test('a hit is planned to the millisecond', () {
    play(5, 100);
    s.add(frame(5.05, hit: true));
    expect(s.pump(100)!.hits.single.time, closeTo(100.05, 1e-9));
  });

  test('double speed: half the time', () {
    play(0, 100, rate: 2);
    s.add(frame(0.1, hit: true));
    expect(s.pump(100)!.hits.single.time, closeTo(100.05, 1e-9));
  });

  test('a clock without the output latency is told of it', () {
    s.outputLatency = 0.15;
    play(0, 100);
    s.add(frame(0, hit: true));
    expect(s.pump(100), isNull);
    expect(s.pump(100.06)!.hits.single.time, closeTo(100.15, 1e-9));
  });

  test('pause takes back, resuming plays the rest at its new time', () {
    play(0, 100);
    s.add(frame(0.02));
    s.add(frame(0.08, hit: true));
    expect(s.pump(100)!.hits, hasLength(1));
    expect(s.pause(100.03), isTrue);
    expect(s.pump(100.05), isNull);
    expect(s.pause(100.06), isFalse);

    play(0.03, 200);
    final again = s.pump(200)!;
    expect(again.hits.single.time, closeTo(200.05, 1e-6));
    expect(again.points, hasLength(1), reason: 'the felt one stays felt');
  });

  test('another speed takes back and plans anew', () {
    play(0, 100);
    s.add(frame(0.08, hit: true));
    s.pump(100);
    expect(s.clock(media: 0.02, at: 100.02, rate: 2, running: true), isTrue);
    expect(s.pump(100.02)!.hits.single.time, closeTo(100.05, 1e-6));
  });

  test('seek: the old place is forgotten', () {
    play(0, 100);
    fill(0, 0.3);
    s.pump(100);
    s.reset();
    expect(s.pump(100.01), isNull);
    play(60, 101);
    s.add(frame(60.02, hit: true));
    expect(s.pump(101)!.hits.single.time, closeTo(101.02, 1e-6));
  });

  test('back in time without a word: old frames give way', () {
    play(50, 100);
    fill(50.2, 50.4);
    s.add(frame(10, hit: true));
    expect(
      s.clock(media: 10, at: 100, rate: 1, running: true),
      isTrue,
      reason: 'the clock jumped',
    );
    final batch = s.pump(100)!;
    expect(batch.hits.single.time, closeTo(100, 1e-6));
    expect(batch.points, hasLength(1));
  });

  test('late frames are left out', () {
    play(1, 100);
    s.add(frame(0.95, hit: true));
    s.add(frame(1.05));
    final batch = s.pump(100)!;
    expect(batch.hits, isEmpty);
    expect(batch.points, hasLength(1));
  });

  test('small errors of the clock are smoothed, a drift is followed', () {
    play(0, 100);
    // Jitter of 4 ms moves the plan by less than a millisecond.
    expect(s.clock(media: 1.004, at: 101, rate: 1, running: true), isFalse);
    expect(s.heardAt(2), closeTo(102, 0.001));
    // 30 ms off, as after a stall: within 3 ms after a few readings.
    for (var i = 2; i < 6; i++) {
      expect(
        s.clock(media: i - 0.03, at: 100.0 + i, rate: 1, running: true),
        isFalse,
      );
    }
    expect(s.heardAt(5), closeTo(105.03, 0.006));
  });

  test('strength scales, silence rests the motor', () {
    s.strength = 0.5;
    play(0, 100);
    s.add(frame(0, intensity: 0.8, hit: true));
    fill(0.01, 0.3, intensity: 0);
    final first = s.pump(100)!;
    expect(first.points.first.intensity, closeTo(0.4, 1e-9));
    expect(first.hits.single.intensity, closeTo(0.45, 1e-9));
    expect(first.points.last.intensity, 0);
    expect(first.ends, isFalse);
    expect(s.pump(100.1)!.ends, isTrue);
    expect(s.pump(100.2), isNull, reason: 'silence costs nothing');
  });

  test('quiet film: nothing is sent at all', () {
    play(0, 100);
    fill(0, 1, intensity: 0.01);
    for (var i = 0; i < 30; i++) {
      expect(s.pump(100 + i * 0.03), isNull);
    }
  });
}

// SPDX-License-Identifier: MPL-2.0
//
// PLAY-023: the analyser on synthetic sound.

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:pa_haptics/pa_haptics.dart';

const rate = 48000;

List<double> tone(double hz, double seconds, double amplitude) => [
  for (var i = 0; i < (seconds * rate).round(); i++)
    amplitude * math.sin(2 * math.pi * hz * i / rate),
];

List<double> silence(double seconds) =>
    List.filled((seconds * rate).round(), 0);

/// A click that dies away within a few milliseconds.
List<double> impulse(double amplitude) => [
  for (var i = 0; i < 0.03 * rate; i++)
    amplitude * math.exp(-i / rate / 0.006) * (i.isEven ? 1 : -1),
];

/// Syllables: noise without bass, swelling four times a second.
List<double> speech(double seconds, {double amplitude = 0.12}) {
  final random = math.Random(7);
  var last = 0.0;
  return [
    for (var i = 0; i < (seconds * rate).round(); i++)
      () {
        final white = random.nextDouble() * 2 - 1;
        // The difference of neighbours takes the lows away.
        final x = (white - last) / 2;
        last = white;
        final swell = math.pow(math.sin(math.pi * 4 * i / rate), 2);
        return amplitude * swell * x;
      }(),
  ];
}

List<HapticFrame> analyse(
  List<double> samples, {
  EnvelopeAnalyzer? analyzer,
  int channels = 1,
}) {
  final a = analyzer ?? EnvelopeAnalyzer();
  final meter = PcmWindowMeter(sampleRate: rate, channels: channels);
  return [for (final w in meter.add(samples)) a.add(w)];
}

void main() {
  group('PcmWindowMeter', () {
    test('windows of 12 ms, their time is the middle', () {
      final w = PcmWindowMeter(sampleRate: rate, start: 10).add(silence(0.1));
      expect(w, hasLength(8));
      expect(w.first.duration, closeTo(0.012, 1e-9));
      expect(w.first.time, closeTo(10.006, 1e-9));
      expect(w[1].time - w[0].time, closeTo(0.012, 1e-9));
      expect(w.first.full, SoundWindow.silence);
      expect(w.first.low, SoundWindow.silence);
    });

    test('bass passes the low band, a high tone does not', () {
      final bass = PcmWindowMeter(sampleRate: rate).add(tone(50, 0.5, 0.5));
      final high = PcmWindowMeter(sampleRate: rate).add(tone(2000, 0.5, 0.5));
      double mean(Iterable<double> v) => v.reduce((a, b) => a + b) / v.length;
      // -9 dBFS RMS for a sine of 0.5.
      expect(mean(high.map((w) => w.full)), closeTo(-9, 0.5));
      expect(mean(high.skip(10).map((w) => w.low)), lessThan(-45));
      expect(mean(bass.skip(10).map((w) => w.full - w.low)), closeTo(0, 1));
    });

    test('pieces of any size give the same windows', () {
      final sound = tone(80, 0.2, 0.4);
      final whole = PcmWindowMeter(sampleRate: rate).add(sound);
      final meter = PcmWindowMeter(sampleRate: rate);
      final parts = [
        for (var i = 0; i < sound.length; i += 777)
          ...meter.add(sound.sublist(i, math.min(i + 777, sound.length))),
      ];
      expect(parts.map((w) => '$w'), whole.map((w) => '$w'));
    });

    test('the subwoofer channel of 5.1 counts in full', () {
      final lfe = tone(50, 0.2, 0.5);
      final sound = [
        for (final x in lfe) ...[0.0, 0.0, 0.0, x, 0.0, 0.0],
      ];
      final six = PcmWindowMeter(sampleRate: rate, channels: 6).add(sound);
      final one = PcmWindowMeter(sampleRate: rate).add(lfe);
      expect(six.map((w) => '$w'), one.map((w) => '$w'));
    });
  });

  group('EnvelopeAnalyzer', () {
    test('silence gives nothing', () {
      final f = analyse(silence(2));
      expect(f.every((f) => f.point.intensity == 0 && f.hit == null), isTrue);
    });

    test('a 50 Hz tone is a strong and dull vibration', () {
      final f = analyse(tone(50, 0.5, 0.6));
      final late = f.skip(5).take(20);
      expect(late.every((f) => f.point.intensity > 0.8), isTrue);
      expect(late.every((f) => f.point.sharpness < 0.2), isTrue);
    });

    test('attack within a window, release about 80 ms', () {
      final f = analyse([
        ...silence(0.3),
        ...tone(60, 0.3, 0.6),
        ...silence(0.5),
      ]);
      double at(double t) => f.lastWhere((f) => f.time <= t).point.intensity;
      expect(at(0.295), 0);
      expect(at(0.335), greaterThan(0.7));
      final end = at(0.594);
      // One time constant after the end; the low-pass rings a little itself.
      expect(at(0.69) / end, inInclusiveRange(0.2, 0.6));
      expect(at(0.95), lessThan(0.04));
    });

    test('each impulse is one hit, at its time', () {
      final f = analyse([
        for (var i = 0; i < 5; i++) ...[...silence(0.5), ...impulse(0.9)],
      ]);
      final hits = [for (final x in f) ?x.hit];
      expect(hits, hasLength(5));
      for (final (i, h) in hits.indexed) {
        expect(h.time, closeTo(0.5 + i * 0.53, 0.013));
        expect(h.intensity, inInclusiveRange(0.4, 1));
        expect(h.sharpness, greaterThan(0.4), reason: 'a click is sharp');
      }
    });

    test('a burst of impulses is thinned out', () {
      final f = analyse([
        ...silence(0.5),
        for (var i = 0; i < 40; i++) ...[...impulse(0.9), ...silence(0.02)],
      ]);
      final hits = [for (final x in f) ?x.hit];
      // Two seconds: the first allowance and then five a second.
      expect(hits.length, lessThanOrEqualTo(15));
      for (var i = 1; i < hits.length; i++) {
        expect(
          hits[i].time - hits[i - 1].time,
          greaterThanOrEqualTo(EnvelopeAnalyzer.hitGap - 1e-9),
        );
      }
    });

    test('speech does not hum in the hand', () {
      final f = analyse(speech(6));
      final loudest = f.skip(80).map((f) => f.point.intensity).reduce(math.max);
      expect(loudest, lessThan(0.1));
    });

    test('a long loud scene fades instead of ringing', () {
      final f = analyse(tone(50, 12, 0.6));
      final early = f[20].point.intensity;
      final late = f.last.point.intensity;
      expect(late, lessThan(early * 0.7));
    });

    test('loud scenes only: a soft bass is left out, a loud one stays', () {
      double peak(double amplitude, {required bool loudOnly}) => analyse(
        [...speech(2), ...tone(50, 0.3, amplitude)],
        analyzer: EnvelopeAnalyzer(loudOnly: loudOnly),
      ).map((f) => f.point.intensity).reduce(math.max);
      expect(peak(0.04, loudOnly: false), greaterThan(0.1));
      expect(peak(0.04, loudOnly: true), 0);
      expect(peak(0.7, loudOnly: true), greaterThan(0.5));
    });

    test('a jump in time forgets the envelope', () {
      final a = EnvelopeAnalyzer();
      SoundWindow w(double t, double low) =>
          SoundWindow(time: t, duration: 0.012, full: low, low: low, peak: low);
      for (var i = 0; i < 20; i++) {
        a.add(w(i * 0.012, -10));
      }
      expect(a.add(w(60, SoundWindow.silence)).point.intensity, 0);
    });
  });
}

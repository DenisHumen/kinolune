// SPDX-License-Identifier: MPL-2.0
//
// PLAY-023: the sound of a film, measured in short windows. An engine that
// gives samples uses [PcmWindowMeter]; libmpv measures the same numbers with
// its own filters (pa_player, `MpvLevelTap`).

import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// Level of one window of sound (10–20 ms), in dBFS of the mono sum.
@immutable
class SoundWindow {
  const SoundWindow({
    required this.time,
    required this.duration,
    required this.full,
    required this.low,
    required this.peak,
  });

  /// The level that stands for silence.
  static const double silence = -120;

  /// The middle of the window, seconds on the file's timeline.
  final double time;

  /// Seconds.
  final double duration;

  /// RMS of the whole band.
  final double full;

  /// RMS below [PcmWindowMeter.lowBand].
  final double low;

  /// The highest sample.
  final double peak;

  @override
  String toString() =>
      'SoundWindow(${time.toStringAsFixed(3)} s, full ${full.toStringAsFixed(1)}, '
      'low ${low.toStringAsFixed(1)}, peak ${peak.toStringAsFixed(1)})';
}

/// Turns PCM into [SoundWindow]s: mono sum, RMS and peak per window, and the
/// RMS of the bass after a second-order low-pass.
class PcmWindowMeter {
  PcmWindowMeter({
    required this.sampleRate,
    this.channels = 1,
    List<double>? weights,
    this.start = 0,
  }) : assert(sampleRate > 0 && channels > 0),
       _weights = weights ?? mixWeights(channels),
       _size = math.max(1, (sampleRate * window).round()) {
    assert(_weights.length == channels);
    // RBJ low-pass, Q = 1/√2.
    final w = 2 * math.pi * lowBand / sampleRate;
    final alpha = math.sin(w) / math.sqrt2;
    final a0 = 1 + alpha;
    _b0 = (1 - math.cos(w)) / 2 / a0;
    _b1 = (1 - math.cos(w)) / a0;
    _a1 = -2 * math.cos(w) / a0;
    _a2 = (1 - alpha) / a0;
  }

  /// Seconds of sound in a window.
  static const double window = 0.012;

  /// Hz; explosions, blows and the bass are below it.
  static const double lowBand = 120;

  final int sampleRate;
  final int channels;

  /// The time of the first sample, seconds.
  final double start;

  final List<double> _weights;
  final int _size;
  late final double _b0, _b1, _a1, _a2;
  double _z1 = 0, _z2 = 0;

  int _frames = 0;
  int _filled = 0;
  double _sum = 0, _lowSum = 0, _peak = 0;

  /// Weights of the mono sum, in WAVE channel order. The subwoofer (LFE)
  /// counts in full: it carries the explosions.
  static List<double> mixWeights(int channels) => switch (channels) {
    1 => const [1],
    2 => const [math.sqrt1_2, math.sqrt1_2],
    // FL FR FC LFE BL BR.
    6 => const [math.sqrt1_2, math.sqrt1_2, 1, 1, .5, .5],
    // FL FR FC LFE BL BR SL SR.
    8 => const [math.sqrt1_2, math.sqrt1_2, 1, 1, .5, .5, .5, .5],
    _ => List.filled(channels, 1 / math.sqrt(channels)),
  };

  /// Measures interleaved [samples] (±1); an unfinished window waits for the
  /// next call.
  List<SoundWindow> add(List<double> samples) {
    final out = <SoundWindow>[];
    for (var i = 0; i + channels <= samples.length; i += channels) {
      var x = 0.0;
      for (var c = 0; c < channels; c++) {
        x += samples[i + c] * _weights[c];
      }
      final low = _b0 * x + _z1;
      _z1 = _b1 * x - _a1 * low + _z2;
      _z2 = _b0 * x - _a2 * low;
      _sum += x * x;
      _lowSum += low * low;
      _peak = math.max(_peak, x.abs());
      _filled++;
      if (_filled < _size) continue;
      out.add(
        SoundWindow(
          time: start + (_frames + _size / 2) / sampleRate,
          duration: _size / sampleRate,
          full: decibels(math.sqrt(_sum / _size)),
          low: decibels(math.sqrt(_lowSum / _size)),
          peak: decibels(_peak),
        ),
      );
      _frames += _size;
      _filled = 0;
      _sum = _lowSum = _peak = 0;
    }
    return out;
  }

  /// dBFS of a linear level, never below [SoundWindow.silence].
  static double decibels(double level) => level <= 1e-6
      ? SoundWindow.silence
      : math.max(SoundWindow.silence, 20 * math.log(level) / math.ln10);
}

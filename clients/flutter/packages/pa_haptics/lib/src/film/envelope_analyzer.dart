// SPDX-License-Identifier: MPL-2.0
//
// PLAY-023: what the hand should feel for the sound of a film. Pure code, no
// platform and no clock: windows in, frames out.

import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'sound_window.dart';

/// The vibration at a moment: how strong and how sharp, both 0..1.
@immutable
class HapticPoint {
  const HapticPoint(this.time, this.intensity, this.sharpness);

  /// Seconds: on the file's timeline from the analyser, on the device's
  /// clock in a [HapticBatch].
  final double time;
  final double intensity;
  final double sharpness;

  @override
  bool operator ==(Object other) =>
      other is HapticPoint &&
      other.time == time &&
      other.intensity == intensity &&
      other.sharpness == sharpness;

  @override
  int get hashCode => Object.hash(time, intensity, sharpness);

  @override
  String toString() =>
      '(${time.toStringAsFixed(3)}: ${intensity.toStringAsFixed(2)}, '
      '${sharpness.toStringAsFixed(2)})';
}

/// One window of the film as vibration: a point of the envelope and, where
/// something hits, a separate short blow.
@immutable
class HapticFrame {
  const HapticFrame(this.point, [this.hit]);

  final HapticPoint point;
  final HapticPoint? hit;

  double get time => point.time;
}

/// Follows the bass with a fast attack and a slow release, and finds blows.
///
/// Everything is measured against [reference], the loudness of the last
/// seconds: a thump in a quiet scene is felt, and a long loud scene fades
/// instead of ringing in the hand.
class EnvelopeAnalyzer {
  EnvelopeAnalyzer({this.loudOnly = false});

  /// «Только громкие сцены»: the thresholds are higher.
  bool loudOnly;

  static const double attack = 0.005;
  static const double release = 0.080;

  /// The bass this far below [reference] is not felt (dB)…
  static const double _bassFloor = -6;

  /// …and this many dB above that floor it is felt in full.
  static const double _bassRange = 18;

  /// No vibration for a bass quieter than this, whatever the scene.
  static const double _quietest = -50;
  static const double _quietestLoudOnly = -30;
  static const double _loudOnlyStep = 8;

  /// A blow: this far above [reference] and above the last moments.
  static const double _hitAboveScene = 8;
  static const double _hitAboveMoment = 9;
  static const double _hitRise = 3;

  /// The shortest time between two blows, and how many a second at most.
  static const double hitGap = 0.090;
  static const double hitsPerSecond = 5;

  /// The loudness of the scene (dBFS): rises in seconds, falls slowly.
  double get reference => _reference;
  double _reference = -30;

  double _envelope = 0;
  double _momentPower = 0;
  double _previous = SoundWindow.silence;
  double _lastHit = double.negativeInfinity;
  double _allowance = hitsPerSecond;
  double? _expected;

  /// The sound jumped (a seek, another track): what was heard just before
  /// says nothing any more. The loudness of the film stays.
  void reset() {
    _envelope = 0;
    _momentPower = 0;
    _previous = SoundWindow.silence;
    _lastHit = double.negativeInfinity;
    _expected = null;
  }

  HapticFrame add(SoundWindow w) {
    final expected = _expected;
    if (expected != null && (w.time - expected).abs() > 0.05) reset();
    _expected = w.time + w.duration;

    final step = loudOnly ? _loudOnlyStep : 0.0;
    final audible = w.low > (loudOnly ? _quietestLoudOnly : _quietest);
    final target = audible
        ? ((w.low - _reference - _bassFloor - step) / _bassRange).clamp(
            0.0,
            1.0,
          )
        : 0.0;
    _envelope +=
        (target - _envelope) *
        _share(w.duration, target > _envelope ? attack : release);

    // Dull for the bass alone, sharper the more there is above it.
    final sharpness = 0.1 + (w.full - w.low).clamp(0.0, 24.0) / 24 * 0.6;

    final hit = _hit(w, step, sharpness);

    _momentPower +=
        (math.pow(10, w.full / 10).toDouble() - _momentPower) *
        _share(w.duration, 0.15);
    _previous = w.full;
    if (w.full > -55) {
      _reference +=
          (w.full - _reference) *
          _share(w.duration, w.full > _reference ? 3 : 20);
      _reference = _reference.clamp(-45.0, -12.0);
    }
    return HapticFrame(HapticPoint(w.time, _envelope, sharpness), hit);
  }

  HapticPoint? _hit(SoundWindow w, double step, double sharpness) {
    _allowance = math.min(
      hitsPerSecond,
      _allowance + w.duration * hitsPerSecond,
    );
    final above = w.full - _reference - _hitAboveScene - step;
    final moment = _momentPower <= 1e-12
        ? SoundWindow.silence
        : 10 * math.log(_momentPower) / math.ln10;
    if (above < 0 ||
        w.full < moment + _hitAboveMoment ||
        w.full < _previous + _hitRise ||
        w.time - _lastHit < hitGap ||
        _allowance < 1) {
      return null;
    }
    _lastHit = w.time;
    _allowance -= 1;
    return HapticPoint(
      w.time,
      0.4 + 0.6 * (above / 14).clamp(0.0, 1.0),
      sharpness,
    );
  }

  /// How far a value goes to its target in [dt] with the time constant [tau].
  static double _share(double dt, double tau) => 1 - math.exp(-dt / tau);
}

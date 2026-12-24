// SPDX-License-Identifier: MPL-2.0
//
// PLAY-023: ties the vibration to the clock of the sound. Pure code: the
// caller brings the time.

import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'envelope_analyzer.dart';

/// Vibration for the next moments; times are seconds of the device's clock.
@immutable
class HapticBatch {
  const HapticBatch({
    this.points = const [],
    this.hits = const [],
    this.ends = false,
  });

  /// The envelope, in order; lines between the points.
  final List<HapticPoint> points;

  /// Short blows.
  final List<HapticPoint> hits;

  /// Silence follows the last point: the motor may rest.
  final bool ends;

  bool get isEmpty => points.isEmpty && hits.isEmpty && !ends;
}

/// Holds the frames the analyser found ahead of the sound and gives them out
/// up to [horizon] before they are heard.
///
/// The clock is that of the sound being heard now ([clock]); an engine whose
/// clock leaves out the latency of the output passes it as [outputLatency].
class HapticScheduler {
  HapticScheduler({this.horizon = 0.100, this.outputLatency = 0});

  /// Seconds a batch is sent before it is felt.
  final double horizon;

  /// Seconds between the clock and the ear, if the clock does not know them.
  double outputLatency;

  /// 0..1 of the setting.
  double strength = 1;

  /// A blow later than this is left out: late is worse than nothing.
  static const double _late = 0.010;

  /// Frames this far ahead belong to a place the film has left.
  static const double _far = 5;

  /// The clock and the sound differ by more: the film has jumped.
  static const double _jump = 0.120;

  /// A weaker vibration is not felt and only costs the battery.
  static const double _faintest = 0.04;

  /// The motor rests after this much silence.
  static const double _rest = 0.150;

  /// About ten seconds of windows.
  static const int _most = 800;

  final List<HapticFrame> _pending = [];
  final List<HapticFrame> _sent = [];

  double? _media;
  double _at = 0;
  double _rate = 1;
  bool _running = false;

  bool _sounding = false;
  HapticPoint? _last;
  double? _quietSince;

  bool get running => _running && _media != null;

  /// When the sound at [media] is heard; null while the clock is unknown.
  double? heardAt(double media) {
    final anchor = _media;
    return anchor == null
        ? null
        : _at + (media - anchor) / _rate + outputLatency;
  }

  double? _mediaAt(double now) {
    final anchor = _media;
    if (anchor == null) return null;
    return _running ? anchor + (now - _at) * _rate : anchor;
  }

  /// The sound at [media] is heard at [at]. True: what was already given out
  /// is wrong now (a pause, another speed, a jump) and must be taken back.
  bool clock({
    required double media,
    required double at,
    required double rate,
    required bool running,
  }) {
    assert(rate > 0);
    final predicted = _mediaAt(at);
    final was = _running;
    final steady = was && running && rate == _rate && predicted != null;
    final error = predicted == null ? 0.0 : (media - predicted) / rate;
    if (steady && error.abs() <= _jump) {
      // Readings are a few milliseconds off either way: follow slowly, but
      // catch up with a real shift.
      final gain = error.abs() > 0.015 ? 0.7 : 0.2;
      _media = predicted + (media - predicted) * gain;
      _at = at;
      return false;
    }
    _media = media;
    _at = at;
    _rate = rate;
    _running = running;
    if (!was || predicted == null) return false;
    _takeBack(predicted);
    return true;
  }

  /// The playback stopped now, at a place the clock already knows. True as
  /// in [clock].
  bool pause(double now) {
    final media = _mediaAt(now);
    if (!_running || media == null) return false;
    return clock(media: media, at: now, rate: _rate, running: false);
  }

  /// The film is at another place: nothing of the old one counts.
  void reset() {
    _pending.clear();
    _sent.clear();
    _media = null;
    _running = false;
    _rested();
  }

  void add(HapticFrame frame) {
    // The sound went back (a seek): what waited from there on is old.
    while (_pending.isNotEmpty && _pending.last.time >= frame.time) {
      _pending.removeLast();
    }
    // Without a clock nothing is given out; do not keep the whole film.
    if (_pending.length >= _most) _pending.removeAt(0);
    _pending.add(frame);
  }

  /// What is to be felt up to [horizon] from [now]; null: nothing new.
  HapticBatch? pump(double now) {
    if (!running) return null;
    _sent.removeWhere((f) => heardAt(f.time)! < now);
    final points = <HapticPoint>[];
    final hits = <HapticPoint>[];
    final before = _last;
    var ends = false;
    var used = 0;
    for (final frame in _pending) {
      final heard = heardAt(frame.time)!;
      if (heard > now + horizon) {
        // In order: the rest is as far away.
        if (used == 0 && heard > now + _far) used = _pending.length;
        break;
      }
      used++;
      if (heard < now - _late) continue;
      _sent.add(frame);
      final time = math.max(heard, now);
      final hit = frame.hit;
      if (hit != null && hit.intensity * strength >= _faintest) {
        hits.add(HapticPoint(time, hit.intensity * strength, hit.sharpness));
      }
      final intensity = frame.point.intensity * strength;
      final silent = intensity < _faintest;
      if (silent && !_sounding) continue;
      final last = _last;
      // The clock was corrected: the curve only goes forward.
      if (last != null && time <= last.time) continue;
      final point = HapticPoint(
        time,
        silent ? 0 : intensity,
        frame.point.sharpness,
      );
      points.add(point);
      _last = point;
      _sounding = true;
      if (!silent) {
        _quietSince = null;
      } else if (time - (_quietSince ??= time) >= _rest) {
        ends = true;
        _rested();
        break;
      }
    }
    _pending.removeRange(0, used);
    // The curve goes on from where the last batch left it.
    if (points.isNotEmpty && before != null) points.insert(0, before);
    final batch = HapticBatch(points: points, hits: hits, ends: ends);
    return batch.isEmpty ? null : batch;
  }

  /// Frames given out but not felt yet, those after [media], wait again.
  void _takeBack(double media) {
    final again = [
      for (final f in _sent)
        if (f.time > media &&
            (_pending.isEmpty || f.time < _pending.first.time))
          f,
    ];
    _sent.clear();
    _pending.insertAll(0, again);
    _rested();
  }

  void _rested() {
    _sounding = false;
    _last = null;
    _quietSince = null;
  }
}

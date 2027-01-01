// SPDX-License-Identifier: MPL-2.0
//
// SRV-031: the quality of a film from the user's own server away from home
// follows the connection. The file as it is comes first; when it stops to
// load, the server makes the best quality the connection carries, and the
// file comes back when there is room for it again. The place in the film
// stays. This is the rule alone, with the time passed in: no timers, no
// player (`PlayerScreen` asks it once a second).
//
// It would rather stay than jump: down only after a real stop, up only
// after a long quiet time with room to spare, and each way up that did not
// hold doubles the wait before the next one. A server that cannot keep up
// (the connection is fast, the film still stops) or has no free place is
// left alone and the file plays as it is. A request the network lost is not
// such an answer: it is made again soon (BUG-791).

import 'dart:math';

/// Where the film comes from now.
class QualityLink {
  const QualityLink({required this.away, this.kbps, this.known = true});

  /// Not in the home network. At home nothing is ever changed.
  final bool away;

  /// Which way leads to the server is known. While the connection is lost it
  /// is not, and [away] says nothing (BUG-791).
  final bool known;

  /// How fast the server has been sending lately, kbit/s; null unknown.
  final int? kbps;
}

/// A film the server can make in other qualities.
abstract interface class QualitySource {
  /// Bit rate of the file itself, kbit/s; null unknown.
  int? get fileKbps;

  /// The way to the server now.
  Future<QualityLink> link();

  /// What to open for [kbps] with the audio track at [audio] among the audio
  /// tracks of the file and the subtitles at [subtitle] among those inside
  /// it; null: this quality cannot be had now, or not with these subtitles.
  /// Subtitles that are pictures become a part of the video. Throws when the
  /// server was not reached: then it has refused nothing (BUG-791).
  Future<String?> uriAt(int kbps, {int? audio, int? subtitle});
}

/// The qualities, best first, kbit/s; null is the file as it is.
const qualitySteps = <int?>[null, 8000, 4000, 2000, 1200, 700];

/// What [QualityGovernor.sample] decided.
sealed class QualityMove {
  const QualityMove();
}

/// Play the film at [kbps] (null: as it is) from the same place.
class QualityTo extends QualityMove {
  const QualityTo(this.kbps);
  final int? kbps;

  @override
  bool operator ==(Object other) => other is QualityTo && other.kbps == kbps;
  @override
  int get hashCode => kbps.hashCode;
  @override
  String toString() => 'QualityTo($kbps)';
}

class QualityGovernor {
  QualityGovernor({required this.fileKbps});

  final int? fileKbps;

  /// Waiting this long for data is a stop, not a hiccup.
  static const stall = Duration(seconds: 4);

  /// This many short stops within [window] are one long one.
  static const shortStops = 3;
  static const window = Duration(seconds: 60);

  /// After opening and seeking the player waits for data in any case.
  static const settle = Duration(seconds: 8);

  /// Quiet time before a better quality is tried, and its longest value.
  static const calm = Duration(seconds: 60);
  static const calmLimit = Duration(minutes: 15);

  /// A better quality that stops within this time did not hold.
  static const trial = Duration(seconds: 90);

  /// A server without a free place is not asked again for this long.
  static const refusal = Duration(minutes: 5);

  /// After the network lost a request the next one waits this long, and this
  /// many within [refusal] count as a server that cannot (BUG-791).
  static const again = Duration(seconds: 15);
  static const misses = 3;

  /// Share of the connection a quality may take on the way down, and how
  /// much more than a quality needs there must be on the way up.
  static const share = .8;
  static const room = 1.6;

  int? _kbps;
  Duration _calm = calm;
  Duration? _since;
  Duration? _waiting;
  Duration? _quiet;
  Duration? _raised;
  Duration? _refusedUntil;
  Duration? _reopened;
  final _missed = <Duration>[];
  final _stops = <Duration>[];
  bool _wasBuffering = false;

  /// The quality that plays, kbit/s; null: the file as it is.
  int? get kbps => _kbps;

  /// The film opened or was moved at [now].
  void opened(Duration now) {
    _since = now;
    _waiting = null;
    _quiet = now;
    _wasBuffering = false;
    _stops.clear();
  }

  /// The server made no such quality ([QualityTo] was not carried out).
  void refused(Duration now, {required int? stays}) {
    _kbps = stays;
    _refusedUntil = now + refusal;
    _missed.clear();
    opened(now);
  }

  /// The server was not reached ([QualityTo] was not carried out): asked
  /// again after [again].
  void missed(Duration now, {required int? stays}) {
    if (_miss(now)) return refused(now, stays: stays);
    _kbps = stays;
    _refusedUntil = now + again;
    opened(now);
  }

  /// The lower quality that plays lost its server. True: open it once more;
  /// false: not yet. When it was in vain too often it is [refused], and
  /// [kbps] is null. Without a known way the server is not to blame, so the
  /// tries do not count.
  bool lost(Duration now, {required QualityLink link}) {
    if (_reopened case final r? when now - r < again) return false;
    if (link.known && _miss(now)) {
      _reopened = null;
      refused(now, stays: null);
    } else {
      _reopened = now;
    }
    return true;
  }

  bool _miss(Duration now) {
    _missed
      ..removeWhere((t) => now - t > refusal)
      ..add(now);
    return _missed.length >= misses;
  }

  /// One look a second at [now] (any clock that only goes forward).
  /// [playing]: the person wants it to play.
  QualityMove? sample(
    Duration now, {
    required bool playing,
    required bool buffering,
    required QualityLink link,
  }) {
    final since = _since ??= now;
    if (!link.known && _kbps != null) {
      // Not home, only cut off: the quality stays, and what was counted
      // before says nothing about the next connection (BUG-791).
      opened(now);
      return null;
    }
    if (!link.away) {
      // Home again: the film as it is, at once.
      if (_kbps != null) return _to(null, now);
      _waiting = null;
      _quiet = now;
      return null;
    }
    if (!playing) {
      _waiting = null;
      _wasBuffering = buffering;
      return null;
    }
    if (now - since < settle) {
      _wasBuffering = buffering;
      return null;
    }
    if (buffering) {
      if (!_wasBuffering) _stops.add(now);
      _wasBuffering = true;
      _quiet = null;
      final from = _waiting ??= now;
      _stops.removeWhere((t) => now - t > window);
      if (now - from >= stall || _stops.length >= shortStops) {
        return _down(now, link);
      }
      return null;
    }
    _wasBuffering = false;
    _waiting = null;
    if (_kbps != null) _missed.clear();
    final quiet = _quiet ??= now;
    if (_kbps != null && now - quiet >= _calm) return _up(now, link);
    // It held: the next way up is as quick as the first.
    if (_raised case final r? when now - r > trial) {
      _raised = null;
      _calm = calm;
    }
    return null;
  }

  int? _needs(int? step) => step ?? fileKbps;

  QualityMove? _down(Duration now, QualityLink link) {
    if (_raised case final r? when now - r <= trial) {
      _calm = Duration(
        microseconds: min(_calm.inMicroseconds * 2, calmLimit.inMicroseconds),
      );
      _raised = null;
    }
    final speed = link.kbps;
    final needs = _needs(_kbps);
    // The connection carries it, so the server is what cannot keep up.
    if (_kbps != null &&
        speed != null &&
        needs != null &&
        speed > needs * room) {
      _refusedUntil = now + refusal;
      return _to(null, now);
    }
    if (_refusedUntil case final u? when now < u) return null;
    final at = qualitySteps.indexOf(_kbps);
    final below = qualitySteps
        .skip(at + 1)
        .whereType<int>()
        .where(
          // Nothing is gained by making a small file bigger.
          (k) => fileKbps == null || k < fileKbps!,
        );
    if (below.isEmpty) return null;
    if (speed == null) return _to(below.first, now);
    return _to(
      below.firstWhere((k) => k <= speed * share, orElse: () => below.last),
      now,
    );
  }

  QualityMove? _up(Duration now, QualityLink link) {
    final speed = link.kbps;
    if (speed == null) return null;
    final at = qualitySteps.indexOf(_kbps);
    for (final step in qualitySteps.take(at)) {
      if (step != null && fileKbps != null && step >= fileKbps!) continue;
      final needs = _needs(step);
      if (needs == null || speed < needs * room) continue;
      _raised = now;
      return _to(step, now);
    }
    return null;
  }

  QualityMove _to(int? step, Duration now) {
    _kbps = step;
    final raised = _raised;
    opened(now);
    _raised = raised;
    return QualityTo(step);
  }
}

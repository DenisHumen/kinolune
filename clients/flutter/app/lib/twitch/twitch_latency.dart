// SPDX-License-Identifier: MPL-2.0
//
// How far behind the broadcast the native live player is, and catching up
// (TWI-048, ADR-0052). Only the native player (full builds): in the
// official embed Twitch shows its own latency.
//
// - [TwitchCatchUpTelemetry] sits between the core's live proxy and
//   `LivePlaybackController`. It takes the proxy's latency (or measures it
//   on the app clock: now − the program date-time under the playhead) and
//   decides
//   the playback rate: with «Догонять автоматически» on, a gentle 1.05×
//   (1.1× when far behind) until the latency is back at the target, then
//   1×. mpv keeps the pitch (`audio-pitch-correction`). Off, or during an
//   ad, or after a rewind: always 1×. Ads are never skipped, seeked over or
//   sped up (ADR-0052); "go live" is refused while one plays.
// - [TwitchLatencyView]: what the live bar shows for a `LiveStatus`: the
//   delay, its level (on time, behind, far behind), whether «К эфиру» is
//   offered.
// - [TwitchLatencyController]: the «Догонять автоматически» switch and the
//   offer to catch up after a pause.
//
// The policy has the numbers of the core's `CatchUpPolicy` (ADR-0052):
// the app owns the decision so the switch, the ad rule and the tests on a
// fake clock live in one place.

import 'package:flutter/foundation.dart';
import 'package:pa_player/pa_player.dart';

/// «Догонять автоматически» is on until switched off.
const kTwitchAutoCatchUpDefault = true;

/// "Go live" is offered this far beyond the target latency.
const kTwitchGoLiveMargin = Duration(seconds: 2);

/// A pause at least this long offers to catch up when playback resumes.
const kTwitchPauseOffer = Duration(seconds: 5);

/// How the stored «Догонять автоматически» reads.
bool twitchAutoCatchUpFrom(String? stored) => switch (stored) {
  'off' || 'false' || '0' => false,
  'on' || 'true' || '1' => true,
  _ => kTwitchAutoCatchUpDefault,
};

/// How «Догонять автоматически» is stored.
String twitchAutoCatchUpValue(bool on) => on ? 'on' : 'off';

/// The catch-up numbers of a latency mode (ADR-0052).
@immutable
class TwitchCatchUpPolicy {
  const TwitchCatchUpPolicy({
    required this.target,
    required this.startMargin,
    required this.fastMargin,
    required this.jumpMargin,
    this.slowRate = 1.05,
    this.fastRate = 1.1,
  });

  factory TwitchCatchUpPolicy.forMode(
    LiveLatencyMode mode, {
    Duration? target,
  }) {
    final base = mode == LiveLatencyMode.stable ? stable : lowLatency;
    return target == null || target <= Duration.zero
        ? base
        : TwitchCatchUpPolicy(
            target: target,
            startMargin: base.startMargin,
            fastMargin: base.fastMargin,
            jumpMargin: base.jumpMargin,
            slowRate: base.slowRate,
            fastRate: base.fastRate,
          );
  }

  static const lowLatency = TwitchCatchUpPolicy(
    target: Duration(seconds: 3),
    startMargin: Duration(seconds: 1),
    fastMargin: Duration(seconds: 3),
    jumpMargin: Duration(seconds: 20),
  );

  static const stable = TwitchCatchUpPolicy(
    target: Duration(seconds: 8),
    startMargin: Duration(seconds: 3),
    fastMargin: Duration(seconds: 6),
    jumpMargin: Duration(seconds: 30),
  );

  /// The latency catch-up aims for.
  final Duration target;

  /// Catch-up starts above `target + startMargin`…
  final Duration startMargin;

  /// …and plays [fastRate] above `target + fastMargin`.
  final Duration fastMargin;

  /// Beyond `target + jumpMargin` speeding up takes too long: "go live".
  final Duration jumpMargin;
  final double slowRate;
  final double fastRate;

  /// [rate] is 1× or one of ours (not a speed the user chose).
  bool isOurs(double rate) => [
    1.0,
    slowRate,
    fastRate,
  ].any((r) => (r - rate).abs() < 1e-3);

  /// The rate for [latency] while playing at [current]. Hysteresis: starts
  /// above `target + startMargin` and, once running, goes on until the
  /// latency is back at the target. 1× with no latency or during an ad; a
  /// rate that is not ours stays.
  double rate({
    required Duration? latency,
    required bool inAd,
    required double current,
  }) {
    if (!isOurs(current)) return current;
    if (latency == null || inAd) return 1.0;
    final behind = latency - target;
    final running = current > 1.0 + 1e-3;
    if (behind > fastMargin) return fastRate;
    if (behind > startMargin || (running && behind > Duration.zero)) {
      return slowRate;
    }
    return 1.0;
  }

  /// So far behind that "go live" beats speeding up.
  bool shouldJump(Duration? latency) =>
      latency != null && latency > target + jumpMargin;
}

/// Wraps the live proxy's telemetry ([wrap]): latency on the app clock,
/// the rate by [TwitchCatchUpPolicy] and the «Догонять автоматически»
/// switch. `LivePlaybackController` applies the rate it reports.
class TwitchCatchUpTelemetry implements LiveTelemetry {
  TwitchCatchUpTelemetry._(this.inner, this.autoCatchUp, this.clock);

  /// [inner] with DVR seeking passed through when it has it.
  static LiveTelemetry wrap(
    LiveTelemetry inner, {
    required ValueListenable<bool> autoCatchUp,
    DateTime Function()? clock,
  }) {
    final now = clock ?? DateTime.now;
    return inner is LiveSeeker
        ? _SeekingCatchUpTelemetry(inner, autoCatchUp, now)
        : TwitchCatchUpTelemetry._(inner, autoCatchUp, now);
  }

  final LiveTelemetry inner;
  final ValueListenable<bool> autoCatchUp;
  final DateTime Function() clock;

  @override
  Future<LiveReport?> report({
    required double cacheAhead,
    required double rate,
  }) async {
    final r = await inner.report(cacheAhead: cacheAhead, rate: rate);
    if (r == null) return null;
    return adjustTwitchReport(
      r,
      now: clock(),
      current: rate,
      autoCatchUp: autoCatchUp.value,
    );
  }

  @override
  Future<void> resetPlayhead() => inner.resetPlayhead();

  @override
  Future<void> close() => inner.close();
}

class _SeekingCatchUpTelemetry extends TwitchCatchUpTelemetry
    implements LiveSeeker {
  _SeekingCatchUpTelemetry(super.inner, super.autoCatchUp, super.clock)
    : super._();

  LiveSeeker get _seeker => inner as LiveSeeker;

  @override
  Future<LiveSeekResult> seek({Duration? by, DateTime? at}) =>
      _seeker.seek(by: by, at: at);

  @override
  Future<LiveSeekResult> seekToFirst({DateTime? t0}) =>
      _seeker.seekToFirst(t0: t0);
}

/// The latency: the proxy's figure (its clock at the report, the player's
/// cache taken off), else [now] − the program date-time under the
/// playhead. Never negative.
Duration? twitchLatencyAt(LiveReport r, DateTime now) {
  final at = r.playhead;
  final latency = r.latency ?? (at == null ? null : now.difference(at));
  if (latency == null) return null;
  return latency.isNegative ? Duration.zero : latency;
}

/// [r] with the latency on the app clock and the rate of the policy:
/// 1× when [autoCatchUp] is off, during an ad and after a rewind (the
/// user went back on purpose).
LiveReport adjustTwitchReport(
  LiveReport r, {
  required DateTime now,
  required double current,
  required bool autoCatchUp,
}) {
  final policy = TwitchCatchUpPolicy.forMode(r.mode, target: r.target);
  final latency = twitchLatencyAt(r, now);
  final rewound = r.dvr?.active ?? false;
  final double rate;
  if (!policy.isOurs(current)) {
    rate = current;
  } else if (!autoCatchUp || rewound) {
    rate = 1.0;
  } else {
    rate = policy.rate(latency: latency, inAd: r.ad != null, current: current);
  }
  return LiveReport(
    mode: r.mode,
    latency: latency,
    target: policy.target,
    rate: rate,
    shouldJump: !rewound && r.ad == null && policy.shouldJump(latency),
    ad: r.ad,
    seekAllowed: r.seekAllowed,
    prefetch: r.prefetch,
    segments: r.segments,
    adSegments: r.adSegments,
    playhead: r.playhead,
    edge: r.edge,
    dvr: r.dvr,
  );
}

/// How far behind the indicator says the player is.
enum TwitchLatencyLevel {
  /// Within a second of the target.
  live,

  /// Behind: catch-up or «К эфиру» helps.
  behind,

  /// So far behind that «К эфиру» is the way back.
  far,
}

/// What the live bar shows for a [LiveStatus].
@immutable
class TwitchLatencyView {
  const TwitchLatencyView({
    this.latency,
    this.target = Duration.zero,
    this.level = TwitchLatencyLevel.live,
    this.showGoLive = false,
    this.catchingUp = false,
    this.rate = 1.0,
    this.inAd = false,
  });

  factory TwitchLatencyView.of(LiveStatus s) {
    final latency = s.latency;
    final target = s.target;
    final inAd = s.inAd;
    final level = latency == null
        ? TwitchLatencyLevel.live
        : s.shouldJump
        ? TwitchLatencyLevel.far
        : latency > target + const Duration(seconds: 1)
        ? TwitchLatencyLevel.behind
        : TwitchLatencyLevel.live;
    final behindEdge =
        s.rewound || (latency != null && latency > target + kTwitchGoLiveMargin);
    return TwitchLatencyView(
      latency: latency,
      target: target,
      level: level,
      showGoLive: s.seekAllowed && !inAd && behindEdge,
      catchingUp: s.catchingUp && !inAd,
      rate: s.rate,
      inAd: inAd,
    );
  }

  /// Wall clock minus the moment on screen; null before the first report.
  final Duration? latency;
  final Duration target;
  final TwitchLatencyLevel level;

  /// «К эфиру» makes sense: behind the edge by more than the margin, no ad.
  final bool showGoLive;

  /// Playing faster than 1× to catch up.
  final bool catchingUp;
  final double rate;
  final bool inAd;

  /// "2.5" (one decimal).
  String? get seconds => latency == null
      ? null
      : (latency!.inMilliseconds / 1000).toStringAsFixed(1);

  /// Whole seconds for "≈ 3 s", at least 1.
  int? get roundSeconds {
    final l = latency;
    if (l == null) return null;
    final s = (l.inMilliseconds / 1000).round();
    return s < 1 ? 1 : s;
  }

  /// "1.05×" while catching up.
  String? get rateLabel => catchingUp ? '${rate.toStringAsFixed(2)}×' : null;

  @override
  bool operator ==(Object other) =>
      other is TwitchLatencyView &&
      other.latency == latency &&
      other.target == target &&
      other.level == level &&
      other.showGoLive == showGoLive &&
      other.catchingUp == catchingUp &&
      other.rate == rate &&
      other.inAd == inAd;

  @override
  int get hashCode => Object.hash(
    latency,
    target,
    level,
    showGoLive,
    catchingUp,
    rate,
    inAd,
  );
}

/// The «Догонять автоматически» switch and the offer to catch up after a
/// pause, for one live player.
class TwitchLatencyController {
  TwitchLatencyController({
    bool autoCatchUp = kTwitchAutoCatchUpDefault,
    DateTime Function()? clock,
    this.pauseOffer = kTwitchPauseOffer,
  }) : clock = clock ?? DateTime.now,
       _auto = ValueNotifier(autoCatchUp);

  final DateTime Function() clock;
  final Duration pauseOffer;
  final ValueNotifier<bool> _auto;
  final ValueNotifier<Duration?> _offer = ValueNotifier(null);

  ValueListenable<EngineState>? _engine;
  ValueListenable<LiveStatus>? _status;
  DateTime? _pausedAt;
  var _resumedAfterPause = false;
  var _wasPlaying = false;
  var _disposed = false;

  /// «Догонять автоматически».
  ValueListenable<bool> get autoCatchUp => _auto;

  /// After a pause: how far behind the player is, while «Догнать эфир» is
  /// offered; null otherwise.
  ValueListenable<Duration?> get offer => _offer;

  set autoCatchUpOn(bool on) {
    if (!_disposed) _auto.value = on;
  }

  /// Follows [engine] (pauses) and [status] (latency, ads) of the current
  /// player; a new player attaches again.
  void attach({
    required ValueListenable<EngineState> engine,
    required ValueListenable<LiveStatus> status,
  }) {
    detach();
    _engine = engine..addListener(_onEngine);
    _status = status..addListener(_onStatus);
    _wasPlaying = engine.value.playing;
  }

  void detach() {
    _engine?.removeListener(_onEngine);
    _status?.removeListener(_onStatus);
    _engine = null;
    _status = null;
    _pausedAt = null;
    _resumedAfterPause = false;
    if (!_disposed) _offer.value = null;
  }

  void _onEngine() {
    final s = _engine?.value;
    if (s == null || _disposed) return;
    if (s.playing == _wasPlaying) return;
    _wasPlaying = s.playing;
    if (!s.playing) {
      _pausedAt = clock();
      _offer.value = null;
      return;
    }
    final at = _pausedAt;
    _pausedAt = null;
    if (at != null && clock().difference(at) >= pauseOffer) {
      _resumedAfterPause = true;
      _onStatus();
    }
  }

  void _onStatus() {
    final s = _status?.value;
    if (s == null || _disposed) return;
    final view = TwitchLatencyView.of(s);
    if (_offer.value != null) {
      // Caught up (or nothing to offer any more): the offer goes.
      if (!view.showGoLive) {
        _offer.value = null;
      } else {
        _offer.value = view.latency;
      }
      return;
    }
    if (!_resumedAfterPause || view.inAd || view.latency == null) return;
    _resumedAfterPause = false;
    if (view.showGoLive) _offer.value = view.latency;
  }

  /// The offer was dismissed or taken.
  void dismissOffer() {
    _resumedAfterPause = false;
    if (!_disposed) _offer.value = null;
  }

  void dispose() {
    detach();
    _disposed = true;
    _auto.dispose();
    _offer.dispose();
  }
}

/// «Догнать эфир» / «К эфиру» on [controller]: refused (false) during an
/// ad, which plays as Twitch serves it (ADR-0052).
Future<bool> twitchGoLive(LivePlaybackController controller) async {
  final s = controller.status.value;
  if (s.inAd || !s.seekAllowed) return false;
  return controller.goToLive();
}

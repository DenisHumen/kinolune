// SPDX-License-Identifier: MPL-2.0
//
// PLAY-023: the phone vibrates with the sound of the film.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../haptics.dart';
import 'envelope_analyzer.dart';
import 'film_haptics_backend.dart';
import 'film_haptics_gate.dart';
import 'haptic_scheduler.dart';
import 'sound_window.dart';

/// The sound of the playing film, as an engine gives it.
abstract interface class FilmSoundSource {
  /// Starts measuring; false: this engine cannot now.
  Future<bool> start();

  /// Windows measured since the last call, in order. They are ahead of what
  /// is heard by the engine's own buffer. Called all the time between
  /// [start] and [stop], also while paused.
  List<SoundWindow> read();

  /// The place on the file's timeline whose sound is heard now, seconds;
  /// null: not known. It counts the latency of the output.
  Future<double?> heard();

  /// Fires when the film jumps (a seek) or another file opens.
  Listenable get jumps;

  Future<void> stop();
}

/// The settings of «Вибрация в такт звуку», one for the app.
class FilmHaptics {
  FilmHaptics({FilmHapticsBackend? backend, Haptics? haptics})
    : backend = backend ?? platformFilmHapticsBackend(),
      _haptics = haptics;

  /// The app's service. Tests replace it (see [debugReplace]).
  static FilmHaptics instance = FilmHaptics();

  @visibleForTesting
  static FilmHaptics debugReplace(FilmHaptics haptics) {
    final previous = instance;
    instance = haptics;
    return previous;
  }

  static const double defaultStrength = 0.8;

  final FilmHapticsBackend backend;
  final Haptics? _haptics;

  /// The general switch «Тактильная отдача» turns this off too.
  Haptics get haptics => _haptics ?? Haptics.instance;

  /// The device can do it; set by [detect].
  final ValueNotifier<bool> supported = ValueNotifier(false);

  final ValueNotifier<bool> enabled = ValueNotifier(false);

  /// What [enabled] is until the user chooses; the app sets it (on for the
  /// iPhone only).
  bool onByDefault = false;

  /// 0..1.
  final ValueNotifier<double> strength = ValueNotifier(defaultStrength);

  /// «Только громкие сцены».
  final ValueNotifier<bool> loudOnly = ValueNotifier(false);

  /// Asks the device once, only on phones ([Haptics.supported]).
  Future<void> detect() async {
    supported.value = haptics.supported && await backend.supported();
  }

  bool get wanted =>
      haptics.supported &&
      haptics.enabled.value &&
      enabled.value &&
      strength.value > 0;

  /// Everything [wanted] depends on, and [loudOnly].
  Listenable get changes => Listenable.merge([
    supported,
    enabled,
    strength,
    loudOnly,
    haptics.enabled,
  ]);

  /// A short rumble with a blow at the chosen strength (the slider).
  Future<void> preview() async {
    if (!supported.value || !wanted) return;
    final now = await backend.now();
    if (now == null) return;
    final t = now + 0.03;
    final s = strength.value;
    await backend.play(
      HapticBatch(
        points: [
          HapticPoint(t, s, 0.2),
          HapticPoint(t + 0.12, 0.7 * s, 0.15),
          HapticPoint(t + 0.40, 0, 0.1),
        ],
        hits: [HapticPoint(t, s, 0.4)],
        ends: true,
      ),
    );
  }
}

/// One player: listens to its [source] and plays the vibration while the
/// rules ([FilmHapticsGate]) allow it. While they do not, the engine does
/// not measure anything; only a phone put down for a moment keeps the
/// measuring, so that the sound chain is not rebuilt each time.
class FilmHapticsSession {
  FilmHapticsSession({
    required this.source,
    FilmHaptics? service,
    double Function()? clock,
  }) : service = service ?? FilmHaptics.instance,
       _clock = clock ?? _monotonic {
    this.service.changes.addListener(_refresh);
    source.jumps.addListener(_onJump);
    _refresh();
  }

  final FilmSoundSource source;
  final FilmHaptics service;
  final double Function() _clock;

  /// How often the sound is read while it plays.
  static const tick = Duration(milliseconds: 30);

  /// Paused: only so that nothing piles up in the engine.
  static const idleTick = Duration(milliseconds: 500);

  /// How often the clock of the sound is asked, and right after a jump.
  static const double clockEvery = 0.250;
  static const double clockEveryAtFirst = 0.060;

  /// A reading that took longer says too little about the moment.
  static const double _slowReading = 0.012;

  static final Stopwatch _watch = Stopwatch()..start();
  static double _monotonic() => _watch.elapsedMicroseconds / 1e6;

  final EnvelopeAnalyzer _analyzer = EnvelopeAnalyzer();
  final HapticScheduler _scheduler = HapticScheduler();
  final HoldDetector _hold = HoldDetector();

  FilmHapticsSurroundings? _around;
  bool _playing = false;
  double _rate = 1;
  bool _foreground = true;
  bool _pictureInPicture = false;

  bool _watching = false;
  bool _measuring = false;
  bool _resting = false;
  bool _refused = false;
  bool _disposed = false;
  bool _asking = false;
  Timer? _timer;
  Future<void> _step = Future.value();

  /// Seconds to add to [_clock] for the clock of the backend.
  double _offset = 0;
  double _nextClock = 0;
  double _firmClockAt = 0;
  int _generation = 0;

  /// Why nothing vibrates now; null: it does.
  FilmHapticsBlock? get block {
    final around = _around;
    return FilmHapticsGate.check(
      supported: service.supported.value,
      enabled: service.wanted,
      foreground: _foreground,
      pictureInPicture: _pictureInPicture,
      inHand: _hold.inHand,
      around: around ?? const FilmHapticsSurroundings(),
    );
  }

  /// The engine measures its sound for this session now.
  bool get measuring => _measuring;

  /// What the player does. [playing] is false while it buffers.
  void update({
    required bool playing,
    required double rate,
    required bool foreground,
    required bool pictureInPicture,
  }) {
    if (_disposed) return;
    final speed = rate > 0 ? rate : 1.0;
    if (playing == _playing &&
        speed == _rate &&
        foreground == _foreground &&
        pictureInPicture == _pictureInPicture) {
      return;
    }
    final wasPlaying = _playing;
    final otherRate = speed != _rate;
    _playing = playing;
    _rate = speed;
    _foreground = foreground;
    _pictureInPicture = pictureInPicture;
    if (wasPlaying && !playing) {
      if (_scheduler.pause(_clock())) unawaited(service.backend.flush());
    } else if (playing && (!wasPlaying || otherRate)) {
      _askOften();
    }
    if (wasPlaying != playing) _startTimer();
    _refresh();
  }

  /// The film is at another place.
  void _onJump() {
    if (_disposed) return;
    _generation++;
    _scheduler.reset();
    _analyzer.reset();
    _askOften();
    if (_measuring) unawaited(service.backend.flush());
  }

  void _askOften() {
    _nextClock = 0;
    _firmClockAt = _clock() + 1;
  }

  void _refresh() {
    if (_disposed) return;
    _scheduler.strength = service.strength.value;
    _analyzer.loudOnly = service.loudOnly.value;
    _step = _step.then((_) => _apply()).catchError((Object e) {
      debugPrint('Film haptics: $e');
    });
  }

  Future<void> _apply() async {
    // Around the phone we only look while a film plays and it matters.
    final watch =
        !_disposed && service.supported.value && service.wanted && _playing;
    if (watch != _watching) {
      _watching = watch;
      if (!watch) _hold.reset();
      await service.backend.watch(
        watch
            ? FilmHapticsWatcher(
                onSurroundings: (s) {
                  _around = s;
                  _refresh();
                },
                onHold: (s) {
                  if (_hold.add(s)) _refresh();
                },
              )
            : null,
      );
    }
    // A pause keeps the measuring, and so does a table: the next moment
    // goes on with it.
    final held = block == FilmHapticsBlock.notInHand;
    final measure =
        !_disposed &&
        !_refused &&
        _around != null &&
        (held ? _measuring : block == null && (_playing || _measuring));
    if (measure && _measuring && held != _resting) {
      _resting = held;
      _scheduler.reset();
      _askOften();
      await service.backend.flush();
      await (held ? service.backend.stop() : service.backend.start());
    }
    if (measure == _measuring) return;
    if (measure) {
      if (!await source.start()) {
        _refused = true;
        return;
      }
      _measuring = true;
      _resting = false;
      await service.backend.start();
      await _syncClocks();
      _scheduler.reset();
      _analyzer.reset();
      _askOften();
      _startTimer();
    } else {
      _measuring = false;
      _timer?.cancel();
      _timer = null;
      _scheduler.reset();
      // The hand first: the engine may take a while, longest when it is
      // being disposed, and the next player may have the motor by then.
      await service.backend.flush();
      await service.backend.stop();
      await source.stop();
    }
  }

  /// The fastest answer of a few says best how the two clocks differ.
  Future<void> _syncClocks() async {
    var best = double.infinity;
    for (var i = 0; i < 5; i++) {
      final before = _clock();
      final there = await service.backend.now();
      final after = _clock();
      if (there == null) return;
      if (after - before < best) {
        best = after - before;
        _offset = there - (before + after) / 2;
      }
    }
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = _measuring && !_disposed
        ? Timer.periodic(_playing ? tick : idleTick, (_) => _onTick())
        : null;
  }

  void _onTick() {
    for (final window in source.read()) {
      _scheduler.add(_analyzer.add(window));
    }
    if (!_playing || _resting) return;
    final now = _clock();
    if (now >= _nextClock) unawaited(_readClock());
    final batch = _scheduler.pump(now);
    if (batch != null) unawaited(service.backend.play(_shift(batch)));
  }

  Future<void> _readClock() async {
    if (_asking) return;
    _asking = true;
    final generation = _generation;
    final before = _clock();
    final double? heard;
    try {
      heard = await source.heard();
    } catch (e) {
      // The engine went away while it was asked.
      debugPrint('Film haptics: clock: $e');
      _nextClock = before + clockEvery;
      return;
    } finally {
      _asking = false;
    }
    final after = _clock();
    if (_disposed || !_measuring || !_playing || _resting) return;
    if (generation != _generation) return;
    _nextClock =
        after + (after < _firmClockAt ? clockEveryAtFirst : clockEvery);
    if (heard == null) return;
    if (after - before > _slowReading && _scheduler.running) return;
    final wrong = _scheduler.clock(
      media: heard,
      at: (before + after) / 2,
      rate: _rate,
      running: true,
    );
    if (wrong) unawaited(service.backend.flush());
  }

  HapticBatch _shift(HapticBatch b) {
    List<HapticPoint> shifted(List<HapticPoint> points) => [
      for (final p in points)
        HapticPoint(p.time + _offset, p.intensity, p.sharpness),
    ];
    return HapticBatch(
      points: shifted(b.points),
      hits: shifted(b.hits),
      ends: b.ends,
    );
  }

  /// Call before the engine is disposed.
  Future<void> dispose() {
    if (_disposed) return _step;
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    service.changes.removeListener(_refresh);
    source.jumps.removeListener(_onJump);
    return _step = _step.then((_) => _apply()).catchError((Object e) {
      debugPrint('Film haptics: $e');
    });
  }
}

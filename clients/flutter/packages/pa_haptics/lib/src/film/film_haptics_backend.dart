// SPDX-License-Identifier: MPL-2.0
//
// PLAY-023: the native side of the vibration with the film.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'envelope_analyzer.dart';
import 'film_haptics_gate.dart';
import 'haptic_scheduler.dart';

/// Plays [HapticBatch]es and says what goes on around the phone.
abstract class FilmHapticsBackend {
  const FilmHapticsBackend();

  /// The device can follow a curve (a Taptic Engine; on Android a motor
  /// with amplitude control).
  Future<bool> supported();

  /// The device's clock now, seconds: the one of [HapticBatch] times.
  Future<double?> now();

  /// A film begins: the motor is made ready so that the first blow is not
  /// late.
  Future<void> start();

  /// Plays [batch]; the curve goes on from the previous one.
  Future<void> play(HapticBatch batch);

  /// Silence at once; nothing that was sent and not felt is played.
  Future<void> flush();

  /// The motor is not needed any more.
  Future<void> stop();

  /// Watches the surroundings: [onSurroundings] at once and on every change,
  /// [onHold] about once a second. Null stops.
  Future<void> watch(FilmHapticsWatcher? watcher);
}

class FilmHapticsWatcher {
  const FilmHapticsWatcher({
    required this.onSurroundings,
    required this.onHold,
  });

  final ValueChanged<FilmHapticsSurroundings> onSurroundings;
  final ValueChanged<HoldSample> onHold;
}

/// Computers, TVs, tests.
class NoopFilmHapticsBackend extends FilmHapticsBackend {
  const NoopFilmHapticsBackend();

  @override
  Future<bool> supported() async => false;
  @override
  Future<double?> now() async => null;
  @override
  Future<void> start() async {}
  @override
  Future<void> play(HapticBatch batch) async {}
  @override
  Future<void> flush() async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> watch(FilmHapticsWatcher? watcher) async {}
}

/// Channel `app.kinolune/haptics_film`. iPhone: `FilmHapticsChannel.swift`.
/// A platform without the native part (Android for now) is not [supported].
///
/// To the platform: `supported` → bool, `now` → seconds, `start`, `play`
/// `{points, hits, ends}` (Float64List of time, intensity, sharpness),
/// `flush`, `stop`, `watch` `{on}`. From it: `surroundings` and `hold` (see
/// [FilmHapticsSurroundings.fromMap] and [HoldSample.fromMap]).
class MethodChannelFilmHapticsBackend extends FilmHapticsBackend {
  MethodChannelFilmHapticsBackend();

  static const channel = MethodChannel('app.kinolune/haptics_film');

  FilmHapticsWatcher? _watcher;

  @override
  Future<bool> supported() async => await _call<bool>('supported') ?? false;

  @override
  Future<double?> now() => _call<double>('now');

  @override
  Future<void> start() => _call<void>('start');

  @override
  Future<void> play(HapticBatch batch) => _call<void>('play', {
    'points': pack(batch.points),
    'hits': pack(batch.hits),
    'ends': batch.ends,
  });

  @override
  Future<void> flush() => _call<void>('flush');

  @override
  Future<void> stop() => _call<void>('stop');

  @override
  Future<void> watch(FilmHapticsWatcher? watcher) async {
    _watcher = watcher;
    if (watcher != null) channel.setMethodCallHandler(_onCall);
    await _call<void>('watch', {'on': watcher != null});
  }

  Future<Object?> _onCall(MethodCall call) async {
    final args = call.arguments;
    if (args is! Map) return null;
    switch (call.method) {
      case 'surroundings':
        _watcher?.onSurroundings(FilmHapticsSurroundings.fromMap(args));
      case 'hold':
        _watcher?.onHold(HoldSample.fromMap(args));
    }
    return null;
  }

  @visibleForTesting
  static Float64List pack(List<HapticPoint> points) {
    final out = Float64List(points.length * 3);
    for (final (i, p) in points.indexed) {
      out[i * 3] = p.time;
      out[i * 3 + 1] = p.intensity;
      out[i * 3 + 2] = p.sharpness;
    }
    return out;
  }

  Future<T?> _call<T>(String method, [Object? args]) async {
    try {
      return await channel.invokeMethod<T>(method, args);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      debugPrint('Film haptics: $method: ${e.message}');
      return null;
    }
  }
}

/// Records what would be played, on a clock the test moves.
class FakeFilmHapticsBackend extends FilmHapticsBackend {
  FakeFilmHapticsBackend({this.isSupported = true, double Function()? clock})
    : _clock = clock ?? (() => 0);

  final bool isSupported;
  final double Function() _clock;

  final List<HapticBatch> batches = [];
  int starts = 0;
  int flushes = 0;
  int stops = 0;
  FilmHapticsWatcher? watcher;

  /// What the watcher hears when it starts.
  FilmHapticsSurroundings around = const FilmHapticsSurroundings();

  void surround(FilmHapticsSurroundings s) {
    around = s;
    watcher?.onSurroundings(s);
  }

  @override
  Future<bool> supported() async => isSupported;
  @override
  Future<double?> now() async => _clock();
  @override
  Future<void> start() async => starts++;
  @override
  Future<void> play(HapticBatch batch) async => batches.add(batch);
  @override
  Future<void> flush() async => flushes++;
  @override
  Future<void> stop() async => stops++;
  @override
  Future<void> watch(FilmHapticsWatcher? watcher) async {
    this.watcher = watcher;
    watcher?.onSurroundings(around);
  }
}

FilmHapticsBackend platformFilmHapticsBackend() {
  if (kIsWeb) return const NoopFilmHapticsBackend();
  return switch (defaultTargetPlatform) {
    TargetPlatform.android ||
    TargetPlatform.iOS => MethodChannelFilmHapticsBackend(),
    _ => const NoopFilmHapticsBackend(),
  };
}

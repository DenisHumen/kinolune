// SPDX-License-Identifier: MPL-2.0
import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart'
    show WidgetsBinding, WidgetsBindingObserver;
import 'package:media_kit/media_kit.dart' as mk;

import '../engine/media_kit_engine.dart';
import '../engine/playback_stats.dart' show AfrStatus;
import '../engine/player_engine.dart';
import 'linux_display.dart';

/// «Частота кадров» (PLAY-AND-005): the display follows the video's frame
/// rate, or is never touched.
enum FrameRateMatch { auto, off }

/// What the player may do with the TV (PLAY-AND-005, ADR-0147): settings
/// «Частота кадров», «Разрешение как у видео» and «Совпадение динамического
/// диапазона». The defaults are what a TV owner expects: 23.976 fps films at
/// 23.976 Hz, the resolution kept (the TV upscales better than the box),
/// Dolby Vision as Dolby Vision.
@immutable
class DisplayMatchSettings {
  const DisplayMatchSettings({
    this.frameRate = FrameRateMatch.auto,
    this.resolution = false,
    this.dynamicRange = true,
  });

  final FrameRateMatch frameRate;

  /// Also switch the resolution to the video's (off by default).
  final bool resolution;

  /// Dolby Vision goes to the TV as Dolby Vision where the box and the TV
  /// can; off plays the HDR10 base layer (the native Android player only:
  /// the media_kit picture is always SDR).
  final bool dynamicRange;

  DisplayMatchSettings copyWith({
    FrameRateMatch? frameRate,
    bool? resolution,
    bool? dynamicRange,
  }) => DisplayMatchSettings(
    frameRate: frameRate ?? this.frameRate,
    resolution: resolution ?? this.resolution,
    dynamicRange: dynamicRange ?? this.dynamicRange,
  );

  /// The map the Android side reads (`DisplayMatchOptions.fromMap`).
  Map<String, Object?> toJson() => {
    'frame_rate': frameRate.name,
    'resolution': resolution,
    'dynamic_range': dynamicRange,
  };

  /// Unknown or missing keys keep their defaults.
  factory DisplayMatchSettings.fromJson(Map<String, Object?>? json) {
    if (json == null) return const DisplayMatchSettings();
    return DisplayMatchSettings(
      frameRate: json['frame_rate'] == 'off'
          ? FrameRateMatch.off
          : FrameRateMatch.auto,
      resolution: json['resolution'] == true,
      dynamicRange: json['dynamic_range'] != false,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is DisplayMatchSettings &&
      other.frameRate == frameRate &&
      other.resolution == resolution &&
      other.dynamicRange == dynamicRange;

  @override
  int get hashCode => Object.hash(frameRate, resolution, dynamicRange);
}

/// Auto frame rate for one video (PLAY-AND-005): once the engine knows the
/// video's frame rate, the TV is switched to the matching mode (23.976 Hz
/// for a 23.976 fps film, 50 Hz for 25 fps…) through
/// `app.kinolune/display`; [restore] puts the previous mode back when the
/// player closes. Android only; elsewhere (and in tests, unless [enabled])
/// nothing happens.
class DisplayMatcher {
  DisplayMatcher({
    required this.settings,
    MethodChannel? channel,
    bool? enabled,
  }) : _channel = channel ?? const MethodChannel(channelName),
       enabled =
           (enabled ?? (!kIsWeb && Platform.isAndroid)) &&
           settings.frameRate == FrameRateMatch.auto;

  static const channelName = 'app.kinolune/display';

  final DisplayMatchSettings settings;
  final MethodChannel _channel;

  /// False off Android or with «Частота кадров: Выкл».
  final bool enabled;

  /// The display mode after the last switch (`3840x2160@23.976`), null
  /// while the display was not touched.
  final ValueNotifier<String?> mode = ValueNotifier(null);

  ({double fps, int width, int height})? _matched;
  bool _switched = false;

  /// The matcher of this device: [WindowDisplayMatcher] on a computer
  /// (PLAY-DSK-008, PLAY-APL-009) with the owner's switch [window]; else this class with
  /// the [tv] settings, off a TV ([onTv]) idle.
  static DisplayMatcher forDevice({
    required DisplayMatchSettings tv,
    required bool onTv,
    required bool window,
  }) => WindowDisplayMatcher.available
      ? WindowDisplayMatcher(
          settings: DisplayMatchSettings(
            frameRate: window ? FrameRateMatch.auto : FrameRateMatch.off,
          ),
        )
      : DisplayMatcher(settings: tv, enabled: onTv ? null : false);

  /// Wraps [base] so every engine it makes reports its video to this
  /// matcher.
  PlayerEngineFactory wrap(PlayerEngineFactory base) => ({bool video = true}) {
    final engine = base(video: video);
    if (enabled && video) {
      engine.state.addListener(() => _onState(engine));
    }
    return engine;
  };

  void _onState(PlayerEngine engine) {
    final s = engine.state.value;
    // Nothing is picked while libmpv chooses by itself (`auto`), as it
    // nearly always does: then it is the default track, or the first.
    final track =
        s.videoTrack ??
        s.videoTracks.where((t) => t.isDefault).firstOrNull ??
        s.videoTracks.firstOrNull;
    final fps = track?.fps;
    if (fps == null || fps <= 1) return;
    final video = (
      fps: fps,
      width: s.videoWidth ?? track?.width ?? 0,
      height: s.videoHeight ?? track?.height ?? 0,
    );
    if (video == _matched) return;
    _matched = video;
    unawaited(_match(engine, video));
  }

  Future<void> _match(
    PlayerEngine engine,
    ({double fps, int width, int height}) video,
  ) async {
    try {
      final result = await _channel.invokeMethod<String>('match', {
        'fps': video.fps,
        'width': video.width,
        'height': video.height,
        'options': settings.toJson(),
      });
      if (result == null) return;
      _switched = true;
      mode.value = result;
      await _tellMpv(engine, refreshRateOf(result), AfrStatus.matched);
    } on PlatformException catch (e) {
      debugPrint('pa_player: display match failed: $e');
    } on MissingPluginException {
      // No Android side (tests, other hosts).
    }
  }

  /// libmpv cannot see the refresh rate on Android: tell it, so its
  /// video sync and the stats overlay («Hz») follow the new mode.
  static Future<void> _tellMpv(
    PlayerEngine engine,
    double? hz,
    AfrStatus afr,
  ) async {
    if (hz == null || engine is! MediaKitEngine) return;
    engine.afr = afr;
    final p = engine.player.platform;
    if (p is! mk.NativePlayer) return;
    try {
      await p.setProperty('display-fps-override', hz.toStringAsFixed(3));
    } catch (e) {
      debugPrint('pa_player: display-fps-override: $e');
    }
  }

  /// `3840x2160@23.976` → 23.976.
  static double? refreshRateOf(String mode) {
    final at = mode.lastIndexOf('@');
    return at < 0 ? null : double.tryParse(mode.substring(at + 1));
  }

  /// Puts the display mode from before the player back (player closed).
  Future<void> restore() async {
    _matched = null;
    if (!enabled || !_switched) return;
    _switched = false;
    mode.value = null;
    try {
      await _putBack();
    } on PlatformException catch (e) {
      debugPrint('pa_player: display restore failed: $e');
    } on MissingPluginException {
      // No Android side.
    }
  }

  Future<void> _putBack() => _channel.invokeMethod<void>('restore');
}

/// Standard video frame rates and how they fit a display's refresh rates:
/// the policy of the Android side (`AfrModeSelector`), for the desktops.
abstract final class RefreshRates {
  static const standard = [
    23.976, 24.0, 25.0, 29.97, 30.0, 47.952, 48.0, 50.0, 59.94, 60.0, //
    100.0, 119.88, 120.0,
  ];

  /// An exact match: 23.976 against 24.000 is 0.1 % off, so it is not one.
  static const _strict = 0.0005;

  /// A match when there is no exact one (24.000 Hz for 23.976 fps).
  static const _loose = 0.002;

  /// The standard rate within 0.5 % of [fps]: containers give 23.9760246 or
  /// 24.900398.
  static double snap(double fps) {
    var best = standard.first;
    for (final r in standard) {
      if ((r - fps).abs() < (best - fps).abs()) best = r;
    }
    return (best - fps).abs() / best < 0.005 ? best : fps;
  }

  /// The hertz of a [rate] the system gave. Windows gives whole ones and cuts
  /// 23.976, 59.94 and 119.88 to 23, 59 and 119; Linux and macOS give them as
  /// they are.
  static double hzOf(num rate) => rate is int ? _ofWhole(rate) : rate * 1.0;

  static double _ofWhole(int hz) =>
      (hz + 1) % 24 == 0 || (hz + 1) % 30 == 0 ? (hz + 1) / 1.001 : hz * 1.0;

  /// The one of [rates] a [fps] video plays best at: the same rate, or its
  /// smallest multiple. [current] when it already fits; null when none does.
  static T? choose<T extends num>(Iterable<T> rates, T current, double fps) {
    if (!fps.isFinite || fps <= 1) return null;
    final video = snap(fps);
    for (final tolerance in const [_strict, _loose]) {
      if (_multiple(hzOf(current), video, tolerance) != null) return current;
      T? best;
      (int, double)? score;
      for (final rate in rates) {
        final hz = hzOf(rate);
        final k = _multiple(hz, video, tolerance);
        if (k == null) continue;
        final off = (hz - k * video).abs() / hz;
        if (score == null ||
            k < score.$1 ||
            (k == score.$1 && off < score.$2)) {
          best = rate;
          score = (k, off);
        }
      }
      if (best != null) return best;
    }
    return null;
  }

  static int? _multiple(double hz, double fps, double tolerance) {
    final k = (hz / fps).round();
    return k >= 1 && (hz - k * fps).abs() / hz <= tolerance ? k : null;
  }
}

/// The monitor under the app's window (PLAY-DSK-008).
abstract interface class MonitorModes {
  /// `fullscreen`: the window fills it; `width`, `height`, `rate`: its mode;
  /// `rates`: what it can do at this resolution.
  Future<Map<String, Object?>?> state();

  /// Sets one of the `rates`; false when the system refused.
  Future<bool> set(num rate);

  /// The mode from before the first [set].
  Future<void> restore();
}

/// Windows and macOS: the runner does it all (`display_mode.cpp`,
/// `DisplayRate.swift`).
class _RunnerModes implements MonitorModes {
  const _RunnerModes(this._channel);

  final MethodChannel _channel;

  @override
  Future<Map<String, Object?>?> state() => _channel.invokeMapMethod('state');

  @override
  Future<bool> set(num rate) async =>
      await _channel.invokeMethod<bool>('set', {'rate': rate}) ?? false;

  @override
  Future<void> restore() => _channel.invokeMethod('restore');
}

/// Auto frame rate on a computer (PLAY-DSK-008): the monitor follows the
/// video only while the window fills it, whichever way it got there (F, F11,
/// TV mode); a window among others leaves the monitor alone. If the app dies
/// the monitor goes back too: Windows and macOS do it themselves, on Linux a guard
/// ([LinuxDisplay]).
class WindowDisplayMatcher extends DisplayMatcher with WidgetsBindingObserver {
  WindowDisplayMatcher({
    required super.settings,
    super.channel,
    bool? enabled,
    this.settle = const Duration(milliseconds: 400),
    MonitorModes? monitor,
  }) : super(enabled: enabled ?? available) {
    _monitor =
        monitor ??
        (available && Platform.isLinux
            ? LinuxDisplay.forThisDesktop()
            : null) ??
        _RunnerModes(_channel);
    if (this.enabled) WidgetsBinding.instance.addObserver(this);
  }

  /// This build can set the refresh rate of a monitor.
  static bool get available =>
      !kIsWeb &&
      !Platform.environment.containsKey('FLUTTER_TEST') &&
      (Platform.isWindows ||
          Platform.isMacOS ||
          (Platform.isLinux && LinuxDisplay.detected != null));

  late final MonitorModes _monitor;

  /// How long the window's size must stay the same before it is looked at.
  final Duration settle;

  PlayerEngine? _engine;
  Timer? _timer;
  Future<void> _last = Future.value();
  bool _closed = false;

  @override
  void didChangeMetrics() {
    _timer?.cancel();
    if (_engine == null || _closed) return;
    _timer = Timer(settle, () => unawaited(_sync()));
  }

  @override
  Future<void> _match(
    PlayerEngine engine,
    ({double fps, int width, int height}) video,
  ) {
    _engine = engine;
    return _sync();
  }

  /// One at a time: a monitor takes a second or two to change.
  Future<void> _sync() => _last = _last.then((_) => _apply());

  Future<void> _apply() async {
    final engine = _engine;
    final video = _matched;
    if (_closed || engine == null || video == null) return;
    try {
      final state = await _monitor.state();
      if (state == null || _closed) return;
      if (state['fullscreen'] != true) return await _undo();
      final current = state['rate']! as num;
      final rate = RefreshRates.choose(
        (state['rates']! as List).cast<num>(),
        current,
        video.fps,
      );
      // BUG-233: not the mode of the video before.
      if (rate == null) return await _undo();
      if (rate != current) {
        if (!await _monitor.set(rate)) return;
        _switched = true;
      }
      final result =
          '${state['width']}x${state['height']}'
          '@${RefreshRates.hzOf(rate).toStringAsFixed(3)}';
      if (result == mode.value) return;
      mode.value = result;
      if (_closed) return;
      await DisplayMatcher._tellMpv(
        engine,
        RefreshRates.hzOf(rate),
        _switched ? AfrStatus.switched : AfrStatus.matched,
      );
    } on PlatformException catch (e) {
      debugPrint('pa_player: display match failed: $e');
    } on MissingPluginException {
      // No native side.
    }
  }

  Future<void> _undo() async {
    if (mode.value == null) return;
    mode.value = null;
    // 0: libmpv no longer has a rate of ours.
    if (_engine case final engine?) {
      await DisplayMatcher._tellMpv(engine, 0, AfrStatus.off);
    }
    if (!_switched) return;
    _switched = false;
    await _putBack();
  }

  @override
  Future<void> _putBack() => _monitor.restore();

  @override
  Future<void> restore() async {
    if (!enabled || _closed) return;
    _closed = true;
    _timer?.cancel();
    _engine = null;
    WidgetsBinding.instance.removeObserver(this);
    // A change under way is undone once it is done.
    await _last;
    await super.restore();
  }
}

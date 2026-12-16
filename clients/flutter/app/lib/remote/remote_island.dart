// SPDX-License-Identifier: MPL-2.0
//
// The remote outside the app on an iPhone (UI-050): a Live Activity in the
// Dynamic Island and on the Lock Screen (ios/RemoteActivity, channel
// `app.kinolune/remote_island`).
//
// iOS lets an activity start only while the app is in front and gives a
// background app no network. So the island appears for what plays when the
// app is open, its clock runs on by itself, and a key wakes the app: it
// connects again, sends the key until the device answers, and shows the
// state that came back.

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../widgets/artwork_image.dart';
import 'remote_controller.dart';
import 'remote_protocol.dart';

class RemoteIsland {
  RemoteIsland(
    this.remote, {
    this.channel = const MethodChannel('app.kinolune/remote_island'),
    Future<Uint8List?> Function(String url)? poster,
    bool Function()? asleep,
    bool? supported,
  }) : _poster = poster ?? _loadPoster,
       _asleep = asleep ?? _iosAsleep,
       supported = supported ?? (!kIsWeb && Platform.isIOS);

  final RemoteController remote;
  final MethodChannel channel;
  final Future<Uint8List?> Function(String url) _poster;

  /// iOS gives an app in the background no network: there silence says
  /// nothing about the device, and the island stays.
  final bool Function() _asleep;
  Timer? _waking;
  AppLifecycleListener? _lifecycle;

  static bool _iosAsleep() =>
      !kIsWeb &&
      Platform.isIOS &&
      WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed;

  /// The app is in front again: what still says nothing has ended.
  void onWake() {
    _waking?.cancel();
    _waking = Timer(const Duration(seconds: 8), _onChange);
  }

  /// iPhones and iPads; iOS below 17 answers and does nothing.
  final bool supported;

  Object? _shown;
  String? _artUrl;
  Uint8List? _art;

  void start() {
    if (!supported) return;
    channel.setMethodCallHandler(_onCall);
    remote.addListener(_onChange);
    _lifecycle = AppLifecycleListener(onResume: onWake);
    // One left by an app that was killed shows the past.
    unawaited(_call('end'));
    _onChange();
  }

  void dispose() {
    if (!supported) return;
    remote.removeListener(_onChange);
    _lifecycle?.dispose();
    _waking?.cancel();
    channel.setMethodCallHandler(null);
    unawaited(_call('end'));
  }

  void _onChange() {
    final p = remote.players.firstOrNull;
    if (p == null) {
      if (remote.fellSilent && _asleep()) return;
      if (_shown != null) unawaited(_call('end'));
      _shown = null;
      return;
    }
    final s = p.state;
    if (s.posterUrl != _artUrl) {
      _artUrl = s.posterUrl;
      _art = null;
      unawaited(_readArt(s.posterUrl));
    }
    // The island runs the clock on: the same state again is no news.
    final end = p.at.millisecondsSinceEpoch - s.positionMs ~/ s.rate;
    final shown = (
      p.deviceId,
      s.title,
      s.subtitle,
      s.durationMs,
      s.playing,
      s.rate,
      s.playing ? (end / 2000).round() : s.positionMs,
      _art != null,
    );
    if (shown == _shown) return;
    _shown = shown;
    unawaited(
      _call('show', {
        'device': p.deviceId,
        'name': p.deviceName ?? '',
        'title': s.title,
        'subtitle': s.subtitle,
        'posMs': p.positionAt(remote.now),
        'durMs': s.durationMs,
        'playing': s.playing,
        'rate': s.rate,
        'pad': s.pad,
        'art': _art,
      }),
    );
  }

  Future<void> _readArt(String? url) async {
    if (url == null) return;
    Uint8List? art;
    try {
      art = await _poster(url);
    } catch (e) {
      debugPrint('Remote island: no poster: $e');
    }
    if (art == null || url != _artUrl) return;
    _art = art;
    _onChange();
  }

  /// The poster small, as PNG; the native side makes it fit an activity.
  static Future<Uint8List?> _loadPoster(String url) async {
    final done = Completer<Uint8List?>();
    final stream = artworkProvider(
      url,
      width: 120,
    ).resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, _) async {
        stream.removeListener(listener);
        final data = await info.image.toByteData(
          format: ui.ImageByteFormat.png,
        );
        info.dispose();
        if (!done.isCompleted) done.complete(data?.buffer.asUint8List());
      },
      onError: (e, _) {
        stream.removeListener(listener);
        if (!done.isCompleted) done.complete(null);
      },
    );
    stream.addListener(listener);
    return done.future;
  }

  /// A key of the island: answers when the device did it, or with false.
  Future<Object?> _onCall(MethodCall call) async {
    if (call.method != 'key') return null;
    final args = call.arguments as Map;
    final device = args['device'] as String?;
    final command = keyOf(args['key'] as String? ?? '');
    if (device == null || command == null) return false;
    final done = await remote.sendSurely(device, command);
    // The native side takes a dead remote away.
    if (!done) _shown = null;
    return done;
  }

  /// `skip-back`, `up`, …: the names of `RemoteKeyIntent`.
  static RemoteCommand? keyOf(String key) => switch (key) {
    'skip-back' => const RemoteCommand(RemoteButton.skip, ms: -10000),
    'skip-forward' => const RemoteCommand(RemoteButton.skip, ms: 10000),
    _ => switch (RemoteButton.values.asNameMap()[key]) {
      null || RemoteButton.seek || RemoteButton.skip => null,
      final button => RemoteCommand(button),
    },
  };

  Future<void> _call(String method, [Map<String, Object?>? args]) async {
    try {
      await channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      // A test or an older runner.
    } on PlatformException catch (e) {
      debugPrint('Remote island: $e');
    }
  }
}

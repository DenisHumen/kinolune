// SPDX-License-Identifier: MPL-2.0
//
// The remote outside the app, on the channel `app.kinolune/remote_island`:
// on an iPhone a Live Activity in the Dynamic Island and on the Lock Screen
// (UI-050, ios/RemoteActivity), on a Mac a panel of the notch or of an icon
// in the menu bar (UI-051, macos/Runner/RemotePanel.swift).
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

import '../l10n/l10n.dart';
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
    this.mayShowTitle,
    this.privacy,
  }) : _poster = poster ?? _loadPoster,
       _asleep = asleep ?? iosAsleep,
       supported =
           supported ?? (!kIsWeb && (Platform.isIOS || Platform.isMacOS));

  final RemoteController remote;
  final MethodChannel channel;
  final Future<Uint8List?> Function(String url) _poster;

  /// Whether the title and the poster may be seen outside the app (null:
  /// always). BUG-267: with App Lock or a PIN the Lock Screen names the
  /// device only; the keys work.
  final bool Function()? mayShowTitle;

  /// Tells that [mayShowTitle] may have changed.
  final Listenable? privacy;

  /// iOS gives an app in the background no network: there silence says
  /// nothing about the device, and the island stays.
  final bool Function() _asleep;
  Timer? _waking;
  AppLifecycleListener? _lifecycle;

  static bool iosAsleep() =>
      !kIsWeb &&
      Platform.isIOS &&
      WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed;

  /// The app is in front again: what still says nothing has ended.
  void onWake() {
    _waking?.cancel();
    if (_shown == null) return;
    _waking = Timer(const Duration(seconds: 8), _onChange);
  }

  /// iPhones, iPads and Macs; iOS below 17 answers and does nothing.
  final bool supported;

  /// Off: nothing outside the app (the Mac's setting).
  bool get enabled => _enabled;
  bool _enabled = true;
  set enabled(bool value) {
    if (value == _enabled) return;
    _enabled = value;
    _onChange();
  }

  /// Names of the keys for the Mac's tooltips and VoiceOver: the extension
  /// of iOS has its own strings.
  Map<String, String> labels = const {};

  static Map<String, String> labelsOf(AppLocalizations l) => {
    'remote': l.remotePlaysElsewhere,
    'open': l.remoteOpenFull,
    'devices': l.remoteChooseDevice,
    'play': l.castPlay,
    'pause': l.castPause,
    'skip-back': l.castBack(10),
    'skip-forward': l.castForward(10),
    'up': l.remoteUp,
    'down': l.remoteDown,
    'left': l.remoteLeft,
    'right': l.remoteRight,
    'ok': l.remoteOk,
    'back': l.remoteBack,
    'home': l.remoteHome,
    'volumeUp': l.remoteVolumeUp,
    'volumeDown': l.remoteVolumeDown,
  };

  /// The device picked in the panel; else the latest to start.
  String? _picked;

  Object? _shown;
  String? _artUrl;
  Uint8List? _art;

  void start() {
    if (!supported) return;
    channel.setMethodCallHandler(_onCall);
    remote.addListener(_onChange);
    privacy?.addListener(_onChange);
    _lifecycle = AppLifecycleListener(onResume: onWake);
    // One left by an app that was killed shows the past.
    unawaited(_call('end'));
    _onChange();
  }

  void dispose() {
    if (!supported) return;
    remote.removeListener(_onChange);
    privacy?.removeListener(_onChange);
    _lifecycle?.dispose();
    _waking?.cancel();
    channel.setMethodCallHandler(null);
    unawaited(_call('end'));
  }

  void _onChange() {
    final players = _enabled ? remote.players : const <RemotePlayer>[];
    final p =
        players.where((p) => p.deviceId == _picked).firstOrNull ??
        players.firstOrNull;
    if (p == null) {
      if (remote.fellSilent && _asleep()) return;
      if (_shown != null) unawaited(_call('end'));
      _shown = null;
      return;
    }
    final s = p.state;
    final open = mayShowTitle?.call() ?? true;
    final poster = open ? s.posterUrl : null;
    if (poster != _artUrl) {
      _artUrl = poster;
      _art = null;
      unawaited(_readArt(poster));
    }
    // The island runs the clock on: the same state again is no news.
    final end = p.at.millisecondsSinceEpoch - s.positionMs ~/ s.rate;
    final shown = (
      p.deviceId,
      open,
      s.title,
      s.subtitle,
      s.durationMs,
      s.playing,
      s.rate,
      s.playing ? (end / 2000).round() : s.positionMs,
      _art != null,
      [for (final o in players) o.deviceId].join(' '),
    );
    if (shown == _shown) return;
    _shown = shown;
    unawaited(
      _call('show', {
        'device': p.deviceId,
        'name': p.deviceName ?? '',
        'title': open ? s.title : p.deviceName ?? '',
        'subtitle': open ? s.subtitle : null,
        'posMs': p.positionAt(remote.now),
        'durMs': s.durationMs,
        'playing': s.playing,
        'rate': s.rate,
        'pad': s.pad,
        'art': _art,
        'labels': labels,
        'others': [
          for (final o in players)
            if (o.deviceId != p.deviceId)
              {'id': o.deviceId, 'name': o.deviceName ?? ''},
        ],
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
    final args = call.arguments;
    if (args is! Map) return null;
    final device = args['device'] as String?;
    if (call.method == 'select') {
      _picked = device;
      _onChange();
      return null;
    }
    if (call.method != 'key') return null;
    final command = keyOf(args['key'] as String? ?? '', args['ms'] as int?);
    if (device == null || command == null) return false;
    final done = await remote.sendSurely(device, command);
    // The native side takes a dead remote away.
    if (!done) _shown = null;
    return done;
  }

  /// `skip-back`, `up`, …: the names of `RemoteKeyIntent`.
  static RemoteCommand? keyOf(String key, [int? ms]) => switch (key) {
    'seek' when ms != null => RemoteCommand(RemoteButton.seek, ms: ms),
    'skip-back' => const RemoteCommand(RemoteButton.skip, ms: -10000),
    'skip-forward' => const RemoteCommand(RemoteButton.skip, ms: 10000),
    _ => switch (RemoteButton.values.asNameMap()[key]) {
      null ||
      RemoteButton.seek ||
      RemoteButton.skip ||
      RemoteButton.take ||
      RemoteButton.open => null,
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

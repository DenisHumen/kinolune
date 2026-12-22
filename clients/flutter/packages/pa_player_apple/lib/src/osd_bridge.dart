// SPDX-License-Identifier: MPL-2.0
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// An engine event with the state after it, both as the contract's JSON
/// (`{"event": "position", "position_ms": …}`; state fields as in
/// `EngineState` of pa-playback, times in milliseconds).
@immutable
class EngineUpdate {
  const EngineUpdate(this.event, this.state);

  factory EngineUpdate.fromJson(String json) {
    final map = jsonDecode(json) as Map<String, Object?>;
    return EngineUpdate(
      (map['event']! as Map).cast<String, Object?>(),
      (map['state']! as Map).cast<String, Object?>(),
    );
  }

  final Map<String, Object?> event;
  final Map<String, Object?> state;

  /// Event tag: `snapshot`, `loading`, `loaded`, `position`, `playing_changed`, `ended`, `error`, `closed`…
  String get type => event['event']! as String;
}

/// Where the sound goes (iOS, iPadOS).
@immutable
class AudioRouteInfo {
  const AudioRouteInfo({
    required this.name,
    required this.airPlay,
    required this.external,
  });

  factory AudioRouteInfo.fromMap(Map<Object?, Object?> map) => AudioRouteInfo(
    name: map['name'] as String? ?? '',
    airPlay: map['airplay'] == true,
    external: map['external'] == true,
  );

  /// Output name ("AirPods", "Living Room").
  final String name;

  /// AirPlay: an Apple TV or AirPlay speaker plays the sound.
  final bool airPlay;

  /// Not the built-in speaker.
  final bool external;
}

/// The OSD side of the player: lives in the OSD Flutter engine above the
/// video and talks to the AlphaPlayerKit engine of the same player.
///
/// Commands follow the `PlayerEngine` contract: they return once accepted;
/// a rejected one throws [PlatformException] with the `EngineError` kind as
/// its code (`invalid_state`, `invalid_argument`, `unsupported`, `closed`…).
/// Results arrive through [updates] and [state]. Create it after
/// `WidgetsFlutterBinding.ensureInitialized()` (channels need the binding).
class PlayerOsdBridge {
  PlayerOsdBridge({
    this.commands = const MethodChannel('pa_player_apple/osd'),
    EventChannel events = const EventChannel('pa_player_apple/events'),
  }) : _events = events {
    // A prewarmed OSD starts before the player exists, so the first
    // subscription may reach no one: the player calls `attached` once its
    // side is ready, and the bridge subscribes again.
    commands.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'attached':
          await _subscribe();
        case 'pictureInPicture':
          pictureInPictureActive.value = call.arguments == true;
        case 'pictureInPicturePossible':
          pictureInPictureSupported.value = call.arguments == true;
        case 'route':
          route.value = AudioRouteInfo.fromMap(
            call.arguments as Map<Object?, Object?>,
          );
      }
    });
    _subscribe();
  }

  final MethodChannel commands;
  final EventChannel _events;
  StreamSubscription<Object?>? _subscription;
  final _updates = StreamController<EngineUpdate>.broadcast();

  /// Every event of the engine, in order.
  Stream<EngineUpdate> get updates => _updates.stream;

  /// The engine state (fold of all events); empty until the first event.
  final ValueNotifier<Map<String, Object?>> state = ValueNotifier(const {});

  /// The PiP window shows the video.
  final ValueNotifier<bool> pictureInPictureActive = ValueNotifier(false);

  /// The device can show picture in picture (hide the button otherwise).
  final ValueNotifier<bool> pictureInPictureSupported = ValueNotifier(false);

  /// Current audio output; `null` on the Mac and until the first report.
  final ValueNotifier<AudioRouteInfo?> route = ValueNotifier(null);

  Future<void> play() => _call('play');
  Future<void> pause() => _call('pause');
  Future<void> seek(int positionMs) => _call('seek', positionMs);
  Future<void> setRate(double rate) => _call('setRate', rate);
  Future<void> setVolume(double percent) => _call('setVolume', percent);

  /// `off`, `all` or `one`.
  Future<void> setRepeat(String mode) => _call('setRepeat', mode);
  Future<void> jump(int index) => _call('jump', index);

  /// `null` turns audio off.
  Future<void> setAudioTrack(String? id) => _call('setAudioTrack', id);

  /// `null` turns subtitles off.
  Future<void> setSubtitleTrack(String? id) => _call('setSubtitleTrack', id);
  Future<void> addExternalSubtitle(String uri, {String? title}) =>
      _call('addExternalSubtitle', {'uri': uri, 'title': title});

  /// `PlaybackStats` as JSON (codecs, decoder, dropped frames, bitrate).
  Future<Map<String, Object?>> stats() async {
    final json = await commands.invokeMethod<String>('stats');
    return (jsonDecode(json!) as Map).cast<String, Object?>();
  }

  /// Moves the video into the picture in picture window.
  Future<void> startPictureInPicture() => _call('startPictureInPicture');
  Future<void> stopPictureInPicture() => _call('stopPictureInPicture');

  /// Opens the system AirPlay and audio output picker.
  Future<void> showRoutePicker() => _call('showRoutePicker');

  /// Closes the player.
  Future<void> close() => _call('close');

  Future<void> _call(String method, [Object? args]) =>
      commands.invokeMethod<void>(method, args);

  Future<void> _subscribe() async {
    await _subscription?.cancel();
    _subscription = _events.receiveBroadcastStream().listen((raw) {
      final update = EngineUpdate.fromJson(raw as String);
      state.value = update.state;
      _updates.add(update);
    });
  }

  Future<void> dispose() async {
    commands.setMethodCallHandler(null);
    await _subscription?.cancel();
    await _updates.close();
    state.dispose();
    pictureInPictureActive.dispose();
    pictureInPictureSupported.dispose();
    route.dispose();
  }
}

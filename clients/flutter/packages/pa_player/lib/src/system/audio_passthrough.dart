// SPDX-License-Identifier: MPL-2.0
import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../engine/exclusive_device.dart';
import '../engine/player_engine.dart';
import 'linux_passthrough.dart';
import 'mac_passthrough.dart';

/// «Звук» (PLAY-AND-004): [auto] sends Dolby (AC-3, E-AC-3, TrueHD with
/// Atmos) and DTS untouched to a receiver or TV that takes them over HDMI
/// (passthrough); [decode] always decodes to PCM — for a receiver that
/// misbehaves, a soundbar without DTS, or to keep the app's volume and
/// audio processing (they do not apply to a bitstream).
enum AudioOutputMode {
  auto,
  decode;

  /// Before the user chooses: a box under a TV passes through; a computer
  /// decodes, since a bitstream takes the device away from the other apps
  /// and does not follow the volume (PLAY-DSK-004).
  static AudioOutputMode get standard => switch (defaultTargetPlatform) {
    TargetPlatform.windows ||
    TargetPlatform.linux ||
    TargetPlatform.macOS => decode,
    _ => auto,
  };

  /// `auto` / `decode`; anything else is [standard].
  static AudioOutputMode fromName(String? name) =>
      values.asNameMap()[name] ?? standard;
}

/// Passthrough for one video (PLAY-AND-004): [prepare] asks the system which
/// codecs the current output (HDMI EDID of the TV or receiver, the
/// system's surround setting) takes untouched, and [wrap] gives that list
/// to every video engine (mpv `audio-spdif`). Android and the desktops
/// (PLAY-DSK-004); elsewhere (and in tests, unless [enabled]) the engine
/// keeps decoding everything.
class AudioPassthrough {
  AudioPassthrough({
    required this.mode,
    MethodChannel? channel,
    bool? enabled,
    Future<String> Function()? ask,
  }) : _channel = channel ?? const MethodChannel(channelName),
       _ask =
           ask ??
           (kIsWeb || channel != null
               ? null
               : Platform.isLinux
               ? LinuxPassthrough.ask
               : Platform.isMacOS
               ? MacPassthrough.ask
               : null),
       enabled =
           enabled ??
           (!kIsWeb &&
               (Platform.isAndroid ||
                   Platform.isWindows ||
                   Platform.isMacOS &&
                       !Platform.environment.containsKey('FLUTTER_TEST') ||
                   LinuxExclusiveDevice.available));

  static const channelName = 'app.kinolune/audio_passthrough';

  final AudioOutputMode mode;
  final MethodChannel _channel;

  /// Linux and macOS: asked here, not in the runner.
  final Future<String> Function()? _ask;

  /// False where the system is not asked.
  final bool enabled;

  /// mpv's `audio-spdif` after [prepare]: `ac3,eac3,dts,dts-hd,truehd` or a
  /// part of it, empty when everything is decoded.
  String get codecs => _codecs;
  String _codecs = '';

  /// Reads the output's capabilities; call before the player opens, so the
  /// first audio already starts the right way (no re-init a second in).
  Future<String> prepare() async {
    if (!enabled || mode == AudioOutputMode.decode) return _codecs = '';
    if (_ask case final ask?) {
      try {
        return _codecs = await ask();
      } catch (e) {
        debugPrint('pa_player: audio passthrough capabilities failed: $e');
        return _codecs = '';
      }
    }
    try {
      _codecs =
          await _channel.invokeMethod<String>('spdif', {'mode': mode.name}) ??
          '';
    } on PlatformException catch (e) {
      debugPrint('pa_player: audio passthrough capabilities failed: $e');
      _codecs = '';
    } on MissingPluginException {
      // No native side (tests, other hosts).
      _codecs = '';
    }
    return _codecs;
  }

  /// Wraps [base] so every video engine it makes gets [codecs]. Music and
  /// books stay decoded (gapless, volume, no receiver re-sync per track).
  PlayerEngineFactory wrap(PlayerEngineFactory base) => ({bool video = true}) {
    final engine = base(video: video);
    if (engine case final AudioPassthroughEngine e when enabled && video) {
      unawaited(e.setAudioPassthrough(_codecs));
    }
    return engine;
  };
}

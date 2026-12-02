// SPDX-License-Identifier: MPL-2.0
import 'dart:convert';

import 'package:flutter/services.dart';

/// One playlist item (`MediaSource` of the contract).
class PlayerItem {
  const PlayerItem(this.uri, {this.title});

  /// `file://` URI or path, or `http(s)://` (including the loopback pa-proxy).
  final String uri;
  final String? title;

  Map<String, Object?> toJson() => {'uri': uri, 'title': ?title};
}

/// Starts the native player from the app.
class PaPlayerAndroid {
  PaPlayerAndroid._();

  /// Channel to the plugin; replaceable in tests.
  static MethodChannel channel = const MethodChannel('pa_player_android');

  /// Opens the player Activity with [items] (`OpenRequest` of the contract).
  ///
  /// Completes when the player closes, with the last engine state as JSON
  /// (`position_ms`, `duration_ms`, `completed`, `playlist_index`…), or
  /// `null` if the Activity ended without one. [nativeOsd] uses the Media3
  /// controller instead of the Flutter OSD (fallback for devices where a
  /// Flutter layer above HDR video misbehaves, ADR-0008).
  ///
  /// [display] (PLAY-AND-005): what the player may do with the display —
  /// `frame_rate` (`auto`/`off`), `resolution` and `dynamic_range` (bools),
  /// as `DisplayMatchSettings.toJson()` of pa_player gives them. Without it:
  /// frame rate on, resolution kept, native Dolby Vision where possible.
  ///
  /// [audioOutput] (PLAY-AND-004): `auto` passes Dolby and DTS untouched to
  /// a receiver that takes them, `decode` always decodes to PCM (as
  /// `AudioOutputMode.name` of pa_player). Without it: `auto`.
  ///
  /// [tag] (PLAY-AND-003): the app's id of what plays. The system may
  /// destroy the app's engine while the player is in front; then this call
  /// never completes, and the next start gets the state from
  /// [takeLastPlayback] with this tag.
  static Future<Map<String, Object?>?> open(
    List<PlayerItem> items, {
    int index = 0,
    int startPositionMs = 0,
    bool play = true,
    bool nativeOsd = false,
    String osdEntrypoint = 'osdMain',
    Map<String, Object?>? display,
    String? audioOutput,
    String? tag,
  }) async {
    if (items.isEmpty) throw ArgumentError.value(items, 'items', 'empty');
    final request = {
      'items': [for (final i in items) i.toJson()],
      'index': index,
      'start_position_ms': startPositionMs,
      'play': play,
      'display': ?display,
      'audio_output': ?audioOutput,
    };
    final state = await channel.invokeMethod<String>('open', {
      'request': jsonEncode(request),
      'native_osd': nativeOsd,
      'osd_entrypoint': osdEntrypoint,
      'tag': ?tag,
    });
    return state == null ? null : (jsonDecode(state) as Map).cast<String, Object?>();
  }

  /// The last playback whose [open] call was lost with the app's engine
  /// (low memory, process death): its tag and last engine state, once; or
  /// null. Call it when the app starts.
  static Future<({String tag, Map<String, Object?> state})?> takeLastPlayback() async {
    final json = await channel.invokeMethod<String>('takeLastPlayback');
    if (json == null) return null;
    final m = (jsonDecode(json) as Map).cast<String, Object?>();
    final tag = m['tag'];
    final state = m['state'];
    if (tag is! String || state is! Map) return null;
    return (tag: tag, state: state.cast<String, Object?>());
  }

  /// Which engine plays a file (PLAY-AND-007): `media3`, `mpv` (the libmpv
  /// fallback, i.e. the app's standard player) or null when the file's type
  /// is unknown — then Media3 tries and the app falls back if it fails.
  /// [facts] are the probe's names as in `pa_playback::ProbeFacts`:
  /// `container`, `video_codec`, `hdr`, `audio_formats`, `file_name`. The
  /// core decides by its capability matrix, refined by this device's
  /// decoders.
  static Future<String?> chooseEngine(Map<String, Object?> facts) async {
    final json = await channel.invokeMethod<String>('chooseEngine', {
      'facts': jsonEncode(facts),
    });
    if (json == null) return null;
    final engine = (jsonDecode(json) as Map)['engine'];
    return engine is String ? engine : null;
  }

  /// Starts the OSD engine in advance so opening the player does not wait
  /// for it (ADR-0008: its start blocks the main thread).
  static Future<void> prewarmOsd({String osdEntrypoint = 'osdMain'}) =>
      channel.invokeMethod<void>('prewarmOsd', {'osd_entrypoint': osdEntrypoint});
}

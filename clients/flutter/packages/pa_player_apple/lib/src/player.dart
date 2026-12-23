// SPDX-License-Identifier: MPL-2.0
import 'dart:convert';

import 'package:flutter/services.dart';

/// One playlist item (`MediaSource` of the contract) with what the system
/// media controls (lock screen, Control Center, the Mac menu bar) show.
class PlayerItem {
  const PlayerItem(
    this.uri, {
    this.title,
    this.subtitle,
    this.artworkPath,
    this.facts,
  });

  /// `file://` URI or path, or `http(s)://` (including the loopback pa-proxy).
  final String uri;
  final String? title;

  /// Second line in Now Playing: show and episode, channel.
  final String? subtitle;

  /// Local image file (poster) for Now Playing.
  final String? artworkPath;

  /// What the library knows about the file, for the choice of the engine
  /// (PLAY-APL-011): the names of `pa_playback::AppleMediaFacts` —
  /// `container`, `video_codec`, `hdr`, `audio_formats`, `source`… All
  /// optional, no null values.
  final Map<String, Object?>? facts;

  Map<String, Object?> toJson() => {
    'uri': uri,
    'title': ?title,
    'subtitle': ?subtitle,
    'artwork': ?artworkPath,
    'facts': ?facts,
  };
}

/// Starts the native player from the app.
class PaPlayerApple {
  PaPlayerApple._();

  /// Channel to the plugin; replaceable in tests.
  static MethodChannel channel = const MethodChannel('pa_player_apple');

  /// Shows the player with [items] (`OpenRequest` of the contract): full
  /// screen over the app on iPhone and iPad, over the window content on the
  /// Mac.
  ///
  /// Completes when the player closes, with the last engine state as JSON
  /// (`position_ms`, `duration_ms`, `completed`, `playlist_index`…), or
  /// `null`. [nativeOsd] shows the video without a Flutter OSD.
  /// [ownEngine] (beta, PLAY-APL-005) plays with our own engine: HDR and
  /// Dolby Vision as the system shows them; libmpv takes over by itself for a
  /// file it cannot open. A split film (`edl://`) and a live stream stay with
  /// libmpv (PLAY-APL-011).
  static Future<Map<String, Object?>?> open(
    List<PlayerItem> items, {
    int index = 0,
    int startPositionMs = 0,
    bool play = true,
    bool nativeOsd = false,
    bool ownEngine = false,
    String osdEntrypoint = 'osdMain',
  }) async {
    if (items.isEmpty) throw ArgumentError.value(items, 'items', 'empty');
    final request = {
      'items': [for (final i in items) i.toJson()],
      'index': index,
      'start_position_ms': startPositionMs,
      'play': play,
      if (ownEngine) 'own_engine': true,
    };
    final state = await channel.invokeMethod<String>('open', {
      'request': jsonEncode(request),
      'native_osd': nativeOsd,
      'osd_entrypoint': osdEntrypoint,
    });
    return state == null
        ? null
        : (jsonDecode(state) as Map).cast<String, Object?>();
  }

  /// Starts the OSD engine in advance so opening the player does not wait
  /// for Dart to start.
  static Future<void> prewarmOsd({String osdEntrypoint = 'osdMain'}) => channel
      .invokeMethod<void>('prewarmOsd', {'osd_entrypoint': osdEntrypoint});

  /// Whether this device can show picture in picture.
  static Future<bool> isPictureInPictureSupported() async =>
      await channel.invokeMethod<bool>('isPictureInPictureSupported') ?? false;
}

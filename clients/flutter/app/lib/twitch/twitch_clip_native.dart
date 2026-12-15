// SPDX-License-Identifier: MPL-2.0
//
// Clips in the native player (BUG-065, full builds only). The clip embed
// of TWI-036 needs the web view to decode H.264; WebKitGTK does that
// through GStreamer, which a fresh Linux often lacks (Twitch error #4000).
// Where the signed config allows native Twitch playback, a clip plays in
// libmpv instead: GQL `VideoAccessToken_Clip` gives its MP4 files (one per
// quality, signed), the core's loopback proxy reads the chosen one (our
// FFmpeg has no TLS) and the player opens the proxy's URL. Without the
// clip query hash in the config, or when GQL refuses, the embed plays it.

import 'package:flutter/foundation.dart';

import 'twitch_native.dart';

/// The loopback proxy in front of one clip file.
abstract class TwitchClipSession {
  /// What the player opens (`http://127.0.0.1:<port>/<token>/clip.mp4`).
  String get url;

  void close();
}

/// The core side of native clips.
abstract class TwitchClipSource {
  /// The qualities of the clip [slug], best first. Throws
  /// [TwitchNativeError]; `fallsBackToEmbed`: the clip embed may play it.
  Future<TwitchNativeStream> resolveClip(String slug);

  /// Starts the proxy for a quality's [url].
  TwitchClipSession openClip(String url);
}

/// One clip quality as a [TwitchQuality]: `1080p60`, `720p` (30 fps and
/// unknown rates are not named, like Twitch's own labels). [isSource]: the
/// best one.
TwitchQuality twitchClipQuality({
  required String quality,
  required String url,
  int? height,
  double? frameRate,
  bool isSource = false,
}) {
  final h = height ?? int.tryParse(quality.replaceAll(RegExp(r'p$'), ''));
  final fps = frameRate == null || frameRate <= 0 ? null : frameRate.round();
  final name = h == null ? quality : '${h}p';
  final label = fps != null && fps > 30 ? '$name$fps' : name;
  return TwitchQuality(
    id: label,
    label: label,
    url: url,
    isSource: isSource,
    height: h ?? 0,
    frameRate: frameRate,
  );
}

/// One MP4 file of a clip, as GQL lists it.
@immutable
class TwitchClipFile {
  const TwitchClipFile({
    required this.quality,
    required this.url,
    this.height,
    this.frameRate,
  });

  /// Twitch's label (`1080`, `720`, …).
  final String quality;
  final String url;
  final int? height;
  final double? frameRate;
}

/// The files of a clip as qualities, best first (height, then frame
/// rate), the best marked as the source. Files without a URL are dropped.
TwitchNativeStream twitchClipStream(List<TwitchClipFile> files) {
  final qualities = [
    for (final f in files)
      if (f.url.isNotEmpty)
        twitchClipQuality(
          quality: f.quality,
          url: f.url,
          height: f.height,
          frameRate: f.frameRate,
        ),
  ];
  final sorted = sortQualities(qualities);
  return TwitchNativeStream([
    for (var i = 0; i < sorted.length; i++)
      TwitchQuality(
        id: sorted[i].id,
        label: sorted[i].label,
        url: sorted[i].url,
        isSource: i == 0,
        height: sorted[i].height,
        frameRate: sorted[i].frameRate,
      ),
  ]);
}

/// The quality to play: the remembered Twitch quality
/// (`Preferences.twitchQuality`: `source` or a height) when the clip has
/// it or a lower one, else the lowest; `audio_only` (clips have no audio
/// rendition) plays the lowest video.
TwitchQuality? pickClipQuality(TwitchNativeStream clip, String? preference) {
  if (clip.qualities.isEmpty) return null;
  if (preference == 'audio_only') return clip.qualities.last;
  return pickQuality(clip, preference);
}

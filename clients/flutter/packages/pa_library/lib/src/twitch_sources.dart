// SPDX-License-Identifier: MPL-2.0

// TWI-015: where a Twitch VOD or recording plays from and where it
// resumes. The core orders the places (a file on this device → a file in
// the home network, own server first → the own server from outside →
// online while Twitch keeps the VOD) and maps a position between a
// recording and its VOD; RustLibrary resolves each file to what the
// player opens. Libraries without the core (v0, the demo) know none.

import 'models.dart';

/// Where a [TwitchPlaySource] plays from, best first.
enum TwitchSourceRoute {
  /// A file on this device.
  device,

  /// A file in the home network.
  lan,

  /// A file on the own server from outside (iroh, a relay).
  remote,

  /// Twitch itself.
  online,
}

/// How the app reaches a network source now.
enum TwitchSourceReach {
  /// In the home network.
  lan,

  /// From outside (the own server only).
  remote,
}

/// One place a VOD or recording can be played from.
class TwitchPlaySource {
  const TwitchPlaySource({
    required this.route,
    required this.playKey,
    this.offsetMs = 0,
    this.uri,
    this.sourceId,
    this.onServer = false,
  });

  final TwitchSourceRoute route;

  /// The key the player saves its position under (`twitch:vod:<id>` or
  /// `twitch:rec:<stream_id>`): a linked recording offered for a VOD has
  /// the other key.
  final String playKey;

  /// Position in this source = position in the asked key + [offsetMs].
  final int offsetMs;

  /// What the player opens: a local path or a loopback stream URL (it
  /// holds a per-process secret: do not show or log it). Null online, or
  /// when the stream proxy does not run.
  final String? uri;

  /// The library source of the file; null online.
  final String? sourceId;

  /// The file is on the user's own Kinolune server.
  final bool onServer;

  bool get isFile => route != TwitchSourceRoute.online;

  /// Position in this source of [positionMs] in the asked key; null when
  /// that moment is not in it (a recording that started later).
  int? positionIn(int positionMs) {
    final p = positionMs + offsetMs;
    return p < 0 ? null : p;
  }

  @override
  String toString() => 'TwitchPlaySource(${route.name}, $playKey)';
}

/// A library that knows where Twitch VODs and recordings play from.
abstract interface class LibraryTwitchSources {
  /// Places to play [key] (`twitch:vod:<id>`, `twitch:rec:<stream_id>`)
  /// from, best first. [reach] maps the network sources the app can reach
  /// now (by source id); files of the others are left out. [now] decides
  /// whether Twitch still keeps the VOD.
  Future<List<TwitchPlaySource>> twitchSources(
    String key, {
    Map<String, TwitchSourceReach> reach = const {},
    DateTime? now,
  });

  /// Where [key] resumes, in its own timeline: the newest position saved
  /// under it or under a linked key (a recording and its VOD). Null:
  /// nothing saved, or watched to the end.
  Future<Progress?> twitchResume(String key);
}

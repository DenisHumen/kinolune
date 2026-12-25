// SPDX-License-Identifier: MPL-2.0
//
// TWI-015: where a Twitch VOD or saved stream plays from, and from where.
//
// The core orders the places (pa-catalog `twitch_source.rs`): a file on
// this device → a file in the home network (own server first) → the own
// server from outside → online while Twitch keeps the VOD. The app says
// which network sources it can reach now (the availability monitor,
// NET-024: up, or not probed yet) and opens the first place it can play.
// The position is the newest one saved under the key or a linked key (a
// recording and its VOD), moved into the chosen file's timeline: a VOD
// started online on the phone goes on from the file on the server on the
// TV.
//
// Not yet: the own server from outside (iroh) — the app has no remote
// route to it yet, so a source is never passed as `remote`.

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:pa_library/pa_library.dart'
    show
        Library,
        LibraryTwitchSources,
        Progress,
        TwitchPlaySource,
        TwitchSourceReach;

import '../sources/availability.dart';

/// The network sources the app can reach now, by source id: up, or not
/// probed yet (the first probe may still be running; the TV is at home
/// with its server far more often than not).
Map<String, TwitchSourceReach> twitchReach(AvailabilityService availability) =>
    {
      for (final t in availability.targets)
        if (t.sourceId case final id?)
          if (t.status.isUp || t.status == Availability.unknown)
            id: TwitchSourceReach.lan,
    };

/// What to play and where to start.
class TwitchPlayPlan {
  const TwitchPlayPlan({
    required this.source,
    required this.startMs,
    this.resumed = false,
  });

  final TwitchPlaySource source;

  /// Where to start, in [source]'s timeline.
  final int startMs;

  /// [startMs] is a saved position (not the caller's start).
  final bool resumed;

  @override
  String toString() =>
      'TwitchPlayPlan($source @ $startMs${resumed ? ', resumed' : ''})';
}

/// The newest position of [key] and the keys linked to it, in [key]'s
/// timeline; null when the library has no core or nothing is saved.
Future<Progress?> twitchLinkedResume(Library library, String? key) async {
  if (key == null || library is! LibraryTwitchSources) return null;
  try {
    return await (library as LibraryTwitchSources).twitchResume(key);
  } catch (e) {
    debugPrint('Twitch resume of $key: $e');
    return null;
  }
}

/// Where [key] (`twitch:vod:<id>`, `twitch:rec:<stream_id>`) plays from:
/// the best place the app can open, starting at the saved position (or
/// at [startAt] of the caller, in [key]'s timeline, when nothing is
/// saved, or with [exact] always). A file that does not hold the moment (a
/// recording that started later) is passed over. Null: the library knows no places (no
/// core, the demo) or none is left — the caller plays online as before.
Future<TwitchPlayPlan?> planTwitchPlayback({
  required Library library,
  required AvailabilityService availability,
  required String key,
  Duration? startAt,
  bool exact = false,
  DateTime? now,
}) async {
  if (library is! LibraryTwitchSources) return null;
  final sources = library as LibraryTwitchSources;
  final List<TwitchPlaySource> found;
  try {
    found = await sources.twitchSources(
      key,
      reach: twitchReach(availability),
      now: now,
    );
  } catch (e) {
    debugPrint('Twitch sources of $key: $e');
    return null;
  }
  if (found.isEmpty) return null;
  final resume = exact ? null : await twitchLinkedResume(library, key);
  for (final s in found) {
    if (s.isFile && s.uri == null) continue;
    if (resume != null) {
      final at = s.positionIn(resume.positionMs);
      if (at == null) continue;
      return TwitchPlayPlan(source: s, startMs: at, resumed: true);
    }
    final from = startAt?.inMilliseconds ?? 0;
    final at = s.positionIn(from);
    if (at == null && exact) continue;
    return TwitchPlayPlan(source: s, startMs: at ?? 0);
  }
  return null;
}

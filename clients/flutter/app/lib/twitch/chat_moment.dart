// SPDX-License-Identifier: MPL-2.0
//
// The moment of a recording a chat message was written in (TWI-053): the
// own recording or saved file first, then the VOD the message came from,
// then the channel's VOD that was on air at that time. Playback starts a
// little before the message.

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:pa_core/pa_core.dart' show CoreHistoryLine;

import 'twitch_archive.dart';
import 'twitch_backend.dart';
import 'twitch_models.dart';

/// How long before the message playback starts.
const kChatMomentLead = Duration(seconds: 10);

/// Where the moment of a message is.
sealed class ChatMoment {
  const ChatMoment();
}

/// In a file of this device.
class MomentInFile extends ChatMoment {
  const MomentInFile(this.file, this.at);
  final TwitchSavedFile file;

  /// Where to start.
  final Duration at;
}

/// In a VOD on Twitch.
class MomentInVod extends ChatMoment {
  const MomentInVod(this.videoId, this.at, {this.video});
  final String videoId;
  final Duration at;

  /// What Twitch says about it, when it was asked.
  final TwitchVideo? video;
}

/// Neither saved here nor on Twitch any more.
class MomentGone extends ChatMoment {
  const MomentGone();
}

/// Twitch could not be asked (no network, signed out).
class MomentUnknown extends ChatMoment {
  const MomentUnknown();
}

Duration _lead(Duration at) =>
    at > kChatMomentLead ? at - kChatMomentLead : Duration.zero;

/// Finds the moment of [line] in the [archive] of this device and among
/// the VODs [backend] knows.
Future<ChatMoment> findChatMoment(
  CoreHistoryLine line, {
  TwitchArchive? archive,
  required TwitchBackend backend,
}) async {
  final when = DateTime.fromMillisecondsSinceEpoch(line.tsMs);
  final offset = line.vodOffsetMs == null
      ? null
      : Duration(milliseconds: line.vodOffsetMs!);
  if (archive != null) {
    try {
      final files = await archive.saved();
      for (final f in files) {
        final at = _inFile(f, line, when, offset);
        if (at != null) return MomentInFile(f, _lead(at));
      }
    } catch (e) {
      debugPrint('Chat history: saved files: $e');
    }
  }
  final List<TwitchVideo> videos;
  try {
    // An old line of a channel seen without a sign-in has no channel id.
    if (line.channelId.isEmpty) throw const FormatException('no channel');
    videos = await backend.videos(line.channelId, limit: 100);
  } catch (e) {
    debugPrint('Chat history: VODs of ${line.channel}: $e');
    // The VOD is known: the player says if it is gone.
    if (line.vodId case final id? when offset != null) {
      return MomentInVod(id, _lead(offset));
    }
    return const MomentUnknown();
  }
  for (final v in videos) {
    if (v.id == line.vodId && offset != null) {
      return MomentInVod(v.id, _lead(offset), video: v);
    }
  }
  for (final v in videos) {
    if (v.type != TwitchVideoType.archive) continue;
    final at = when.difference(v.publishedAt);
    if (!at.isNegative && at <= v.duration) {
      return MomentInVod(v.id, _lead(at), video: v);
    }
  }
  return const MomentGone();
}

/// Where [line] is in [f]; null: not in it.
Duration? _inFile(
  TwitchSavedFile f,
  CoreHistoryLine line,
  DateTime when,
  Duration? offset,
) {
  if (f.kind == TwitchSavedKind.clip) return null;
  if (f.kind == TwitchSavedKind.vod) {
    return f.videoId != null && f.videoId == line.vodId ? offset : null;
  }
  final sameChannel = line.channelId.isNotEmpty
      ? f.userId == line.channelId
      : f.login?.toLowerCase() == line.channel.toLowerCase();
  final from = f.recordedAt;
  final length = f.duration;
  if (!sameChannel || from == null || length == null) return null;
  final at = when.difference(from);
  return at.isNegative || at > length ? null : at;
}

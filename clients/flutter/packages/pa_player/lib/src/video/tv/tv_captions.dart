// SPDX-License-Identifier: MPL-2.0
//
// DSN-075: somebody skips back on a TV because a line was not heard. The
// subtitles come up by themselves for the part heard once more, and go when
// the film is where it was.

import '../../engine/player_engine.dart';
import '../../subtitles/languages.dart' show normalizeLanguage;

/// The subtitles for what is heard again: in the language of the audio, else
/// in the first of [languages] there is. Null when there are neither.
MediaTrack? captionsAfterSkipTrack(
  List<MediaTrack> tracks, {
  String? audioLanguage,
  List<String> languages = const [],
  bool sdhFirst = false,
}) {
  final wanted = <String>{
    for (final l in [?audioLanguage, ...languages]) ?normalizeLanguage(l),
  };
  for (final language in wanted) {
    MediaTrack? best;
    for (final t in tracks) {
      // Forced ones have only the foreign lines.
      if (t.isOff || t.forced || t.commentary) continue;
      if (normalizeLanguage(t.language) != language) continue;
      if (best == null ||
          (t.hearingImpaired == sdhFirst && best.hearingImpaired != sdhFirst)) {
        best = t;
      }
    }
    if (best != null) return best;
  }
  return null;
}

/// Turns subtitles on after a skip back and off again. It never touches a
/// track somebody chose, nor the lines for foreign speech.
class CaptionsAfterSkip {
  CaptionsAfterSkip({required this.pick, required this.select});

  /// The track to show, null for none ([captionsAfterSkipTrack]).
  final MediaTrack? Function(EngineState s) pick;
  final void Function(MediaTrack track) select;

  /// Subtitles go a little after the place of the first skip.
  static const after = Duration(seconds: 2);

  /// Farther back it is another scene somebody looks for, not a line.
  static const farthest = Duration(minutes: 2);

  MediaTrack? _shown;

  /// The engine has told of [_shown]: it takes a moment, and until then the
  /// track before it is no choice of a person.
  bool _told = false;
  Duration _from = Duration.zero;

  /// Whether the subtitles on the screen are of this class.
  bool get active => _shown != null;

  /// Call before the seek from the state [s] to [target]: the engine then
  /// reads the lines from the new place at once.
  void skip(EngineState s, Duration target) {
    if (_taken(s)) _shown = null;
    if (_shown == null) {
      if (target >= s.position) return;
      final now = s.subtitleTrack;
      if (now != null && !now.isOff) return;
      if (s.position - target > farthest) return;
      final track = pick(s);
      if (track == null) return;
      _from = s.position;
      _shown = track;
      _told = false;
      select(track);
    } else if (_from - target > farthest || target >= _from + after) {
      end(s);
    }
  }

  /// The film goes on: [s] is its state now.
  void tick(EngineState s) {
    if (_shown == null) return;
    // Somebody chose another track, or turned these off: theirs now.
    if (_taken(s)) {
      _shown = null;
    } else if (s.position >= _from + after) {
      end(s);
    }
  }

  bool _taken(EngineState s) {
    if (_shown == null) return false;
    if (s.subtitleTrack?.id == _shown!.id) {
      _told = true;
      return false;
    }
    return _told;
  }

  void end(EngineState s) {
    final mine = _shown != null && !_taken(s);
    _shown = null;
    if (mine) select(MediaTrack.off);
  }

  /// Chosen by a person, or another film: nothing is turned off any more.
  void forget() => _shown = null;
}

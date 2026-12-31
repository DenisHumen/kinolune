// SPDX-License-Identifier: MPL-2.0
//
// Library side of the playback session (PLAY-005): where to resume and what
// plays next. The rules mirror the core: `start_position` of `pa-playback`
// and `next_episode` of `pa-library` (LIB-011).

import 'episode_order.dart';
import 'library.dart' show continueWatchingMax, continueWatchingMin;
import 'models.dart';

/// Where "Resume" opens an item: the saved position while the item is in
/// progress (2 %..95 % of a known duration), else the beginning. With an
/// unknown duration a saved position is trusted. "Start over" always passes 0.
///
/// Something already watched and left near its end (90 %) was left in the
/// credits: it starts again, and does not jump to the next episode (BUG-480).
int resumePositionMs(Progress? p) {
  if (p == null || p.positionMs <= 0) return 0;
  if (p.durationMs <= 0) return p.positionMs;
  final f = p.positionMs / p.durationMs;
  final max = p.watched ? _rewatchMax : continueWatchingMax;
  return f >= continueWatchingMin && f <= max ? p.positionMs : 0;
}

const double _rewatchMax = 0.9;

const int _noNumber = 1 << 30;

bool _isRegular(LibraryItem e) => (e.season ?? 1) >= 1;

int _compare(LibraryItem a, LibraryItem b) {
  final s = (a.season ?? 1).compareTo(b.season ?? 1);
  if (s != 0) return s;
  final e = (a.episode ?? _noNumber).compareTo(b.episode ?? _noNumber);
  if (e != 0) return e;
  final f = a.filePath.compareTo(b.filePath);
  return f != 0 ? f : a.id.compareTo(b.id);
}

/// The episode after [current] among [episodes] of its show (Up Next):
/// after a regular episode the next regular one across seasons (S1E10 →
/// S2E1), skipping specials; after a special (season 0) the next special.
/// Episodes of the same file (multi-episode files) are skipped.
LibraryItem? nextEpisodeIn(
  Iterable<LibraryItem> episodes,
  LibraryItem current,
) {
  final regular = _isRegular(current);
  final candidates =
      episodes
          .where(
            (e) =>
                e.kind == ItemKind.episode &&
                e.id != current.id &&
                e.filePath != current.filePath &&
                _isRegular(e) == regular &&
                _compare(e, current) > 0,
          )
          .toList()
        ..sort(_compare);
  return candidates.isEmpty ? null : candidates.first;
}

/// What «Продолжить» of a show plays: the episode and whether it resumes
/// from its saved position.
typedef ShowContinueTarget = ({ShowEpisode episode, bool resume});

/// Of two episodes marked at the same moment, whether [a] says where the show
/// goes on: a seen one before one marked unwatched, a regular one before a
/// special (BUG-480), then the last of the seen and the first of the unwatched.
bool _decides(ShowEpisode a, ShowEpisode b) {
  if (a.unseen != b.unseen) return b.unseen;
  final regular = _isRegular(a.item);
  if (regular != _isRegular(b.item)) return regular;
  final later = _compare(a.item, b.item) > 0;
  return a.unseen ? !later : later;
}

/// «Продолжить» of a show (PLAY-005): the latest played episode decides;
/// of episodes marked at the same moment, the last in the show's order, and
/// of episodes marked unwatched together, the first (BUG-439).
/// Finished (watched or past 95 %): the next episode ([nextEpisodeIn]),
/// from its own position if it has one. Started: that episode from its
/// position; opened for a moment only (BUG-130): that episode from the
/// start, never back to the first one. Nothing played, or the last episode
/// finished: the first regular episode.
///
/// BUG-020: a watched episode is finished even if a later report saved a
/// small position over it (a replay started by accident at the end), as in
/// the core's "Continue watching", where watched rows are never in
/// progress; it resumes only when it is the last episode.
ShowContinueTarget? showContinueTarget(List<ShowEpisode> episodes) {
  if (episodes.isEmpty) return null;
  ShowEpisode? latest;
  for (final e in episodes) {
    final p = e.progress;
    if (p == null) continue;
    final last = latest?.progress?.updatedAt;
    // BUG-173: one action marks many episodes at the same moment (all
    // previous, a season); the latest of them in the show's order decides.
    // BUG-439: taken back, they start again from the first of them.
    if (latest == null ||
        p.updatedAt.isAfter(last!) ||
        (p.updatedAt == last && _decides(e, latest))) {
      latest = e;
    }
  }
  if (latest != null) {
    final finished =
        latest.watched || latest.progress!.fraction > continueWatchingMax;
    if (finished) {
      final next = nextEpisodeIn([
        for (final e in episodes) e.item,
      ], latest.item);
      if (next != null) {
        final e = episodes.firstWhere((e) => e.item.id == next.id);
        return (episode: e, resume: resumePositionMs(e.progress) > 0);
      }
    }
    final resume = resumePositionMs(latest.progress) > 0;
    if (resume || !finished) return (episode: latest, resume: resume);
  }
  final first = episodes.firstWhere(
    (e) => (e.item.season ?? 1) >= 1,
    orElse: () => episodes.first,
  );
  return (episode: first, resume: false);
}

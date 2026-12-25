// SPDX-License-Identifier: MPL-2.0
//
// Seasons in the search (UI-071): a show with several seasons is followed by
// a card of each, with the season's own poster and year; a card opens the
// show on that season. The TV Shows section without a search keeps one card
// per show.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../sources/server_family.dart' show isFamilyItem;
import '../widgets/cards.dart';
import 'season_art.dart';
import 'search_model.dart';
import 'show_detail_screen.dart';

/// Shows of a result whose seasons are looked up: the best matches. A
/// common word finds dozens of shows, and their seasons would bury them.
const searchSeasonShows = 5;

/// A season of a show the search found.
@immutable
class SeasonHit {
  const SeasonHit({
    required this.show,
    required this.season,
    this.posterUrl,
    this.year,
    this.watched = false,
  });

  final LibraryItem show;
  final int season;
  final String? posterUrl;

  /// When it came out, if known.
  final int? year;

  /// Every episode in the library was watched.
  final bool watched;
}

/// [shows] with the seasons of the first [searchSeasonShows] after each:
/// [LibraryItem]s and [SeasonHit]s. Specials and shows with one season have
/// no cards of their own.
Future<List<Object>> withSeasons(
  Library library,
  List<LibraryItem> shows,
) async {
  final seasons = await Future.wait([
    for (final s in shows.take(searchSeasonShows)) _seasonsOf(library, s),
  ]);
  return [
    for (final (i, s) in shows.indexed) ...[
      s,
      if (i < seasons.length) ...seasons[i],
    ],
  ];
}

/// The results do not wait longer for their seasons.
const _patience = Duration(seconds: 2);

/// [Stream.first] without waiting for the stream to be taken down.
Future<T> _first<T>(Stream<T> stream) {
  final done = Completer<T>();
  late final StreamSubscription<T> sub;
  sub = stream.listen(
    (v) {
      if (!done.isCompleted) done.complete(v);
      unawaited(sub.cancel());
    },
    onError: (Object e, StackTrace s) {
      if (!done.isCompleted) done.completeError(e, s);
    },
    onDone: () {
      if (!done.isCompleted) done.completeError(StateError('no episodes'));
    },
  );
  return done.future;
}

Future<List<SeasonHit>> _seasonsOf(Library library, LibraryItem show) async {
  final lib = library;
  if (show.kind != ItemKind.show ||
      isFamilyItem(show) ||
      lib is! LibraryEpisodes) {
    return const [];
  }
  try {
    final episodes = await _first(
      (lib as LibraryEpisodes).showEpisodes(show.id),
    ).timeout(_patience);
    final numbers = [
      for (final s in episodes.seasons)
        if (s >= 1) s,
    ];
    // Another order counts its seasons differently, and the show's page
    // does not open on them.
    if (numbers.length < 2 || episodes.order != EpisodeOrder.tmdb) {
      return const [];
    }
    final details = lib is LibraryDetails
        ? await (lib as LibraryDetails).details(show.id).timeout(_patience)
        : ItemDetails.empty;
    final poster = await show.findPoster().timeout(
      _patience,
      onTimeout: () => null,
    );
    return [
      for (final n in numbers)
        SeasonHit(
          show: show,
          season: n,
          posterUrl: seasonArt(
            show: show,
            showPoster: poster,
            details: details,
            episodes: episodes,
            season: n,
            hideSpoilers: true,
          ).posterUrl,
          year: episodes
              .inSeason(n)
              .map((e) => e.item.year)
              .whereType<int>()
              .firstOrNull,
          watched: episodes.inSeason(n).every((e) => e.watched),
        ),
    ];
  } catch (e) {
    debugPrint('Seasons of a search result not read: $e');
    return const [];
  }
}

/// [source] with the seasons of the shows it finds.
SearchSource seasonsSearchSource(Library library, SearchSource source) =>
    SearchSource(
      sections: source.sections,
      delay: source.delay,
      active: source.active,
      search: (q, limit) async => [
        for (final h in await source.search(q, limit))
          h.section == SearchSection.shows
              ? SearchHits(
                  h.section,
                  await withSeasons(library, h.items.cast<LibraryItem>()),
                  more: h.more,
                )
              : h,
      ],
    );

/// The card of a season among the results.
class SeasonCard extends StatelessWidget {
  const SeasonCard({
    super.key,
    required this.hit,
    required this.width,
    this.onTap,
  });

  final SeasonHit hit;
  final double width;

  /// Opens it; default: [openSeason].
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final show = hit.show;
    final season = l.showSeason(hit.season);
    return PosterCard(
      item: LibraryItem(
        id: '${show.id}-s${hit.season}',
        kind: ItemKind.episode,
        title: '${show.title}, $season',
        posterUrl: hit.posterUrl,
        filePath: show.filePath,
      ),
      width: width,
      caption: hit.year == null ? show.title : '${hit.year} · ${show.title}',
      title: season,
      watched: hit.watched,
      reviewMark: false,
      preview: false,
      onTap: onTap ?? () => openSeason(context, hit),
    );
  }
}

/// The page of the show on [hit]'s season.
void openSeason(BuildContext context, SeasonHit hit) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            ShowDetailScreen(show: hit.show, initialSeason: hit.season),
      ),
    );

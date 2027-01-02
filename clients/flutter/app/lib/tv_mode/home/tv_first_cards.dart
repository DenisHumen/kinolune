// SPDX-License-Identifier: MPL-2.0
//
// What the first row of Home on a TV holds (DSN-065): what was started and,
// among it by the time of the last viewing, the next episodes of the shows
// whose last one was finished; one card a show. With nothing started it is
// what was added last.

import 'package:flutter/widgets.dart';

import '../../integration/library.dart';
import '../../l10n/l10n.dart';
import '../../screens/home_continue_vod.dart';
import '../../screens/home_feed.dart';
import '../../screens/home_live_shelf.dart';
import '../../screens/library_item_menu.dart';
import '../../screens/playback.dart';
import '../../screens/routes.dart';
import '../../screens/search_start.dart' show searchCardMenu;
import '../../screens/season_art.dart' show tvShowBackdrop;
import '../../screens/twitch/twitch_browse.dart' show openTwitchChannel;
import '../../screens/twitch/twitch_play.dart' show playTwitch;
import '../../services/app_services.dart';
import '../../twitch/twitch_service.dart' show TwitchPlayTarget;
import '../../widgets/format.dart';
import '../../widgets/local_pictures.dart' show posterOf;
import '../../widgets/rolling_count.dart' show formatCount;
import 'tv_first_row.dart';

/// Next episodes in the row, the freshest ones; what was started has places
/// of its own and is never left out for them.
const tvFirstNext = 6;
const tvFirstStarted = 12;

/// The entries of the row in their order: [ContinueEntry] or [UpNextEntry].
/// [all]: those the row has no place for too.
List<Object> tvFirstEntries(
  List<ContinueEntry> started,
  List<UpNextEntry> next, {
  bool all = false,
}) {
  final shows = {for (final e in started) ?e.show?.id};
  final films = {for (final e in started) ?e.item?.id};
  final fresh = [
    for (final e in next)
      if (!shows.contains(e.show.id) && !films.contains(e.episode.id)) e,
  ]..sort((a, b) => b.after.compareTo(a.after));
  final recent = [...started]
    ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  final entries = <(DateTime, Object)>[
    for (final e in all ? recent : recent.take(tvFirstStarted))
      (e.updatedAt, e),
    for (final e in all ? fresh : fresh.take(tvFirstNext)) (e.after, e),
  ];
  // Stable: two of one moment stay as they came.
  final order = [for (final (i, e) in entries.indexed) (e.$1, i, e.$2)]
    ..sort((a, b) {
      final byTime = b.$1.compareTo(a.$1);
      return byTime != 0 ? byTime : a.$2.compareTo(b.$2);
    });
  return [for (final e in order) e.$3];
}

/// The cards of [entries]; with none of them those of [recent].
List<TvFirstCard> tvFirstCards(
  BuildContext context,
  List<Object> entries,
  List<LibraryItem> recent,
) => entries.isEmpty
    ? [for (final i in recent) _added(context, i)]
    : [
        for (final e in entries)
          switch (e) {
            final UpNextEntry n => _next(context, n),
            final ContinueEntry c => _started(context, c),
            _ => throw ArgumentError.value(e),
          },
      ];

/// The last card of a row that could not take all [count] of them.
TvFirstCard tvAllStartedCard(
  BuildContext context,
  int count,
  VoidCallback open,
) => TvFirstCard(
  id: 'all-started',
  title: '',
  words: context.l10n.tvAllStarted(count),
  facts: (_) => '',
  seed: 'all-started', // l10n-ignore
  ring: false,
  onPlay: open,
);

/// Films and shows as they are, each opening its page.
List<TvFirstCard> tvTitleCards(BuildContext context, List<LibraryItem> items) =>
    [for (final i in items) _added(context, i)];

String _line(Iterable<String?> parts) =>
    [for (final p in parts) ?(p == null || p.isEmpty ? null : p)].join(' · ');

String? _span(AppLocalizations l, LibraryItem i) =>
    (i.durationMs ?? 0) > 0 ? formatSpan(l, i.durationMs!) : null;

/// What the wide card tells: of the [episode], if there is one. «Do not
/// reveal» keeps back the story of an episode that was not finished.
String? _about(BuildContext context, LibraryItem page, LibraryItem? episode) {
  if (episode == null) return page.overview;
  if (Services.read(context).hideSpoilers.value) return null;
  return episode.overview ?? page.overview;
}

TvFirstCard _started(BuildContext context, ContinueEntry e) {
  final l = context.l10n;
  final item = e.item;
  final page = e.show ?? item;
  if (item == null) {
    return TvFirstCard(
      id: e.id,
      title: e.title.isEmpty ? l.homeBadgeTwitchVod : e.title,
      facts: (now) =>
          _line([e.channelName, formatRemaining(l, now ?? e.progress)]),
      seed: e.id,
      wideUrl: e.imageUrl,
      posterUrl: e.imageUrl,
      art: (e.imageUrl ?? '').isEmpty ? ContinueVodArt(entry: e) : null,
      progress: e.progress,
      onPlay: () => playTwitch(
        context,
        TwitchPlayTarget.vod(
          e.id.replaceFirst('twitch:vod:', ''), // l10n-ignore
          title: e.title,
          startAt: Duration(milliseconds: e.progress.positionMs),
        ),
      ),
    );
  }
  final episode = item.kind == ItemKind.episode;
  return TvFirstCard(
    id: e.id,
    title: e.title,
    facts: (now) => _line([
      if (episode) episodeCode(l, item),
      if (episode) item.title,
      formatRemaining(l, now ?? e.progress),
    ]),
    seed: page!.id,
    film: page,
    wideUrl: tvShowBackdrop(page, e.imageUrl),
    posterUrl: posterOf(context, page),
    about: _about(context, page, episode ? item : null),
    progress: e.progress,
    onPlay: () =>
        playVideo(context, item, startPositionMs: e.progress.positionMs),
    onDetails: () => openItem(context, page),
    onMenu: (p) => showLibraryItemMenu(
      context,
      item,
      position: p,
      show: e.show,
      continueAt: e.updatedAt,
    ),
  );
}

TvFirstCard _next(BuildContext context, UpNextEntry e) {
  final l = context.l10n;
  final episode = e.episode.kind == ItemKind.episode;
  return TvFirstCard(
    id: 'next-${e.episode.id}',
    title: e.show.title,
    facts: (_) => _line([
      if (episode) episodeCode(l, e.episode) else e.episode.year?.toString(),
      // Its name may tell what happens.
      if (episode && !Services.read(context).hideSpoilers.value)
        e.episode.title,
      _span(l, e.episode),
    ]),
    seed: e.show.id,
    film: e.show,
    wideUrl: tvShowBackdrop(
      e.show,
      // Not the still of an episode nobody saw yet.
      episode && Services.read(context).hideSpoilers.value
          ? null
          : e.episode.backdropUrl,
    ),
    posterUrl: posterOf(context, e.show),
    about: _about(context, e.show, episode ? e.episode : null),
    onPlay: () => playVideo(context, e.episode),
    onDetails: () => openItem(context, e.show),
    onMenu: (p) => showLibraryItemMenu(
      context,
      e.episode,
      position: p,
      show: e.show,
      continueAt: e.after,
    ),
  );
}

TvFirstCard _added(BuildContext context, LibraryItem i) {
  final l = context.l10n;
  return TvFirstCard(
    id: i.id,
    title: i.title,
    facts: (_) => _line([i.year?.toString(), _span(l, i)]),
    seed: i.id,
    film: i,
    wideUrl: i.backdropUrl,
    posterUrl: posterOf(context, i),
    about: i.overview,
    ring: false,
    onPlay: () => openItem(context, i),
    onDetails: () => openItem(context, i),
    // BUG-747: it knows whether the title is watched.
    onMenu: (p) => searchCardMenu(context, i, p),
  );
}

/// Who is live, when nothing was started: «OK» opens the stream.
List<TvFirstCard> tvLiveCards(BuildContext context, HomeLiveController live) =>
    [
      for (final s in live.streams)
        TvFirstCard(
          id: 'live-${s.login}',
          title: s.displayName,
          facts: (_) => _line([
            s.gameName,
            context.l10n.twitchViewersCount(
              s.viewers,
              formatCount(
                Localizations.localeOf(context).toLanguageTag(),
                s.viewers,
              ),
            ),
          ]),
          seed: 'live-${s.login}',
          wideUrl: s.preview(1280, 720),
          art: LiveFrame(url: s.preview(640, 360), seed: 'live-${s.login}'),
          onPlay: () => playTwitch(context, TwitchPlayTarget.live(s.login)),
          onDetails: () => openTwitchChannel(context, live.channelOf(s.login)),
          onMenu: (_) => openTwitchChannel(context, live.channelOf(s.login)),
        ),
    ];

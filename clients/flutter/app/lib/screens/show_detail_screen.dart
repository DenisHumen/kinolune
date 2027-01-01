// SPDX-License-Identifier: MPL-2.0
//
// Show Detail (UI-010, 01 §2.2): the hero of the movie page (UI-009) with
// "Resume S2E5" (initial focus), season tabs with Specials last, 16:9
// episode cards with progress, the episode order (TMDB, absolute, AniDB:
// the DisplayPreference of 03 §4.2) and Hide Spoilers (01 §1.4: overviews
// and stills of episodes not started yet are blurred). Below: cast and
// crew, and the technical information of the episode the button plays.
//
// Libraries with the core ([LibraryEpisodes]) number the episodes and store
// the order per show; the v0 library gets TMDB and absolute order computed
// here ([orderEpisodes]), not stored, and its progress from "Continue
// watching".
//
// UI-049: an episode, the episodes before it, a season or the whole show
// are marked watched or not from the menus of episode_marks.dart (long
// press, right click, a held OK, the «⋯» of a card, a season tab) and from
// the page's round «Просмотрено» and «•••» (DSN-038).
//
// DSN-038: the buttons are one row (detail_actions.dart): «Смотреть» /
// «Продолжить», «Трейлер», round «В избранное», «Просмотрено» and «•••»
// with «С начала», «Серии» (episode order, «Скачать сезон»), «Медиатека»
// (season and show watched marks, «Исправить распознавание») and the red
// «Удалить сезон» / «Удалить» last.
//
// UI-055: the episodes of the season tab are one horizontal row
// (episode_row.dart); «Все серии» opens them as the grid (list on phones)
// of BUG-019 on a screen of their own ([SeasonEpisodesScreen]).
//
// UI-057: an ongoing show says when its next episode airs under the meta
// line («Серия 8 — чт, 4 дек.», anime with a countdown), and the row of its
// season ends with a card of that episode: no frame, the date, it does not
// open. Asked from the providers when the page opens; once the file of the
// episode is in the library the real episode takes the card's place.

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/services.dart' show KeyUpEvent, LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaWaiting;

import '../achievements/achievements_ui.dart';
import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../review/field_sources.dart';
import '../review/frame_search_notice.dart';
import '../review/review_inbox_screen.dart';
import '../offline/offline_downloads.dart' show OfflineState;
import '../offline/offline_ui.dart';
import '../platform/title_handoff.dart' show TitlePage;
import '../library/library_queries.dart' show combineLatest2;
import '../library/show_airing.dart';
import '../library/while_seen.dart';
import '../services/app_services.dart';
import '../sources/source_text.dart' show formatAgo;
import '../sync/live_progress.dart';
import '../theme/kinolune_theme.dart';
import '../trailers/trailer_banner.dart';
import '../trailers/trailer_controller.dart';
import '../tv_mode/home/tv_turn.dart';
import '../tv_mode/parts/tv_parts.dart' show tvPx;
import '../tv_mode/title/tv_raise.dart';
import '../tv_mode/title/tv_series.dart';
import '../widgets/card_preview.dart';
import '../widgets/cards.dart';
import '../widgets/expandable_text.dart';
import '../widgets/focusable.dart';
import '../widgets/format.dart';
import '../widgets/genre_names.dart';
import '../widgets/hero_scrim.dart';
import '../widgets/liquid_tabs.dart';
import '../widgets/local_pictures.dart';
import '../widgets/reach_art.dart';
import '../widgets/tv_focus.dart' show TvFocus;
import '../widgets/waiting.dart';
import '../widgets/watched_art.dart';
import 'detail_actions.dart';
import 'detail_layout.dart' show MatchBadge;
import 'detail_sections.dart';
import 'episode_marks.dart';
import 'episode_row.dart';
import 'search_start.dart' show personOpener;
import 'season_art.dart';
import 'fix_match_dialog.dart';
import 'followed_item.dart';
import 'library_lists_ui.dart';
import 'media_delete_ui.dart';
import 'playback.dart';
import 'titled_page.dart';

/// Key of the Resume/Play button (tests: initial focus).
const showPlayKey = ValueKey('show-play');

/// Key of the episode order button.
const showOrderKey = ValueKey('show-order');

/// Key of an episode card.
ValueKey<String> showEpisodeKey(String id) => ValueKey('show-episode-$id');

/// Key of the «Все серии» button (UI-055).
const showAllEpisodesKey = ValueKey('show-all-episodes');

/// Show → seasons → episodes.
class ShowDetailScreen extends StatelessWidget {
  const ShowDetailScreen({super.key, required this.show, this.initialSeason});

  final LibraryItem show;

  /// Season tab to open (TMDB number); else the season of the episode the
  /// button plays.
  final int? initialSeason;

  @override
  Widget build(BuildContext context) => FollowedItem(
    item: show,
    builder: (show, key) =>
        _ShowDetail(key: key, show: show, initialSeason: initialSeason),
  );
}

class _ShowDetail extends StatefulWidget {
  const _ShowDetail({super.key, required this.show, this.initialSeason});
  final LibraryItem show;
  final int? initialSeason;

  @override
  State<_ShowDetail> createState() => _ShowDetailState();
}

/// What the main button plays.
class _Target {
  const _Target(this.episode, {this.resume = false});
  final ShowEpisode episode;
  final bool resume;
}

class _ShowDetailState extends State<_ShowDetail> {
  Stream<ShowEpisodes>? _episodes;

  /// Order picked on this page (v0: kept here only).
  EpisodeOrder? _order;
  int? _season;
  bool _seasonFromRoute = false;
  ItemDetails _details = ItemDetails.empty;
  bool _detailsRead = false;

  /// Probe data and resume source of the target episode, by its id.
  String? _targetId;

  /// The episode [_targetTech] was read for.
  String? _techRead;
  TechInfo? _targetTech;
  String? _resumeDevice;

  LibraryItem get _show => widget.show;

  /// UI-036: the trailer banner and the «Трейлер» button.
  late final TrailerController _trailer = TrailerController(item: _show)
    ..addListener(_onTrailer);
  bool _trailerKnown = false;

  /// The selected season tab: ↑ from the episode row comes back to it.
  FocusNode get _seasonNode => _seasonNodeOf(_tab);

  /// A node a season: the remote opens a season by standing on its tab, and
  /// the focus must not leave the tab for it.
  final _seasonNodes = <int, FocusNode>{};
  FocusNode _seasonNodeOf(int season) => _seasonNodes.putIfAbsent(
    season,
    () => FocusNode(debugLabel: 'season-tab-$season'),
  );

  /// The season on the screen.
  int _tab = 1;

  /// «Все серии», between the season tabs and the row (BUG-206).
  final _allNode = FocusNode(debugLabel: 'all-episodes');

  /// The season picked last lies after (1) or before (-1) the one shown
  /// until then; 0 until a tab is picked.
  int _seasonStep = 0;

  /// The tabs stand on a line of their own over «Все серии».
  bool get _seasonsAbove {
    final tab = _seasonNode, all = _allNode;
    if (!(tab.context?.mounted ?? false) || !(all.context?.mounted ?? false)) {
      return false;
    }
    return tab.rect.bottom <= all.rect.top + 1;
  }

  /// TV: the page and the places it has (tv_series.dart).
  final _scroll = ScrollController();
  final _rowBox = GlobalKey();

  /// Where the episodes stand whole at the foot of the screen.
  double _turnAt = 0;

  /// TV: the episode the remote stands on, or stood on last.
  final _seen = ValueNotifier<String?>(null);

  /// TV: a season opens when the focus has stood on its tab.
  final _dwell = Debouncer(const Duration(milliseconds: 400));

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() => _turnAt = _episodesAt() ?? _turnAt);
  }

  double? _episodesAt() {
    final box = _rowBox.currentContext?.findRenderObject();
    if (box == null || !box.attached) return null;
    return math.max(
      0,
      RenderAbstractViewport.of(box).getOffsetToReveal(box, 1).offset +
          tvEpisodesFoot,
    );
  }

  TvSeriesLight get _light {
    final page = _scroll.hasClients ? _scroll.position : null;
    return page == null || !page.hasPixels || !page.hasContentDimensions
        ? const TvSeriesLight(at: 0, turn: 0, end: 0)
        : TvSeriesLight(
            at: page.pixels,
            turn: math.min(_turnAt, page.maxScrollExtent),
            end: page.maxScrollExtent,
          );
  }

  /// TV: [child] is a part of what comes up as a whole.
  Widget _inEpisodes(bool tv, Widget child) =>
      tv ? TvTurn(place: _episodesAt, child: child) : child;

  /// TV: a shelf below the episodes stands at the top of the screen.
  Widget _shelf(bool tv, Widget child) => tv ? TvTurn(child: child) : child;

  void _pickSeason(List<int> seasons, int s) {
    if (!mounted) return;
    setState(() {
      _seasonStep = s == _tab
          ? 0
          : seasons.indexOf(s) > seasons.indexOf(_tab)
          ? 1
          : -1;
      _season = s;
      _seasonFromRoute = false;
    });
  }

  /// «•••», where the menu of the order opens again.
  final _more = GlobalKey();

  /// UI-066: the season art the hero shows, and the one it waits for.
  DetailArt? _art;
  DetailArt? _artWanted;

  /// LIB-029: how «Удалить» is offered; a read-only source greys it out
  /// with the reason, like in the card menu (BUG-129).
  MediaDeleteOffer _deleteOffer = MediaDeleteOffer.none;

  /// DSN-038: the round «В избранное»; null until read (or no lists).
  bool? _favorite;

  /// UI-057: when the next episode airs; null without data.
  ShowAiring? _airing;

  /// The episodes the airing was last read for: a new file of the next
  /// episode replaces its card.
  ShowEpisodes? _airingEpisodes;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_episodes != null) return;
    _episodes = whileSeen(context, _watch);
    _season = widget.initialSeason;
    _seasonFromRoute = widget.initialSeason != null;
    unawaited(_loadDetails());
    unawaited(_loadDeleteOffer());
    unawaited(_loadFavorite());
    unawaited(_trailer.load(context));
    unawaited(_loadAiring(refresh: true));
  }

  /// UI-057: the stored value at once, then (on open) the providers' fresh
  /// one; offline the stored one comes back marked.
  Future<void> _loadAiring({bool refresh = false}) async {
    final library = Services.read(context).library;
    if (library is! LibraryAiring) return;
    final airing = library as LibraryAiring;
    try {
      final stored = await airing.showAiring(_show.id);
      if (mounted && stored != _airing) setState(() => _airing = stored);
      if (!refresh) return;
      final fresh = await airing.refreshAiring(_show.id);
      if (mounted && fresh != _airing) setState(() => _airing = fresh);
    } catch (e) {
      debugPrint('Airing of ${_show.id} not read: $e');
    }
  }

  /// The episodes changed (a new file, a watched mark): read the airing
  /// again, after this build.
  void _episodesChanged(ShowEpisodes eps) {
    if (identical(eps, _airingEpisodes)) return;
    final first = _airingEpisodes == null;
    _airingEpisodes = eps;
    if (first) return;
    unawaited(
      Future<void>.value().then((_) {
        if (mounted) return _loadAiring();
      }),
    );
  }

  void _onTrailer() {
    final known = _trailer.loaded && _trailer.trailer != null;
    if (known != _trailerKnown && mounted) {
      setState(() => _trailerKnown = known);
    }
  }

  @override
  void dispose() {
    _trailer.dispose();
    for (final n in _seasonNodes.values) {
      n.dispose();
    }
    _scroll.dispose();
    _seen.dispose();
    _dwell.dispose();
    _allNode.dispose();
    super.dispose();
  }

  Stream<ShowEpisodes> _watch() {
    final services = Services.read(context);
    // Settings → Shows → default episode order (UI-016) for a show whose
    // order was not picked on this page.
    if (_order == null &&
        services.defaultEpisodeOrder.value != EpisodeOrder.tmdb) {
      return () async* {
        final order = await services.initialEpisodeOrder(_show.id);
        yield* _watchIn(services, order);
      }();
    }
    return _watchIn(services, _order);
  }

  Stream<ShowEpisodes> _watchIn(AppServices services, EpisodeOrder? picked) {
    final library = services.library;
    if (library case final LibraryEpisodes l) {
      return l.showEpisodes(_show.id, order: picked);
    }
    // v0: progress of started episodes from "Continue watching".
    final order = picked ?? EpisodeOrder.tmdb;
    return combineLatest2(
      library.episodes(_show.id),
      library.continueWatching(),
      (List<LibraryItem> eps, List<(LibraryItem, Progress)> cw) =>
          orderEpisodes(
            eps,
            order: order,
            progress: {
              for (final (i, p) in cw)
                if (i.showId == _show.id) i.id: p,
            },
          ),
    );
  }

  Future<void> _loadDeleteOffer() async {
    final services = Services.read(context);
    if (services.profileControl.restricted) return;
    _deleteOffer = mediaDeleteGuess(services, _show);
    final offer = await mediaDeleteOffer(services.library, [_show]);
    if (mounted) setState(() => _deleteOffer = offer);
  }

  Future<void> _loadFavorite() async {
    final lists = libraryListsOf(context);
    if (lists == null) return;
    try {
      final on = await lists.isFavorite(_show.id);
      if (mounted) setState(() => _favorite = on);
    } catch (e) {
      debugPrint('Favorite of ${_show.id} not read: $e');
    }
  }

  Future<void> _toggleFavorite(LibraryLists lists) async {
    final on = !(_favorite ?? false);
    final ok = await runDetailAction(
      context,
      'Favorite of ${_show.id}', // l10n-ignore
      () => setFavorite(context, lists, _show, on),
    );
    if (ok && mounted) setState(() => _favorite = on);
  }

  /// LIB-029: the whole show, or the episodes of one season ([season]).
  /// The page closes when the show is gone.
  Future<void> _delete({List<LibraryItem>? season, String? title}) async {
    final deleted = await confirmDeleteMedia(
      context,
      _show,
      items: season,
      title: title,
    );
    if (!deleted || !mounted) return;
    final left = season == null
        ? null
        : await Services.read(context).library.item(_show.id);
    if (left == null && mounted) await Navigator.of(context).maybePop();
  }

  Future<void> _loadDetails() async {
    final library = Services.read(context).library;
    if (library case final LibraryDetails d) {
      try {
        final details = await d.details(_show.id);
        if (mounted) setState(() => _details = details);
      } catch (e) {
        debugPrint('Details of ${_show.id} not read: $e');
      }
    }
    if (mounted) setState(() => _detailsRead = true);
  }

  /// Probe data and the device of the saved position (SYNC-003) of the
  /// episode the button plays; read once per episode.
  void _loadTarget(_Target? t) {
    final id = t?.episode.item.id;
    if (id == null || id == _targetId) return;
    _targetId = id;
    final resume = t?.resume ?? false;
    final services = Services.read(context);
    unawaited(() async {
      // Never during the build that found the target.
      await Future<void>.value();
      TechInfo? tech;
      String? device;
      if (services.library case final LibraryDetails d) {
        try {
          tech = (await d.details(id)).tech;
        } catch (e) {
          debugPrint('Details of $id not read: $e');
        }
      }
      if (resume && services.sync.available) {
        try {
          final hint = await services.sync.resumeHint(id);
          if (hint != null && hint.remote) device = hint.deviceName;
        } catch (e) {
          debugPrint('Resume hint of $id not read: $e');
        }
      }
      if (!mounted || _targetId != id) return;
      setState(() {
        _targetTech = tech;
        _techRead = id;
        _resumeDevice = device;
      });
    }());
  }

  Future<void> _pickOrder(ShowEpisodes eps) async {
    final l = context.l10n;
    EpisodeOrder? picked;
    await showDetailMenu(
      context,
      label: l.showEpisodeOrder,
      anchor: detailBoxOf(_more.currentContext),
      sections: [
        DetailMenuSection(title: l.showEpisodeOrder, [
          for (final o in eps.available)
            DetailMenuEntry(
              key: ValueKey('show-order-${o.name}'),
              icon: o == eps.order ? Icons.check_rounded : null,
              selected: o == eps.order,
              label: orderLabel(l, o),
              onPick: () => picked = o,
            ),
        ]),
      ],
    );
    final order = picked;
    if (order == null || order == eps.order || !mounted) return;
    await _setOrder(order);
  }

  /// Switches the episode order (and stores it when the library can).
  Future<void> _setOrder(EpisodeOrder order) async {
    final services = Services.read(context);
    final library = services.library;
    if (library case final LibraryEpisodes l) {
      await l.setEpisodeOrder(_show.id, order);
    }
    await services.episodeOrderPicked(_show.id);
    if (!mounted) return;
    setState(() {
      _order = order;
      _season = null;
      _seasonFromRoute = false;
      _episodes = whileSeen(context, _watch);
    });
  }

  /// «Продолжить»: [showContinueTarget] (BUG-020: after a watched episode
  /// the next one, even if a stray small position was saved over it).
  static _Target? _target(ShowEpisodes eps) {
    final t = showContinueTarget(eps.episodes);
    return t == null ? null : _Target(t.episode, resume: t.resume);
  }

  /// UI-066: the art for the hero once [want] is ready. The first one
  /// shows at once; a later one only after its images are loaded, so the
  /// hero never shows a blank frame, and only the last wish counts
  /// (switching seasons quickly loads nothing in vain on screen).
  DetailArt? _heroArt(DetailArt? want) {
    if (want == null || _art == null) return _art = _artWanted = want;
    if (want != _artWanted) {
      _artWanted = want;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted || _artWanted != want) return;
        await precacheDetailArt(context, want);
        if (mounted && _artWanted == want && _art != want) {
          setState(() => _art = want);
        }
      });
    }
    return _art;
  }

  @override
  Widget build(BuildContext context) {
    return TitlePage(
      item: _show,
      child: StreamBuilder<ShowEpisodes>(
        stream: _episodes,
        builder: (context, snap) {
          final eps = snap.data ?? ShowEpisodes.empty;
          final target = _target(eps);
          if (snap.hasData) _loadTarget(target);
          if (snap.hasData) _episodesChanged(eps);
          return ValueListenableBuilder<bool>(
            valueListenable: Services.of(context).hideSpoilers,
            builder: (context, hide, _) => _page(
              context,
              eps,
              target,
              hide,
              waits:
                  !snap.hasData &&
                  !snap.hasError &&
                  snap.connectionState != ConnectionState.done,
            ),
          );
        },
      ),
    );
  }

  Widget _page(
    BuildContext context,
    ShowEpisodes eps,
    _Target? target,
    bool hideSpoilers, {
    required bool waits,
  }) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final theme = Theme.of(context);
    final show = _show;
    final details = _details;
    final seasons = eps.seasons;

    // The season tab: the route's (in TMDB numbers), else the target's.
    var season = _season;
    if (season != null && _seasonFromRoute && eps.order != EpisodeOrder.tmdb) {
      season = null;
    }
    if (season == null || !seasons.contains(season)) {
      season =
          target?.episode.item.season ?? (seasons.isEmpty ? 1 : seasons.first);
    }
    if (!seasons.contains(season) && seasons.isNotEmpty) season = seasons.first;
    final inSeason = eps.inSeason(season);
    final tab = _tab = season;
    if (d.isTv && seasons.length > 1) {
      // From the buttons the remote comes to the season on the screen.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) TvFocus.beginRowAt(_seasonNode);
      });
    }
    // UI-066: the selected season's poster and backdrop (one season: the
    // show's own, there is nothing to switch between).
    // On a TV the first screen is about the show, whatever the season: what
    // Home showed stays, and the stills come with the episodes.
    final tvBackdrop = d.isTv && target != null
        ? tvShowBackdrop(
            show,
            hideSpoilers && target.episode.unseen
                ? null
                : target.episode.item.backdropUrl,
          )
        : null;
    final heroArt = _heroArt(
      tvBackdrop != null
          ? DetailArt(
              posterUrl: posterOf(context, show),
              backdropUrl: tvBackdrop,
            )
          : seasons.length > 1
          ? seasonArt(
              show: show,
              showPoster: posterOf(context, show),
              details: details,
              episodes: eps,
              season: season,
              hideSpoilers: hideSpoilers,
            )
          : null,
    );

    final regularSeasons = seasons.where((s) => s >= 1).length;
    final runtime = eps.runtime;
    final compact = d.isCompact(context);
    final meta = [
      if (show.year != null) '${show.year}',
      if (regularSeasons > 0 && eps.order != EpisodeOrder.absolute)
        l.showSeasonCount(regularSeasons),
      // DSN-046: the season's own line below counts its episodes.
      if (eps.episodes.isNotEmpty && !compact)
        l.showEpisodeCount(eps.episodes.length),
      // UI-056: «всего 21 ч 40 мин · осталось 12 ч 5 мин»; on a phone a
      // single season says it in its own line.
      if (!compact || seasons.length > 1) formatShowRuntime(l, runtime.show),
      if (details.genres.isNotEmpty)
        details.genres
            .take(compact ? 2 : 3)
            .map((g) => genreName(l, g))
            .join(', '),
    ].where((s) => s.isNotEmpty).toList();
    // UI-056: «10 серий · 7 ч 10 мин · осталось 2 ч 30 мин» of the tab.
    final seasonLine = formatSeasonRuntime(l, runtime.season(season));
    final badges = techBadges(_targetTech, null);
    // UI-057: «Серия 8 — чт, 4 дек.» / «Сериал завершён».
    final airing = _airing;
    final now = Services.read(context).clock();
    final airingText = airing == null
        ? null
        : airingLine(
            l,
            Localizations.localeOf(context).toLanguageTag(),
            airing,
            now,
          );
    final upcoming = _upcomingIn(eps, season, airing);
    // UI-049: watched marks need a library that can clear them.
    final canMark = canMarkEpisodes(context);

    final t = target;
    final tp = t?.episode.progress;
    final lists = libraryListsOf(context);
    final allWatched =
        eps.episodes.isNotEmpty && eps.episodes.every((e) => e.watched);
    final seasonItems = [for (final e in inSeason) e.item];
    final allItems = [for (final e in eps.episodes) e.item];
    DetailMenuEntry mark(EpisodeMarkAction a, List<LibraryItem> items) =>
        DetailMenuEntry(
          key: ValueKey('mark-menu-${a.name}'),
          icon: markActionIcon(a),
          label: markActionLabel(l, a),
          onPick: () => setEpisodesWatched(
            context,
            items,
            watched:
                a == EpisodeMarkAction.seasonWatched ||
                a == EpisodeMarkAction.showWatched,
          ),
        );
    // DSN-038: the «•••» menu, read when it opens.
    List<DetailMenuSection> menu() {
      final offline = Services.read(context).offline;
      final network = [
        for (final i in seasonItems)
          if (offlineCapable(i)) i.id,
      ];
      return [
        DetailMenuSection(title: l.detailMenuSectionWatch, [
          if (t != null && t.resume)
            DetailMenuEntry(
              key: const ValueKey('show-start-over'),
              icon: Icons.replay,
              label: l.detailFromBeginning,
              onPick: () => playVideo(context, t.episode.item, fromStart: true),
            ),
          ?trailerLanguageEntry(
            context,
            _trailer,
            anchor: () => detailBoxOf(_more.currentContext),
          ),
        ]),
        DetailMenuSection(title: l.detailMenuSectionEpisodes, [
          // Beside the seasons there is no room for it on a TV.
          if (d.isTv && inSeason.isNotEmpty)
            DetailMenuEntry(
              key: showAllEpisodesKey,
              icon: Icons.grid_view_rounded,
              label: l.showEpisodesAll,
              note: seasonLine,
              onPick: () => _openAll(eps, tab),
            ),
          if (eps.available.length > 1)
            DetailMenuEntry(
              key: showOrderKey,
              icon: Icons.format_list_numbered,
              label: l.showEpisodeOrder,
              note: orderLabel(l, eps.order),
              onPick: () => _pickOrder(eps),
            ),
          // NET-019: the episodes of the season tab on the device.
          if (offline != null && network.isNotEmpty)
            () {
              final done = network.every(
                (id) => offline.stateOf(id)?.state == OfflineState.done,
              );
              final busy = network.any(
                (id) => offline.stateOf(id)?.state.isActive ?? false,
              );
              // BUG-486: all of it is on its way: the entry says how.
              final underWay = offlineUnderWay(offline, network);
              return DetailMenuEntry(
                key: const ValueKey('show-season-download'),
                icon: done
                    ? Icons.download_done_rounded
                    : (busy
                          ? Icons.downloading_rounded
                          : Icons.download_outlined),
                label: done ? l.offlineDownloaded : l.offlineDownloadSeason,
                note: underWay == null
                    ? null
                    : offlineStateText(
                        l,
                        Localizations.localeOf(context),
                        underWay,
                        offline.settings,
                      ),
                enabled: !done && underWay == null,
                onPick: () => runOfflineDownloads(context, network),
              );
            }(),
        ]),
        DetailMenuSection(title: l.detailMenuSectionLibrary, [
          // BUG-624: not for a kid, as in the menu of a card.
          if (!Services.read(context).profileControl.restricted)
            DetailMenuEntry(
              key: detailFixMatchKey,
              icon: Icons.manage_search,
              label: l.commonFixMatch,
              onPick: () => showFixMatchDialog(context, show),
            ),
          // UI-049: the season of the tab or the whole show watched or not.
          if (canMark) ...[
            // The only season is the show: one entry for both.
            if (seasons.length > 1 && inSeason.any((e) => !e.watched))
              mark(EpisodeMarkAction.seasonWatched, seasonItems),
            if (seasons.length > 1 && inSeason.any((e) => !e.unseen))
              mark(EpisodeMarkAction.seasonUnwatched, seasonItems),
            if (eps.episodes.any((e) => !e.watched))
              mark(EpisodeMarkAction.showWatched, allItems),
            if (eps.episodes.any((e) => !e.unseen))
              mark(EpisodeMarkAction.showUnwatched, allItems),
          ],
        ]),
        // LIB-029: a season (when there are several) and the whole show.
        DetailMenuSection([
          ...tvRaiseEntries(
            context,
            show.id,
            backdropUrl: (heroArt ?? DetailArt.of(context, show)).backdropUrl,
          ),
          if (seasons.length > 1 && inSeason.isNotEmpty)
            ?deleteMenuEntry(
              l,
              _deleteOffer,
              key: showSeasonDeleteKey,
              icon: Icons.delete_outline_rounded,
              label: l.libraryDeleteSeason,
              onPick: () => _delete(
                season: seasonItems,
                title: '${show.title} · ${_seasonLabel(l, eps.order, tab)}',
              ),
            ),
          ?deleteMenuEntry(
            l,
            _deleteOffer,
            key: detailDeleteKey,
            icon: Icons.delete_forever_outlined,
            label: l.libraryDeleteAction,
            onPick: _delete,
          ),
        ]),
      ];
    }

    final play = t == null
        ? (waits
              ? PaWaiting(
                  child: WaitingButton(
                    width: d.isCompact(context) ? double.infinity : 230,
                  ),
                )
              : null)
        : KButton(
            key: showPlayKey,
            autofocus: !d.isPhone,
            primary: true,
            lens: true,
            progress: t.resume ? tp?.fraction : null,
            expand: d.isCompact(context),
            icon: Icons.play_arrow_rounded,
            label: t.resume
                ? l.showResumeEpisode(_code(l, eps.order, t.episode.item))
                : l.showPlayEpisode(_code(l, eps.order, t.episode.item)),
            // Where it stopped and what is left, as the buttons of a film
            // and of Home say it.
            detail: t.resume && tp != null
                ? [
                    formatTimecode(tp.positionMs),
                    formatRemaining(l, tp),
                  ].join(' · ')
                : null,
            onPressed: () => playVideo(
              context,
              t.episode.item,
              startPositionMs: t.resume ? resumePositionMs(tp) : 0,
            ),
            // NET-013: a server item can be transcoded on the server.
            onLongPress: () => playWithServerTranscode(
              context,
              t.episode.item,
              startPositionMs: t.resume ? resumePositionMs(tp) : 0,
            ),
          );
    final round = <Widget>[
      // Keeps its place while it is read (BUG-129).
      if (lists != null)
        DetailRoundButton(
          key: detailFavoriteKey,
          icon: Icons.favorite_border_rounded,
          selectedIcon: Icons.favorite_rounded,
          selected: _favorite ?? false,
          label: (_favorite ?? false) ? l.detailFavoriteOn : l.detailFavorite,
          onPressed: _favorite == null ? null : () => _toggleFavorite(lists),
        ),
      // UI-049: the whole show watched or not, with «Отменить».
      if (canMark && eps.episodes.isNotEmpty)
        DetailRoundButton(
          key: detailWatchedKey,
          icon: Icons.check_circle_outline_rounded,
          selectedIcon: Icons.check_circle_rounded,
          selected: allWatched,
          label: allWatched ? l.showMarkShowUnwatched : l.showMarkShowWatched,
          onPressed: () =>
              setEpisodesWatched(context, allItems, watched: !allWatched),
        ),
      KeyedSubtree(
        key: _more,
        child: DetailMoreButton(title: show.title, sections: menu),
      ),
    ];

    // The button says where it goes on from; the line only what it does not:
    // that the place comes from another device (DSN-054).
    final resumeLine =
        tp == null || !(t?.resume ?? false) || _resumeDevice == null
        ? null
        : l.detailResumeSourceDevice(
            formatTimecode(tp.positionMs),
            _resumeDevice!,
            formatAgo(l, tp.updatedAt, now: Services.read(context).clock()),
          );

    // On a TV a show that was started tells of the episode it goes on with.
    final nextId = _nextId(eps);
    final story = t?.episode.item.overview ?? '';
    final about =
        d.isTv &&
            t != null &&
            nextId != null &&
            story.isNotEmpty &&
            !(hideSpoilers && t.episode.unseen)
        ? '${tvEpisodeName(t.episode.item)}. $story'
        : show.overview;

    final info = ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: d.isCompact(context) ? double.infinity : detailColumnWidth(d),
      ),
      child: Column(
        crossAxisAlignment: d.isCompact(context)
            ? CrossAxisAlignment.center
            : CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          DetailTitle(item: show, logoUrl: details.logoUrl),
          SizedBox(height: d.isTv ? 10 : 12),
          // DSN-030: year, seasons, episodes, runtime, genres as chips.
          DetailFacts(
            factsKey: const ValueKey('show-meta'),
            facts: meta,
            badges: badges,
            ratings: details.ratings,
            waits:
                waits ||
                !_detailsRead ||
                (target != null && _techRead != target.episode.item.id),
          ),
          // META-042: how a title nothing else knew was recognised.
          if (details.recognizedByFrames) ...[
            const SizedBox(height: 10),
            const RecognizedByFramesLine(),
          ],
          if (airingText != null) ...[
            const SizedBox(height: 10),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  airing!.status == AiringStatus.ended
                      ? Icons.check_circle_outline
                      : Icons.event_outlined,
                  size: d.type.caption + 3,
                  color: textOnHero,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    airingText,
                    key: showAiringKey,
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontSize: d.type.caption + 1,
                      color: textOnHero,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ],
          // On a TV the first episodes stand whole on the first screen.
          SizedBox(height: d.isTv ? 11 : (d.isCompact(context) ? 14 : 20)),
          // UI-085: the server with the episode that plays next is off.
          if (t != null)
            ReachNotice(id: t.episode.item.id, path: t.episode.item.filePath),
          // UI-036: «вверх» from the top row opens the trailer (TV).
          TrailerUpKey(
            trailer: _trailer,
            enabled: d.isTv,
            child: FocusTraversalGroup(
              child: DetailActionRow(
                primary: play,
                secondary: [?trailerButton(context, _trailer)],
                round: round,
              ),
            ),
          ),
          if (resumeLine != null) ...[
            const SizedBox(height: 10),
            Text(
              resumeLine,
              key: const ValueKey('show-resume-source'),
              textAlign: d.isCompact(context) ? TextAlign.center : null,
              style: theme.textTheme.labelSmall?.copyWith(
                color: KColors.textSecondary,
              ),
            ),
          ],
          MatchBadge(confidence: show.matchConfidence),
          // META-034: fix an unsure recognition right here.
          ReviewStrip(itemId: show.id),
          if (about != null) ...[
            SizedBox(height: d.isTv || d.isCompact(context) ? 14 : 18),
            SizedBox(
              width: d.isCompact(context) ? double.infinity : null,
              child: ExpandableText(
                about,
                maxLines: d.isTv && about != show.overview
                    ? 2
                    : d.isTv || d.isCompact(context)
                    ? 3
                    : (d.isPhone ? 6 : 4),
                style: theme.textTheme.bodyLarge?.copyWith(color: textOnHero),
              ),
            ),
          ],
          // META-043: free texts and pictures name their author.
          SourceCredits(sources: details.fieldSources),
        ],
      ),
    );

    final cast = details.credits;
    final techItem = t?.episode.item;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: DetailPageBody(
        child: _stage(
          tv: d.isTv,
          episodes: inSeason,
          start: nextId,
          hideSpoilers: hideSpoilers,
          child: CustomScrollView(
            controller: d.isTv ? _scroll : null,
            // BUG-019: a screen of episodes ahead is built before it scrolls
            // in, so a wheel flick or the D-pad never meets an empty row.
            scrollCacheExtent: const ScrollCacheExtent.viewport(1),
            // The episodes lie on the lower part of the picture.
            paintOrder: SliverPaintOrder.lastIsTop,
            slivers: [
              SliverToBoxAdapter(
                child: _hero(
                  d.isTv,
                  DetailHero(
                    item: show,
                    trailer: _trailer,
                    art: heroArt,
                    strip: inSeason.isNotEmpty || waits,
                    child: info,
                  ),
                ),
              ),
              // UI-072, DSN-053: one season has nothing to switch: no tab, the
              // line names it. UI-056: «10 серий · 7 ч 10 мин · осталось 2 ч
              // 30 мин»; UI-055: «Все серии» opens the season as a grid.
              // DSN-054: one line, the seasons at its start, the rest at its
              // end; on a phone and with many seasons two.
              if ((inSeason.isNotEmpty && !d.isTv) || seasons.length > 1)
                SliverToBoxAdapter(
                  child: _inEpisodes(
                    d.isTv,
                    Padding(
                      padding: EdgeInsets.only(
                        left: d.pageInsets.left,
                        right: d.pageInsets.right,
                        top: d.isTv ? 10 : 16,
                      ),
                      child: () {
                        final tabs = seasons.length < 2
                            ? null
                            : _ArrowKeys(
                                onRight: () => _focus(_allNode),
                                // DSN-030: the seasons as tabs on one glass
                                // capsule.
                                child: SeasonTabs(
                                  scroll: compact || d.isTv,
                                  children: [
                                    for (final s in seasons)
                                      LiquidTab(
                                        key: ValueKey('show-season-$s'),
                                        focusNode: _seasonNodeOf(s),
                                        label: _seasonLabel(l, eps.order, s),
                                        selected: s == season,
                                        onTap: () {
                                          // A mouse on a TV: the focus
                                          // left in the row that goes
                                          // away would open its season
                                          // again.
                                          if (d.isTv) {
                                            _seasonNodeOf(s).requestFocus();
                                          }
                                          _pickSeason(seasons, s);
                                        },
                                        onFocusChange: !d.isTv
                                            ? null
                                            : (on) {
                                                if (on) {
                                                  _dwell(
                                                    () =>
                                                        _pickSeason(seasons, s),
                                                  );
                                                } else {
                                                  _dwell.cancel();
                                                }
                                              },
                                        onMenu: canMark
                                            ? (p) => showSeasonMarkMenu(
                                                context,
                                                eps.inSeason(s),
                                                position: p,
                                              )
                                            : null,
                                      ),
                                  ],
                                ),
                              );
                        final line = Text(
                          seasons.length == 1 &&
                                  !compact &&
                                  // «Все серии · 24 серии» says it twice.
                                  eps.order != EpisodeOrder.absolute
                              ? '${_seasonLabel(l, eps.order, seasons.first)}'
                                    ' · $seasonLine'
                              : seasonLine,
                          key: const ValueKey('show-runtime-season'),
                          style: theme.textTheme.labelMedium?.copyWith(
                            fontSize: d.type.caption + 1,
                            // Over the foot of the picture.
                            color: textOnHero,
                          ),
                        );
                        final all = _ArrowKeys(
                          onLeft: () => _focus(_seasonNode),
                          onUp: () => _seasonsAbove && _focus(_seasonNode),
                          child: compact
                              ? TextButton(
                                  key: showAllEpisodesKey,
                                  focusNode: _allNode,
                                  onPressed: () => _openAll(eps, tab),
                                  child: Text(l.showEpisodesAll),
                                )
                              : KButton(
                                  key: showAllEpisodesKey,
                                  focusNode: _allNode,
                                  icon: Icons.grid_view_rounded,
                                  label: l.showEpisodesAll,
                                  onPressed: () => _openAll(eps, tab),
                                ),
                        );
                        if (inSeason.isEmpty || d.isTv) return tabs!;
                        if (tabs == null || compact) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (tabs != null) ...[
                                tabs,
                                const SizedBox(height: 8),
                              ],
                              Row(
                                children: [
                                  Expanded(child: line),
                                  const SizedBox(width: 12),
                                  all,
                                ],
                              ),
                            ],
                          );
                        }
                        return Wrap(
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 24,
                          runSpacing: 10,
                          children: [
                            tabs,
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(child: line),
                                const SizedBox(width: 16),
                                all,
                              ],
                            ),
                          ],
                        );
                      }(),
                    ),
                  ),
                ),
              if (waits)
                const SliverToBoxAdapter(
                  child: _EpisodesWaiting(key: ValueKey('show-waiting')),
                ),
              // UI-055: one lazy row of the season's episodes (BUG-019: a
              // thousand of them as fast as ten).
              if (inSeason.isNotEmpty)
                SliverToBoxAdapter(
                  child: _inEpisodes(
                    d.isTv,
                    Padding(
                      key: _rowBox,
                      padding: EdgeInsets.only(top: d.isTv ? 10 : 6),
                      child: _FromSide(
                        // A new row per order and season: it opens on «Далее»
                        // and comes in from the side the season lies on.
                        key: ValueKey('episodes-${eps.order.name}-$season'),
                        step: _seasonStep,
                        child: _SeasonRow(
                          episodes: inSeason,
                          order: eps.order,
                          hideSpoilers: hideSpoilers,
                          nextId: nextId,
                          all: eps.episodes,
                          canMark: canMark,
                          onUp: _upFromRow,
                          upcoming: upcoming,
                          onFocus: (id) => _seen.value = id,
                        ),
                      ),
                    ),
                  ),
                ),
              // SUB-023: only where this title has achievements.
              SliverToBoxAdapter(
                child: _shelf(
                  d.isTv,
                  ItemAchievements(
                    itemId: _show.id,
                    section: (title, strip) =>
                        DetailSection(title: title, child: strip),
                  ),
                ),
              ),
              if (!_detailsRead && show.overview != null)
                const SliverToBoxAdapter(child: CreditsWaiting())
              else if (cast.isNotEmpty)
                SliverToBoxAdapter(
                  child: _shelf(
                    d.isTv,
                    DetailSection(
                      title: l.detailCastCrew,
                      child: CreditsRow(
                        credits: cast,
                        onPerson: personOpener(context),
                      ),
                    ),
                  ),
                ),
              // BUG-335: openings, bonus videos, files without a number.
              if (details.extras.isNotEmpty)
                SliverToBoxAdapter(
                  child: _shelf(
                    d.isTv,
                    DetailSection(
                      title: l.detailExtras,
                      child: ExtrasRow(item: show, extras: details.extras),
                    ),
                  ),
                ),
              if (techItem != null && (_targetTech != null || _probes))
                SliverToBoxAdapter(
                  child: DetailSection(
                    title: l.detailTechInfo,
                    child: TechInfoSection(
                      folded: true,
                      item: techItem,
                      tech: _targetTech,
                      notProbedHint: _probes && _targetTech == null,
                    ),
                  ),
                ),
              SliverToBoxAdapter(
                child: SizedBox(height: d.bottomOf(context) + 24),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// TV: the picture of the show leaves before the episodes stand in their
  /// place, and the still of one comes behind them.
  Widget _hero(bool tv, Widget hero) => !tv
      ? hero
      : AnimatedBuilder(
          animation: _scroll,
          builder: (context, child) =>
              Opacity(opacity: _light.show, child: child),
          child: hero,
        );

  Widget _stage({
    required bool tv,
    required List<ShowEpisode> episodes,
    required String? start,
    required bool hideSpoilers,
    required Widget child,
  }) => !tv
      ? child
      : Stack(
          fit: StackFit.expand,
          children: [
            AnimatedBuilder(
              animation: _scroll,
              builder: (context, child) => Opacity(
                key: const ValueKey('tv-series-stage'),
                opacity: _light.still,
                child: child,
              ),
              child: episodes.isEmpty
                  ? const SizedBox.expand()
                  : TvEpisodeStages(
                      show: _show,
                      episodes: episodes,
                      start: start,
                      at: _seen,
                      hidden: (e) => hideSpoilers && e.unseen,
                      foot: tvPx(486),
                    ),
            ),
            child,
          ],
        );

  /// ↑ from the episodes or their range chips (BUG-206): «Все серии» over
  /// the right half of the row, the season tabs over the left one.
  bool _upFromRow() {
    final from = FocusManager.instance.primaryFocus;
    final right =
        from != null &&
        from.rect.center.dx > MediaQuery.sizeOf(context).width / 2;
    return right
        ? _focus(_allNode) || _focus(_seasonNode)
        : _focus(_seasonNode) || _focus(_allNode);
  }

  /// Focuses [node] and scrolls to it; false when it is not on the page.
  bool _focus(FocusNode node) {
    if (!(node.context?.mounted ?? false)) return false;
    FocusTraversalPolicy.defaultTraversalRequestFocusCallback(
      node,
      alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
    );
    return true;
  }

  /// «Все серии» (UI-055): the season of the tab as the grid of BUG-019.
  void _openAll(ShowEpisodes eps, int season) {
    final services = Services.read(context);
    final order = eps.order;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SeasonEpisodesScreen(
          // A phone has room for one of the two; the show is a step back.
          title: KDensity.of(context).isCompact(context)
              ? _seasonLabel(context.l10n, order, season)
              : context.l10n.showEpisodesAllTitle(
                  _show.title,
                  _seasonLabel(context.l10n, order, season),
                ),
          season: season,
          initial: eps,
          watch: () => _watchIn(services, order),
        ),
      ),
    );
  }

  /// The library knows details (not v0).
  bool get _probes => Services.read(context).library is LibraryDetails;
}

/// Arrows that leave a group of controls in a direction where it has nothing
/// more (BUG-206): between controls that are not above or beside each other,
/// so the geometric traversal misses them. A callback returns false to leave
/// the key to the traversal.
class _ArrowKeys extends StatelessWidget {
  const _ArrowKeys({this.onLeft, this.onRight, this.onUp, required this.child});

  final bool Function()? onLeft;
  final bool Function()? onRight;
  final bool Function()? onUp;
  final Widget child;

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (node, e) {
      if (e is KeyUpEvent) return KeyEventResult.ignored;
      final focused = FocusManager.instance.primaryFocus;
      if (focused == null) return KeyEventResult.ignored;
      final r = focused.rect;
      bool line(Rect o) => o.top < r.center.dy && o.bottom > r.center.dy;
      final (go, bool Function(Rect) further) = switch (e.logicalKey) {
        LogicalKeyboardKey.arrowLeft => (
          onLeft,
          (o) => line(o) && o.center.dx < r.left,
        ),
        LogicalKeyboardKey.arrowRight => (
          onRight,
          (o) => line(o) && o.center.dx > r.right,
        ),
        LogicalKeyboardKey.arrowUp => (onUp, (o) => o.center.dy < r.top),
        _ => (null, (_) => false),
      };
      if (go == null ||
          node.traversalDescendants.any((n) => further(n.rect)) ||
          !go()) {
        return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    },
    child: child,
  );
}

/// The episode to watch next (UI-037: outline and «Далее»): what the
/// button plays (a started one too), once the show was started.
String? _nextId(ShowEpisodes eps) {
  final t = showContinueTarget(eps.episodes);
  if (t == null || t.episode.watched) return null;
  if (!eps.episodes.any((e) => e.progress != null)) return null;
  return t.episode.item.id;
}

/// UI-057: the episode still to come, when it belongs at the end of the
/// row of [season]: its own season (TMDB order), else — a new season not
/// in the library yet, or anime numbered in one run — the last regular
/// season. Null without a known date.
(ShowAiring, NextAiring)? _upcomingIn(
  ShowEpisodes eps,
  int season,
  ShowAiring? airing,
) {
  final next = airing?.next;
  if (airing == null || next == null || next.day == null) return null;
  if (season == 0) return null;
  final regular = eps.seasons.where((s) => s >= 1).toList();
  final last = regular.isEmpty ? 1 : regular.reduce(math.max);
  final want = next.season;
  final int target;
  if (eps.order == EpisodeOrder.tmdb &&
      want != null &&
      regular.contains(want)) {
    target = want;
  } else {
    target = last;
  }
  return target == season ? (airing, next) : null;
}

/// Name of an episode order.
String orderLabel(AppLocalizations l, EpisodeOrder o) => switch (o) {
  EpisodeOrder.tmdb => l.showOrderTmdb,
  EpisodeOrder.absolute => l.showOrderAbsolute,
  EpisodeOrder.anidb => l.showOrderAnidb,
};

String _seasonLabel(AppLocalizations l, EpisodeOrder order, int s) {
  if (s == 0) return l.showSpecials;
  if (order == EpisodeOrder.absolute) return l.showAllEpisodes;
  return l.showSeason(s);
}

/// `S2 · E5`; in absolute order `E14` (specials keep the season code).
String _code(AppLocalizations l, EpisodeOrder order, LibraryItem e) =>
    order == EpisodeOrder.absolute && (e.season ?? 1) >= 1
    ? l.showEpisodeNumber(e.episode ?? 0)
    : episodeCode(l, e);

/// Comes in a little from the side of [step] when it is first built (Reduce
/// Motion: at once); 0 stands still.
class _FromSide extends StatelessWidget {
  const _FromSide({super.key, required this.step, required this.child});

  final int step;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final still = step == 0 || MediaQuery.disableAnimationsOf(context);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: still ? 1 : 0, end: 1),
      duration: const Duration(milliseconds: 340),
      curve: Curves.easeOutCubic,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(64 * step * (1 - t), 0),
          child: child,
        ),
      ),
      child: child,
    );
  }
}

/// The episodes of the season tab as one row (UI-055): it opens on «Далее»
/// (UI-037); a long season gets range chips by episode number.
class _SeasonRow extends StatelessWidget {
  const _SeasonRow({
    required this.episodes,
    required this.order,
    required this.hideSpoilers,
    this.nextId,
    this.all = const [],
    this.canMark = false,
    this.onUp,
    this.upcoming,
    this.onFocus,
  });

  /// TV: the remote came to an episode.
  final ValueChanged<String>? onFocus;

  final List<ShowEpisode> episodes;
  final EpisodeOrder order;
  final bool hideSpoilers;
  final String? nextId;
  final List<ShowEpisode> all;
  final bool canMark;
  final bool Function()? onUp;

  /// UI-057: the card of the episode still to come, after the last one.
  final (ShowAiring, NextAiring)? upcoming;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final up = upcoming;
    // UI-072: no empty band under episodes without an overview.
    final (width, height) = _episodeCardSize(
      context,
      overview:
          up != null ||
          episodes.any((e) => e.item.overview?.isNotEmpty ?? false),
    );
    final next = nextId == null
        ? -1
        : episodes.indexWhere((e) => e.item.id == nextId);
    int number(int i) => i < episodes.length
        ? episodes[i].item.episode ?? i + 1
        : up?.$2.episode ?? i + 1;
    return EpisodeRow(
      count: episodes.length + (up == null ? 0 : 1),
      cardWidth: width,
      cardHeight: height,
      startIndex: next < 0 ? null : next,
      onUp: onUp,
      rangeLabel: (first, last) => (
        l.showEpisodeRange(number(first), number(last)),
        l.showEpisodeRangeLabel(number(first), number(last)),
      ),
      itemBuilder: (context, i, node) {
        if (up != null && i == episodes.length) {
          final (airing, next) = up;
          return UpcomingEpisodeCard(
            focusNode: node,
            airing: airing,
            next: next,
            code: next.season != null && order != EpisodeOrder.absolute
                ? l.showEpisodeCode(next.season!, next.episode)
                : l.showEpisodeNumber(next.episode),
            width: width,
          );
        }
        final e = episodes[i];
        return _EpisodeCard(
          key: showEpisodeKey(e.item.id),
          focusNode: node,
          episode: e,
          order: order,
          hideSpoilers: hideSpoilers,
          next: e.item.id == nextId,
          width: width,
          onTvFocus: d.isTv ? () => onFocus?.call(e.item.id) : null,
          onTap: () => playVideo(
            context,
            e.item,
            startPositionMs: resumePositionMs(e.progress),
          ),
          onMenu: canMark
              ? (p) => showEpisodeMarkMenu(context, e, all, position: p)
              : null,
        );
      },
    );
  }
}

/// A card of [_SeasonRow]: the still and three lines of text (code, title,
/// two of [overview]).
(double, double) _episodeCardSize(
  BuildContext context, {
  bool overview = true,
}) {
  final d = KDensity.of(context);
  final text = MediaQuery.textScalerOf(context).scale(1);
  if (d.isTv) return (tvEpisodeWidth, tvEpisodeHeight(text));
  final width = d.isPhone
      ? math.min(300.0, MediaQuery.sizeOf(context).width * .72)
      : 300.0;
  final words = !d.isCompact(context) || overview ? 112 : 68;
  return (width, width * 9 / 16 + words * text);
}

/// The line of the season and its episodes while they are read.
class _EpisodesWaiting extends StatelessWidget {
  const _EpisodesWaiting({super.key});

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final (width, height) = _episodeCardSize(context);
    final all = context.l10n.showEpisodesAll;
    return PaWaiting(
      label: context.l10n.libraryWaiting,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // One season: on a TV there is no line over its episodes.
          if (!d.isTv)
            Padding(
              padding: d.pageSides.copyWith(top: 16),
              child: Row(
                children: [
                  Expanded(
                    child: WaitingLine(
                      width: 190,
                      style: Theme.of(context).textTheme.labelMedium,
                    ),
                  ),
                  WaitingRoom(
                    child: d.isCompact(context)
                        ? TextButton(onPressed: null, child: Text(all))
                        : KButton(icon: Icons.grid_view_rounded, label: all),
                  ),
                ],
              ),
            ),
          SizedBox(height: d.isTv ? 10 : 6),
          WaitingRow(
            titled: false,
            width: width,
            aspect: 16 / 9,
            gap: d.isTv ? 20 : 16,
            top: episodeRowTop,
            height: episodeRowHeight(height),
            bottom: 0,
          ),
        ],
      ),
    );
  }
}

/// «Все серии» (UI-055): every episode of a season as the grid (a list on
/// phones) of BUG-019, on a screen of its own; it follows the library like
/// the show page (progress, watched marks).
class SeasonEpisodesScreen extends StatefulWidget {
  const SeasonEpisodesScreen({
    super.key,
    required this.title,
    required this.season,
    required this.initial,
    required this.watch,
  });

  final String title;
  final int season;

  /// The episodes as the show page had them, until [watch] yields.
  final ShowEpisodes initial;
  final Stream<ShowEpisodes> Function() watch;

  @override
  State<SeasonEpisodesScreen> createState() => _SeasonEpisodesScreenState();
}

class _SeasonEpisodesScreenState extends State<SeasonEpisodesScreen> {
  late final Stream<ShowEpisodes> _episodes = whileSeen(context, widget.watch);

  /// On a TV the remote starts on the episode to watch next, or on the first
  /// one: without a focus OK does nothing (BUG-692).
  late final int _start = () {
    final next = _nextId(widget.initial);
    final at = widget.initial
        .inSeason(widget.season)
        .indexWhere((e) => e.item.id == next);
    return at < 0 ? 0 : at;
  }();
  ScrollController? _scroll;

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  /// The grid builds its cards on demand: the page opens where the one that
  /// takes the focus is.
  ScrollController _scrollFor(BuildContext context, double width) {
    final d = KDensity.of(context);
    final grid = _gridFor(context, width - d.pageInsets.horizontal);
    return ScrollController(
      initialScrollOffset: _start ~/ grid.columns * (grid.height + grid.gap),
    );
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final canMark = canMarkEpisodes(context);
    final first = d.isTv
        ? widget.initial.inSeason(widget.season).elementAtOrNull(_start)
        : null;
    return TitledPage(
      title: widget.title,
      body: StreamBuilder<ShowEpisodes>(
        stream: _episodes,
        initialData: widget.initial,
        builder: (context, snap) {
          final eps = snap.data ?? widget.initial;
          final inSeason = eps.inSeason(widget.season);
          return ValueListenableBuilder<bool>(
            valueListenable: Services.of(context).hideSpoilers,
            builder: (context, hide, _) => LayoutBuilder(
              builder: (context, c) => CustomScrollView(
                controller: d.isTv
                    ? _scroll ??= _scrollFor(context, c.maxWidth)
                    : null,
                scrollCacheExtent: const ScrollCacheExtent.viewport(1),
                slivers: [
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      d.pageInsets.left,
                      d.isTv ? 14 : 18,
                      d.pageInsets.right,
                      d.bottomOf(context) + 24,
                    ),
                    sliver: _EpisodeList(
                      episodes: inSeason,
                      order: eps.order,
                      hideSpoilers: hide,
                      nextId: _nextId(eps),
                      all: eps.episodes,
                      canMark: canMark,
                      focusedId: first?.item.id,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// The grid of «Все серии» in [width]: as many columns as keep a card at most
/// as wide as planned, and the height of a card with its text.
({int columns, double gap, double height}) _gridFor(
  BuildContext context,
  double width,
) {
  final d = KDensity.of(context);
  final gap = d.isTv ? 20.0 : 16.0;
  final cardWidth = d.isTv ? 300.0 : 320.0;
  final columns = ((width + gap) / (cardWidth + gap)).ceil().clamp(1, 1 << 20);
  final card = (width - gap * (columns - 1)) / columns;
  // Still + three text lines (code, title, two of overview).
  final textScale = MediaQuery.textScalerOf(context).scale(1);
  return (columns: columns, gap: gap, height: card * 9 / 16 + 112 * textScale);
}

/// Episodes of a season (BUG-019), on the «Все серии» screen since UI-055:
/// a list of wide cards on phones, a grid of 16:9 cards elsewhere. Slivers
/// built on demand, so a season of a thousand episodes scrolls like a short
/// one.
class _EpisodeList extends StatelessWidget {
  const _EpisodeList({
    required this.episodes,
    required this.order,
    required this.hideSpoilers,
    this.nextId,
    this.all = const [],
    this.canMark = false,
    this.focusedId,
  });

  final List<ShowEpisode> episodes;
  final EpisodeOrder order;
  final bool hideSpoilers;
  final String? nextId;

  /// Takes the focus when the page opens.
  final String? focusedId;

  /// Every episode of the show in the page's order (UI-049: «все
  /// предыдущие»).
  final List<ShowEpisode> all;

  /// The episode menu with the watched marks is there (UI-049).
  final bool canMark;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    void play(ShowEpisode e) => playVideo(
      context,
      e.item,
      startPositionMs: resumePositionMs(e.progress),
    );
    ValueChanged<Offset>? menu(ShowEpisode e) => canMark
        ? (p) => showEpisodeMarkMenu(context, e, all, position: p)
        : null;
    Widget card(ShowEpisode e, {bool horizontal = false}) => _EpisodeCard(
      key: showEpisodeKey(e.item.id),
      episode: e,
      order: order,
      hideSpoilers: hideSpoilers,
      next: e.item.id == nextId,
      autofocus: e.item.id == focusedId,
      width: double.infinity,
      horizontal: horizontal,
      onTap: () => play(e),
      onMenu: menu(e),
    );
    if (d.isPhone) {
      return FocusTraversalGroup(
        child: SliverList.builder(
          itemCount: episodes.length,
          itemBuilder: (context, i) => card(episodes[i], horizontal: true),
        ),
      );
    }
    return FocusTraversalGroup(
      child: SliverLayoutBuilder(
        builder: (context, c) {
          final grid = _gridFor(context, c.crossAxisExtent);
          return SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: grid.columns,
              crossAxisSpacing: grid.gap,
              mainAxisSpacing: grid.gap,
              mainAxisExtent: grid.height,
            ),
            itemCount: episodes.length,
            itemBuilder: (context, i) => card(episodes[i]),
          );
        },
      ),
    );
  }
}

/// A 16:9 still with the watch state of the episode (UI-037), its number,
/// runtime, title and overview. With Hide Spoilers the still and the
/// overview of an episode not started yet are blurred.
class _EpisodeCard extends StatelessWidget {
  const _EpisodeCard({
    super.key,
    this.focusNode,
    this.autofocus = false,
    required this.episode,
    required this.order,
    required this.hideSpoilers,
    required this.width,
    required this.onTap,
    this.horizontal = false,
    this.next = false,
    this.onMenu,
    this.onTvFocus,
  });

  /// In the row of a TV (tv_series.dart); the remote came to it.
  final VoidCallback? onTvFocus;

  final ShowEpisode episode;
  final EpisodeOrder order;
  final bool hideSpoilers;

  /// The node of the card in the episode row (UI-055: the remote walks it).
  final FocusNode? focusNode;

  final bool autofocus;

  /// The episode to watch next.
  final bool next;
  final double width;
  final VoidCallback onTap;

  /// Still on the left, text on the right (phones).
  final bool horizontal;

  /// UI-049: the menu with the watched marks, at a global position (long
  /// press, right click, a held OK, the menu key, «⋯»).
  final ValueChanged<Offset>? onMenu;

  // SYNC-023: the bar moves with another device that plays the episode.
  @override
  Widget build(BuildContext context) => LiveProgress(
    itemId: episode.item.id,
    builder: (context, live) => _card(
      context,
      // Playing it again does not take its watched mark away.
      live == null || episode.watched
          ? episode
          : ShowEpisode(
              item: episode.item,
              tmdbSeason: episode.tmdbSeason,
              tmdbEpisode: episode.tmdbEpisode,
              progress: live,
            ),
    ),
  );

  Widget _card(BuildContext context, ShowEpisode episode) {
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    final l = context.l10n;
    final e = episode.item;
    final p = episode.progress;
    final hidden = hideSpoilers && episode.unseen;
    final Progress? started =
        (p != null && !episode.watched && p.positionMs > 0) ? p : null;
    final code = _code(l, order, e);

    final state = watchArtOf(p);
    final radius = d.cardRadius * .75;
    // UI-049: «⋯» for touch and mouse; the remote holds OK instead.
    final Widget? more = onMenu == null || d.isTv
        ? null
        : _EpisodeMoreButton(
            id: e.id,
            label: l.showEpisodeActions,
            onMenu: onMenu!,
          );
    Widget still(bool focused, {bool told = false}) => ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: AspectRatio(
        aspectRatio: 16 / 9,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // UI-085: an episode whose server is off has no colour.
            ReachBuilder(
              id: e.id,
              builder: (context, away) => ReachArt(
                away: away,
                child: WatchedStill(
                  url: e.backdropUrl,
                  seed: e.id,
                  state: state,
                  fraction: p?.fraction ?? 0,
                  // DSN-045: the still is sharp whole, the time left is said
                  // once, under the card (as on Home).
                  splitBlur: false,
                  next: next && !hidden && !told,
                  hiddenLabel: hidden ? code : null,
                  radius: radius,
                  highlighted: focused,
                  // BUG-205: at most two marks on a still of a TV.
                  dot: !d.isTv || !next,
                ),
              ),
            ),
            // BUG-205, DSN-053: only on the chosen card; a finger needs no
            // sign to tap a picture.
            if (!hidden && focused && !d.isPhone && onTvFocus == null)
              Center(
                child: Icon(
                  Icons.play_circle_outline,
                  color: KColors.onArt.withValues(alpha: .95),
                  size: 30,
                ),
              ),
            // NET-019: on the device / downloading.
            if (!d.isTv || started == null || !next)
              Positioned(
                top: 6,
                left: 6,
                child: OfflineBadge(itemId: e.id, size: 16, onArt: true),
              ),
          ],
        ),
      ),
    );

    if (onTvFocus case final came?) {
      return TvEpisodeCard(
        focusNode: focusNode,
        episode: episode,
        still: (told, focused) => still(focused, told: told),
        hidden: hidden,
        semanticLabel: '$code ${e.title}',
        onFocus: (f) {
          if (f) came();
        },
        onTap: onTap,
        onMenu: onMenu,
      );
    }

    final overview = e.overview;
    final times = [
      formatRuntime(l, e.durationMs),
      if (started != null) formatRemaining(l, started),
    ].where((s) => s.isNotEmpty).toList();
    Widget text() => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // BUG-386: the row is named after the number and the title; under
        // the name only what it has not said yet.
        Text(
          [code, ...times].join('  ·  '),
          semanticsLabel: times.join(', '),
          style: theme.textTheme.labelSmall,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 2),
        ExcludeSemantics(
          child: Text(
            e.title,
            style: theme.textTheme.titleMedium,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (overview != null && overview.isNotEmpty) ...[
          const SizedBox(height: 4),
          Semantics(
            label: hidden ? l.showSpoilerHidden : null,
            excludeSemantics: hidden,
            child: _Blur(
              key: hidden ? const ValueKey('show-spoiler-blur') : null,
              on: hidden,
              sigma: 5,
              child: Text(
                overview,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: KColors.textSecondary,
                ),
              ),
            ),
          ),
        ],
      ],
    );

    if (horizontal) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: KFocusable(
          focusNode: focusNode,
          onActivate: onTap,
          focusScale: 1.01,
          light: false,
          semanticLabel: '$code ${e.title}',
          onContextMenu: onMenu,
          builder: (context, focused) => SizedBox(
            width: width,
            child: AnimatedContainer(
              duration: KMotion.focus,
              padding: const EdgeInsets.all(6),
              color: focused
                  ? KColors.onArt.withValues(alpha: .08)
                  : Colors.transparent,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(width: 150, child: still(focused)),
                  const SizedBox(width: 14),
                  Expanded(child: text()),
                  ?more,
                ],
              ),
            ),
          ),
        ),
      );
    }
    // BUG-205: only the still lifts under focus; the caption below is the
    // same with and without it, so the card keeps its height.
    return KHoverCard(
      // The overview after a long focus, as in «Продолжить просмотр»; not
      // when it is a spoiler, nor on touch.
      preview: hidden || d.isPhone
          ? null
          : (context) => KItemPreview(
              item: e,
              subtitle: code,
              progress: started?.fraction,
              onPlay: onTap,
            ),
      builder: (onHighlight) => SizedBox(
        width: width,
        child: KFocusable(
          focusNode: focusNode,
          autofocus: autofocus,
          onActivate: onTap,
          lift: true,
          radius: radius,
          semanticLabel: '$code ${e.title}',
          onContextMenu: onMenu,
          onHighlightChange: onHighlight,
          builder: (context, focused) => still(focused),
          below: Padding(
            padding: EdgeInsets.fromLTRB(
              d.isTv ? 4 : 0,
              d.isTv ? 12 : (d.isCompact(context) ? 8 : 10),
              d.isTv ? 4 : 0,
              0,
            ),
            // UI-072: beside the caption: on the still it hid the
            // «просмотрено» mark.
            child: more != null
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: text()),
                      more,
                    ],
                  )
                : text(),
          ),
        ),
      ),
    );
  }
}

/// «⋯» of an episode card (UI-049): opens its menu. Out of the focus
/// order: on TV and with the keyboard the card itself opens the menu (a
/// held OK, the menu key).
class _EpisodeMoreButton extends StatelessWidget {
  const _EpisodeMoreButton({
    required this.id,
    required this.label,
    required this.onMenu,
  });

  final String id;
  final String label;
  final ValueChanged<Offset> onMenu;

  @override
  Widget build(BuildContext context) => ExcludeFocus(
    child: Builder(
      builder: (context) => IconButton(
        key: showEpisodeMenuKey(id),
        tooltip: label,
        // A 32 px disc, but a 48 px tap target on every form factor
        // (Android asks for 48, iOS for 44).
        visualDensity: VisualDensity.standard,
        iconSize: 20,
        color: KColors.textSecondary,
        style: IconButton.styleFrom(
          minimumSize: const Size.square(32),
          padding: const EdgeInsets.all(6),
          tapTargetSize: MaterialTapTargetSize.padded,
        ),
        icon: const Icon(Icons.more_horiz),
        onPressed: () => onMenu(centreOf(context)),
      ),
    ),
  );
}

/// Blurs [child] when [on] (Hide Spoilers).
class _Blur extends StatelessWidget {
  const _Blur({
    super.key,
    required this.on,
    required this.sigma,
    required this.child,
  });

  final bool on;
  final double sigma;
  final Widget child;

  @override
  Widget build(BuildContext context) => on
      ? ClipRect(
          child: ImageFiltered(
            imageFilter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
            child: child,
          ),
        )
      : child;
}

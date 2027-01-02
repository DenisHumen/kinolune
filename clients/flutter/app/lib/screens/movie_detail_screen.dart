// SPDX-License-Identifier: MPL-2.0
//
// Movie Detail (UI-009, 01 §2.2): a full-bleed backdrop with a scrim, the
// clearlogo (else the title), metadata, technical badges, external ratings,
// one row of buttons (DSN-038): Play/Resume, trailer, round «favorite»,
// «watched», "Download" for offline (NET-019), «cast» and «•••» with «from
// the beginning», the watched mark, «fix the match» and «delete»; then cast and
// crew, extras, the collection and the technical information of the file.
// Initial focus is on Play/Resume.
//
// Details come from libraries that implement [LibraryDetails] (the Rust
// core and the demo library); with the v0 library the page shows what the
// item row has (title, year, runtime, overview, file) and still plays.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_library/pa_library.dart' show watchMarksOf;

import '../achievements/achievements_ui.dart';
import '../cast/cast_controller.dart';
import '../cast/cast_platform.dart' show CastDevice;
import '../cast/cast_play.dart';
import '../cast/cast_ui.dart';
import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../library/while_seen.dart';
import '../review/field_sources.dart';
import '../review/frame_search_notice.dart';
import '../review/review_inbox_screen.dart';
import '../offline/offline_ui.dart';
import '../platform/title_handoff.dart' show TitlePage;
import '../services/app_services.dart';
import '../sources/source_text.dart' show formatAgo;
import '../sync/live_progress.dart';
import '../theme/kinolune_theme.dart';
import '../trailers/trailer_banner.dart';
import '../trailers/trailer_controller.dart';
import '../tv_mode/title/tv_raise.dart';
import '../widgets/expandable_text.dart';
import '../widgets/focusable.dart';
import '../widgets/format.dart';
import '../widgets/genre_names.dart';
import '../widgets/hero_scrim.dart';
import '../widgets/reach_art.dart';
import 'detail_actions.dart';
import 'detail_layout.dart' show MatchBadge;
import 'detail_sections.dart';
import 'fix_match_dialog.dart';
import 'followed_item.dart';
import 'library_item_menu.dart' show markUnwatched, markWatched;
import 'library_lists_ui.dart';
import 'media_delete_ui.dart';
import 'playback.dart';
import 'search_start.dart' show personOpener, searchCardMenu;
import 'season_art.dart' show DetailArt;

/// PLAY-018: «Меню диска» of a Blu-ray in the «•••» menu.
const detailDiscMenuKey = ValueKey('detail-disc-menu');

/// Key of the Play/Resume button (tests: initial focus).
const detailPlayKey = ValueKey('detail-play');

class MovieDetailScreen extends StatelessWidget {
  const MovieDetailScreen({super.key, required this.item, this.resumeDevice});

  final LibraryItem item;

  /// Name of the device the saved position comes from ("iPhone"), when
  /// sync knows it (UI-019 / SYNC). Hook: progress does not carry the
  /// device yet, so the line under Resume shows the time only.
  final String? resumeDevice;

  @override
  Widget build(BuildContext context) => FollowedItem(
    item: item,
    builder: (item, key) =>
        _MovieDetail(key: key, item: item, resumeDevice: resumeDevice),
  );
}

class _MovieDetail extends StatefulWidget {
  const _MovieDetail({super.key, required this.item, this.resumeDevice});
  final LibraryItem item;
  final String? resumeDevice;

  @override
  State<_MovieDetail> createState() => _MovieDetailState();
}

class _MovieDetailState extends State<_MovieDetail> {
  /// The film's progress in «Continue watching»; each change of it (the
  /// player, a card menu, Trakt, Jellyfin, sync) also re-reads [_watched].
  Stream<Progress?>? _cw;
  LibraryItem get _item => widget.item;
  ItemDetails _details = ItemDetails.empty;

  /// Other titles of a Blu-ray or DVD (PLAY-017), after the extras.
  List<MediaExtra> _discExtras = const [];
  bool _discMenu = false;
  List<MediaVersion> _versions = const [];
  bool? _favorite;

  /// DSN-038: the round «Просмотрено»; null until read. Follows the
  /// library: re-read whenever [_cw] fires, set at once by its button.
  bool? _watched;

  /// LIB-029: how «Удалить» is offered; a read-only source greys it out
  /// with the reason, like in the card menu (BUG-129).
  MediaDeleteOffer _deleteOffer = MediaDeleteOffer.none;
  (MediaCollection, List<LibraryItem>)? _collection;

  /// The library knows details (not v0) and they were read.
  bool _probes = false;
  bool _read = false;

  /// UI-036: the trailer banner and the «Трейлер» button.
  late final TrailerController _trailer = TrailerController(item: _item)
    ..addListener(_onTrailer);
  bool _trailerKnown = false;

  /// «•••», where the choice of the trailer's language opens.
  final _more = GlobalKey();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_cw != null) return;
    final library = Services.of(context).library;
    _cw = whileSeen(context, library.continueWatching).asyncMap((cw) async {
      unawaited(_followVersion(library));
      Progress? progress;
      for (final (i, p) in cw) {
        if (i.id == _item.id) progress = p;
      }
      final own = await _readProgress(library);
      if (own != null) _watched = own.watched;
      // BUG-442: a film watched again is not in «Continue watching», its
      // place is saved all the same.
      if (progress == null && resumePositionMs(own) > 0) progress = own;
      return progress;
    });
    unawaited(_load());
    unawaited(_loadDeleteOffer());
    unawaited(_trailer.load(context));
  }

  @override
  void didUpdateWidget(_MovieDetail old) {
    super.didUpdateWidget(old);
    // BUG-758: the versions, the badges and the facts of the file are read
    // again with the item.
    if (old.item.versionCount != _item.versionCount ||
        old.item.filePath != _item.filePath) {
      unawaited(_load());
      unawaited(_loadDeleteOffer());
    }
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
    super.dispose();
  }

  /// On its own: the other lookups may be slow, and the menu must not miss
  /// the entry meanwhile (BUG-129).
  Future<void> _loadDeleteOffer() async {
    final services = Services.read(context);
    if (services.profileControl.restricted) return;
    _deleteOffer = mediaDeleteGuess(services, _item);
    final offer = await mediaDeleteOffer(services.library, [_item]);
    if (mounted) setState(() => _deleteOffer = offer);
  }

  Future<void> _load() async {
    final library = Services.read(context).library;
    final id = _item.id;
    ItemDetails details = ItemDetails.empty;
    if (library case final LibraryDetails d) {
      try {
        details = await d.details(id);
      } catch (e) {
        debugPrint('Details of $id not read: $e');
      }
    }
    var versions = const <MediaVersion>[];
    bool? favorite;
    (MediaCollection, List<LibraryItem>)? collection;
    if (library case final LibraryLists lists) {
      try {
        versions = await lists.versions(id);
        favorite = await lists.isFavorite(id);
        final cols = await lists.itemCollections(id);
        final col =
            cols.where((c) => c.external).firstOrNull ?? cols.firstOrNull;
        if (col != null) {
          final items = await lists.collectionItems(col.id);
          if (items.length > 1) collection = (col, items);
        }
      } catch (e) {
        debugPrint('Lists of $id not read: $e');
      }
    }
    // PLAY-017: the other playlists of a disc are extras of the film.
    final disc = await discOf(library, _item);
    if (!mounted) return;
    setState(() {
      _read = true;
      _details = details;
      _discExtras = disc?.extraCards ?? const [];
      _discMenu = (disc?.menu ?? false) && library is LibraryDiscMenu;
      _versions = versions;
      _favorite = favorite;
      _collection = collection;
      _probes = library is LibraryDetails;
    });
  }

  /// Another version became the default one: the badges and the facts of the
  /// file are its own.
  Future<void> _followVersion(Library library) async {
    if (_versions.length < 2) return;
    if (library case final LibraryLists lists) {
      try {
        final now = await lists.versions(_item.id);
        final id = now.where((v) => v.isDefault).firstOrNull?.id;
        if (mounted && id != _defaultVersion?.id) await _load();
      } catch (e) {
        debugPrint('Versions of ${_item.id} not read: $e');
      }
    }
  }

  /// LIB-029: after the delete the page of the gone item closes.
  Future<void> _delete() async {
    final deleted = await confirmDeleteMedia(context, _item);
    if (deleted && mounted) await Navigator.of(context).maybePop();
  }

  MediaVersion? get _defaultVersion =>
      _versions.where((v) => v.isDefault).firstOrNull;

  Future<void> _toggleFavorite(LibraryLists lists) async {
    final on = !(_favorite ?? false);
    final ok = await runDetailAction(
      context,
      'Favorite of ${_item.id}', // l10n-ignore
      () => setFavorite(context, lists, _item, on),
    );
    if (ok && mounted) setState(() => _favorite = on);
  }

  /// The place of the film and its «watched» mark now, the start of an
  /// unwatched one if it was never played; null when it can't be read.
  Future<Progress?> _readProgress(Library library) async {
    try {
      return await library.progress(_item.id) ??
          Progress(
            itemId: _item.id,
            positionMs: 0,
            durationMs: 0,
            updatedAt: DateTime.fromMillisecondsSinceEpoch(0),
          );
    } catch (e) {
      debugPrint('Progress of ${_item.id} not read: $e');
      return null;
    }
  }

  /// DSN-038: «Просмотрено» on and off. Off needs a library that clears
  /// marks (not the v0 one). A failure shows the usual snack.
  Future<void> _toggleWatched() async {
    final services = Services.read(context);
    final on = !(_watched ?? false);
    final marks = watchMarksOf(services.library);
    if (!on && marks == null) return;
    final ok = await runDetailAction(
      context,
      'Watched mark of ${_item.id}', // l10n-ignore
      () => on
          ? markWatched(services.library, _item, services: services)
          : markUnwatched(services.library, marks!, _item, services: services),
    );
    if (ok && mounted) setState(() => _watched = on);
  }

  void _openCollectionItem(LibraryItem item) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => MovieDetailScreen(item: item)),
    );
  }

  Future<void> _collectionItemMenu(LibraryItem item, Offset at) async {
    await searchCardMenu(context, item, at);
    // The menu may have taken it away.
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    return TitlePage(
      item: _item,
      child: StreamBuilder<Progress?>(
        stream: _cw,
        // SYNC-023: while another device plays it, the page moves with it.
        builder: (context, snap) => LiveProgress(
          itemId: _item.id,
          // At its very start and end there is nothing to resume.
          builder: (context, live) => _page(
            context,
            live == null
                ? snap.data
                : resumePositionMs(live) > 0
                ? live
                : null,
          ),
        ),
      ),
    );
  }

  Widget _page(BuildContext context, Progress? progress) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final theme = Theme.of(context);
    final item = _item;
    final details = _details;
    final lists = libraryListsOf(context);

    // The file knows its length better than a database of films (BUG-519).
    final runtime = switch (item.durationMs) {
      final ms? when ms > 0 => ms,
      _ => details.runtimeMs,
    };
    final meta = [
      if (item.year != null) '${item.year}',
      // UI-056: a started movie «всего 2 ч 28 мин · осталось 40 мин».
      if (progress != null)
        formatMovieProgress(l, progress, totalMs: runtime)
      else
        formatRuntime(l, runtime),
      if (details.genres.isNotEmpty)
        details.genres.take(3).map((g) => genreName(l, g)).join(', '),
    ].where((s) => s.isNotEmpty).toList();
    final badges = techBadges(details.tech, _defaultVersion);

    final watched = _watched;
    final canUnmark = watchMarksOf(Services.of(context).library) != null;
    void fixMatch() => showFixMatchDialog(context, item).then((_) {
      if (mounted) setState(() {});
    });
    // PLAY-012: «На телевизор» — a round button, on a phone an entry of
    // «•••» (no room in the row).
    Future<void> castTo(CastDevice device, Rect? anchor) => castItem(
      context,
      item,
      device,
      startPositionMs: progress?.positionMs ?? 0,
      anchor: anchor,
    );
    // DSN-038: the «•••» menu, read when it opens.
    List<DetailMenuSection> menu() => [
      DetailMenuSection(title: l.detailMenuSectionWatch, [
        if (progress != null)
          DetailMenuEntry(
            key: detailStartOverKey,
            icon: Icons.replay,
            label: l.detailFromBeginning,
            onPick: () => playVideo(context, item, fromStart: true),
          ),
        // PLAY-018: also with «Straight to the film» in the settings.
        if (_discMenu)
          DetailMenuEntry(
            key: detailDiscMenuKey,
            icon: Icons.album_outlined,
            label: l.discMenuTitle,
            onPick: () => playVideo(context, item, discMenu: true),
          ),
        ?trailerLanguageEntry(
          context,
          _trailer,
          anchor: () => detailBoxOf(_more.currentContext),
        ),
        // NET-019: the copy's state in words (a TV has no tooltips).
        ?offlineMenuEntry(context, item, versions: _versions),
        if (d.isPhone && CastController.instance.hasDevices)
          castMenuEntry(context, castTo),
      ]),
      DetailMenuSection(title: l.detailMenuSectionLibrary, [
        // BUG-624: not for a kid, as in the menu of a card.
        if (!Services.read(context).profileControl.restricted)
          DetailMenuEntry(
            key: detailFixMatchKey,
            icon: Icons.manage_search,
            label: l.commonFixMatch,
            onPick: fixMatch,
          ),
        if (watched != null && (!watched || canUnmark))
          DetailMenuEntry(
            key: detailMenuWatchedKey,
            icon: watched ? Icons.remove_done : Icons.check_circle_outline,
            label: watched
                ? l.libraryMenuMarkUnwatched
                : l.libraryMenuMarkWatched,
            onPick: _toggleWatched,
          ),
      ]),
      DetailMenuSection([
        ...tvRaiseEntries(
          context,
          item.id,
          backdropUrl: DetailArt.of(context, item).backdropUrl,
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

    final play = KButton(
      key: detailPlayKey,
      autofocus: !d.isPhone,
      primary: true,
      lens: true,
      progress: progress?.fraction,
      expand: d.isCompact(context),
      icon: Icons.play_arrow_rounded,
      label: progress != null
          ? l.detailResumeAt(formatTimecode(progress.positionMs))
          : l.commonPlay,
      onPressed: () =>
          playVideo(context, item, startPositionMs: progress?.positionMs ?? 0),
      // NET-013: a server item can be transcoded on the server.
      onLongPress: () => playWithServerTranscode(
        context,
        item,
        startPositionMs: progress?.positionMs ?? 0,
      ),
    );
    List<Widget> round({Widget? cast}) => [
      // Both toggles keep their place while they are read: a button that
      // appears later would push the rest under the pointer (BUG-129).
      if (lists != null)
        DetailRoundButton(
          key: detailFavoriteKey,
          icon: Icons.favorite_border_rounded,
          selectedIcon: Icons.favorite_rounded,
          selected: _favorite ?? false,
          label: (_favorite ?? false) ? l.detailFavoriteOn : l.detailFavorite,
          onPressed: _favorite == null ? null : () => _toggleFavorite(lists),
        ),
      // Stays in the row once watched even where marks can't be cleared
      // (v0): a TV remote's focus is never left on a button that is gone.
      if (watched != null)
        DetailRoundButton(
          key: detailWatchedKey,
          icon: Icons.check_circle_outline_rounded,
          selectedIcon: Icons.check_circle_rounded,
          selected: watched,
          label: !watched
              ? l.libraryMenuMarkWatched
              : canUnmark
              ? l.libraryMenuMarkUnwatched
              : l.detailWatched,
          onPressed: !watched || canUnmark ? _toggleWatched : null,
        ),
      // NET-019: a copy on the device; not for local files.
      if (Services.of(context).offline != null && offlineCapable(item))
        OfflineRoundButton(item: item, versions: _versions),
      ?cast,
      KeyedSubtree(
        key: _more,
        child: DetailMoreButton(title: item.title, sections: menu),
      ),
    ];
    final secondary = [?trailerButton(context, _trailer)];

    // The button says where it goes on from; the line only what it does not:
    // that the place comes from another device (DSN-054).
    final resumeLine = progress == null || widget.resumeDevice == null
        ? null
        : l.detailResumeSourceDevice(
            formatTimecode(progress.positionMs),
            widget.resumeDevice!,
            formatAgo(
              l,
              progress.updatedAt,
              now: Services.read(context).clock(),
            ),
          );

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
          DetailTitle(item: item, logoUrl: details.logoUrl),
          if (item.originalTitle != null &&
              item.originalTitle != item.title &&
              details.logoUrl == null)
            Text(item.originalTitle!, style: theme.textTheme.bodySmall),
          SizedBox(height: d.isTv ? 10 : 12),
          // DSN-030: year, runtime, genres, quality and ratings as chips.
          DetailFacts(
            factsKey: const ValueKey('detail-meta'),
            facts: meta,
            badges: badges,
            ratings: details.ratings,
            waits: !_read,
          ),
          // META-042: how a title nothing else knew was recognised.
          if (details.recognizedByFrames) ...[
            const SizedBox(height: 10),
            const RecognizedByFramesLine(),
          ],
          SizedBox(height: d.isTv ? 18 : (d.isCompact(context) ? 14 : 20)),
          // UI-085: the server with the film is off.
          ReachNotice(id: item.id, path: item.filePath),
          // UI-036: «вверх» from the top row opens the trailer (TV).
          TrailerUpKey(
            trailer: _trailer,
            enabled: d.isTv,
            child: FocusTraversalGroup(
              // PLAY-012: «На телевизор» while a cast device is found.
              child: d.isTv
                  ? DetailActionRow(
                      primary: play,
                      secondary: secondary,
                      round: round(),
                    )
                  : CastWatch(
                      builder: (context, c) => DetailActionRow(
                        primary: play,
                        secondary: secondary,
                        round: round(
                          cast: c.hasDevices && !d.isPhone
                              ? CastRoundButton(onPick: castTo)
                              : null,
                        ),
                      ),
                    ),
            ),
          ),
          if (resumeLine != null) ...[
            const SizedBox(height: 10),
            Text(
              resumeLine,
              key: const ValueKey('detail-resume-source'),
              textAlign: d.isCompact(context) ? TextAlign.center : null,
              style: theme.textTheme.labelSmall?.copyWith(color: textOnHero),
            ),
          ],
          MatchBadge(confidence: item.matchConfidence),
          // META-034: fix an unsure recognition right here.
          ReviewStrip(itemId: item.id),
          if (item.overview != null) ...[
            SizedBox(height: d.isTv || d.isCompact(context) ? 14 : 18),
            SizedBox(
              width: d.isCompact(context) ? double.infinity : null,
              child: ExpandableText(
                item.overview!,
                maxLines: d.isTv || d.isCompact(context)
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

    final hero = DetailHero(item: item, trailer: _trailer, child: info);

    final cast = details.credits;
    final collection = _collection;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: DetailPageBody(
        child: CustomScrollView(
          // The end of the picture lies under the first shelf.
          paintOrder: SliverPaintOrder.lastIsTop,
          slivers: [
            SliverToBoxAdapter(child: hero),
            // SUB-023: only where this title has achievements.
            SliverToBoxAdapter(
              child: ItemAchievements(
                itemId: item.id,
                section: (title, strip) =>
                    DetailSection(title: title, child: strip),
              ),
            ),
            // A film nobody recognised has no cast to wait for.
            if (!_read && item.overview != null)
              const SliverToBoxAdapter(child: CreditsWaiting())
            else if (cast.isNotEmpty)
              SliverToBoxAdapter(
                child: DetailSection(
                  title: l.detailCastCrew,
                  child: CreditsRow(
                    credits: cast,
                    onPerson: personOpener(context),
                  ),
                ),
              ),
            if (details.extras.isNotEmpty || _discExtras.isNotEmpty)
              SliverToBoxAdapter(
                child: DetailSection(
                  title: l.detailExtras,
                  child: ExtrasRow(
                    item: item,
                    extras: [...details.extras, ..._discExtras],
                  ),
                ),
              ),
            if (collection != null)
              SliverToBoxAdapter(
                child: DetailSection(
                  title: l.detailCollection(collection.$1.name),
                  child: CollectionRow(
                    items: collection.$2,
                    current: item.id,
                    onOpen: _openCollectionItem,
                    onMenu: _collectionItemMenu,
                  ),
                ),
              ),
            SliverToBoxAdapter(
              child: DetailSection(
                title: l.detailTechInfo,
                child: TechInfoSection(
                  folded: true,
                  item: item,
                  tech: details.tech,
                  version: _defaultVersion,
                  notProbedHint: _probes && details.tech == null,
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: SizedBox(height: d.bottomOf(context) + 24),
            ),
          ],
        ),
      ),
    );
  }
}

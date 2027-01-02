// SPDX-License-Identifier: MPL-2.0
//
// Search around its results (DSN-054). Before anything is typed: the genres
// of the user's own library, each a tile with a picture of one of its
// titles, and what was added lately. Once something is found: the best match
// as the banner of the page, whose picture lights it, as in the lists of
// titles. When nothing is found: the titles that are spelled nearly so.

import '../widgets/back_icon.dart';
import '../widgets/local_pictures.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaWaiting;

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../library/library_queries.dart' show ItemBadge, LibraryQueries;
import '../library/while_seen.dart';
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/artwork.dart';
import '../widgets/cards.dart';
import '../widgets/focusable.dart';
import '../widgets/format.dart';
import '../widgets/genre_names.dart';
import '../widgets/hero_scrim.dart' show textOnHero;
import '../widgets/waiting.dart';
import 'detail_sections.dart' show PersonPhoto;
import 'home_feed.dart' show homeCatalogFor;
import 'library_item_menu.dart'
    show playLibraryItem, resumePoint, showLibraryItemMenu;
import 'routes.dart';
import 'search_model.dart';
import 'search_sources.dart' show foldName;
import 'title_banner.dart';
import 'title_facts.dart';
import 'titled_page.dart';

/// Genres on the start of Search at most.
const searchGenres = 8;

/// Titles of a genre on its page at most.
const _genreLimit = 200;

/// A genre and the title whose picture its tile shows.
typedef SearchGenre = ({String name, LibraryItem lamp});

/// What Search offers before something is typed.
typedef SearchOffer = ({List<SearchGenre> genres, List<LibraryItem> added});

const SearchOffer _nothing = (genres: [], added: []);

/// Reads the offer from [library]; each genre gets a title of its own while
/// there are enough, one with a wide picture first. One genre more than the
/// start shows is read: it tells that there are others.
Future<SearchOffer> loadSearchOffer(Library library) async {
  final catalog = homeCatalogFor(library);
  final genres = await loadGenres(library, searchGenres + 1);
  final added = [
    ...await catalog.recentlyAdded(ItemKind.movie, 12),
    ...await catalog.recentlyAdded(ItemKind.show, 6),
  ];
  added.sort((a, b) {
    final x = a.addedAt, y = b.addedAt;
    if (x == null || y == null) return x == y ? 0 : (x == null ? 1 : -1);
    return y.compareTo(x);
  });
  return (genres: genres, added: added.take(14).toList());
}

/// The [count] most common genres of [library] with their pictures.
Future<List<SearchGenre>> loadGenres(Library library, int count) async {
  final catalog = homeCatalogFor(library);
  final genres = <SearchGenre>[];
  final used = <String>{};
  for (final name in await catalog.topGenres(count)) {
    final items = await catalog.genreItems(name, 12);
    if (items.isEmpty) continue;
    bool wide(LibraryItem i) => (i.backdropUrl ?? '').isNotEmpty;
    final lamp =
        items.where((i) => wide(i) && !used.contains(i.id)).firstOrNull ??
        items.where((i) => !used.contains(i.id)).firstOrNull ??
        items.first;
    used.add(lamp.id);
    genres.add((name: name, lamp: lamp));
  }
  return genres;
}

/// Calls back after changes of the library, at most once a second: a scan
/// makes many of them.
class LibraryTicks {
  LibraryTicks(Stream<void> changes, this._onTick) {
    _sub = changes.listen((_) => again(), onError: (Object _) {});
  }

  final VoidCallback _onTick;
  late final StreamSubscription<void> _sub;
  Timer? _timer;

  void again() => _timer ??= Timer(const Duration(seconds: 1), () {
    _timer = null;
    _onTick();
  });

  void dispose() {
    _timer?.cancel();
    unawaited(_sub.cancel());
  }
}

/// The start of Search under the field: [history] when there is one, then
/// the library. [empty] stands alone when there is nothing to offer.
class SearchStart extends StatefulWidget {
  const SearchStart({
    super.key,
    this.history,
    this.added = true,
    required this.empty,
  });

  /// With the row of what was added lately.
  final bool added;

  final Widget? history;
  final Widget empty;

  @override
  State<SearchStart> createState() => _SearchStartState();
}

class _SearchStartState extends State<SearchStart> {
  /// Kept while the app runs, so coming back to an empty field is still.
  static final _known = Expando<SearchOffer>('search-offer');

  SearchOffer? _offer;

  /// [_offer] is what the library has: before that the page does not say
  /// that there is nothing.
  bool _read = false;

  Library? _library;
  LibraryTicks? _ticks;
  bool _shown = true;

  /// The library changed while this page was not on screen.
  bool _stale = false;

  /// Reads started, those still running, and the newest one that is shown.
  int _reads = 0, _running = 0, _newest = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Tickers are off in a hidden section and under a page or a player that
    // covers this one: a film saves its place every couple of seconds.
    _shown = TickerMode.valuesOf(context).enabled;
    final services = Services.of(context);
    final library = services.library;
    if (!identical(library, _library)) {
      _library = library;
      _offer = _known[library] ?? _nothing;
      _read = _known[library] != null;
      _stale = false;
      _ticks?.dispose();
      _ticks = LibraryTicks(services.libraryChanges(), _libraryChanged);
      unawaited(_load(library));
    } else if (_shown && _stale) {
      _libraryChanged();
    }
  }

  @override
  void dispose() {
    _ticks?.dispose();
    super.dispose();
  }

  /// BUG-731: the shell keeps this page while the library fills.
  void _libraryChanged() {
    final library = _library;
    if (!mounted || library == null) return;
    _stale = !_shown;
    if (_stale) return;
    // What is being read now may have missed the change.
    _running > 0 ? _ticks?.again() : unawaited(_load(library));
  }

  Future<void> _load(Library library) async {
    final read = ++_reads;
    bool current() => mounted && identical(library, _library);
    SearchOffer offer;
    _running++;
    try {
      offer = await loadSearchOffer(library);
    } catch (e) {
      debugPrint('Search offer not read: $e');
      if (current()) setState(() => _read = true);
      return;
    } finally {
      _running--;
    }
    if (read < _newest) return;
    _newest = read;
    _known[library] = offer;
    if (!current()) return;
    setState(() {
      _offer = offer;
      _read = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final offer = _offer ?? _nothing;
    final history = widget.history;
    final nothing = offer.genres.isEmpty && offer.added.isEmpty;
    if (nothing && history == null) {
      return _read ? widget.empty : const SizedBox(height: 320);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (history != null)
          Padding(
            padding: EdgeInsets.only(bottom: d.rowGap),
            child: history,
          ),
        if (offer.genres.isNotEmpty) ...[
          _GenreTiles(genres: offer.genres),
          SizedBox(height: d.rowGap),
        ],
        if (widget.added && offer.added.isNotEmpty)
          TitlesRow(
            title: l.homeRecentlyAdded,
            items: offer.added,
            onChanged: () {
              if (mounted) unawaited(_load(Services.read(context).library));
            },
          ),
      ],
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text, {this.onAll});

  final String text;

  /// Opens the rest.
  final VoidCallback? onAll;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        d.pageInsets.left,
        0,
        d.pageInsets.right,
        d.isTv ? 10 : (onAll == null ? 12 : 4),
      ),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              container: true,
              header: true,
              child: Text(
                text,
                style: Theme.of(context).textTheme.titleLarge,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          if (onAll != null)
            TextButton(
              key: const ValueKey('search-genres-all'),
              onPressed: onAll,
              child: Text(context.l10n.commonSeeAll),
            ),
        ],
      ),
    );
  }
}

/// A row of posters that open their titles.
class TitlesRow extends StatelessWidget {
  const TitlesRow({
    super.key,
    required this.title,
    required this.items,
    this.onOpen,
    this.onChanged,
  });

  final String title;
  final List<LibraryItem> items;

  /// The menu of a title was closed: it may have changed or taken it away.
  final VoidCallback? onChanged;

  /// Opens a title; by default its page.
  final ValueChanged<LibraryItem>? onOpen;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return MediaRow(
      title: title,
      itemCount: items.length,
      height:
          d.posterWidth * 1.5 +
          cardCaptionHeight(d, MediaQuery.textScalerOf(context)) +
          (d.isTv ? 12 : 6),
      itemBuilder: (context, i) => PosterCard(
        key: ValueKey('search-offer-${items[i].id}'),
        item: items[i],
        width: d.posterWidth,
        onTap: () =>
            (onOpen ?? (LibraryItem it) => openItem(context, it))(items[i]),
        // BUG-486: as the found titles (BUG-649).
        onContextMenu: (at) async {
          final changed = onChanged;
          await searchCardMenu(context, items[i], at);
          changed?.call();
        },
      ),
    );
  }
}

/// The menu of a title on the page of Search, as in the library.
Future<void> searchCardMenu(
  BuildContext context,
  LibraryItem item,
  Offset at, {
  ItemBadge? badge,
}) async {
  final services = Services.read(context);
  final show = item.showId;
  LibraryItem? of;
  try {
    if (item.kind != ItemKind.episode) {
      badge = (await services.queries
          .badges(item.kind)
          .first
          .timeout(const Duration(milliseconds: 300)))[item.id];
    } else if (show != null) {
      of = await services.library.item(show);
    }
  } catch (_) {
    // The menu opens without it.
  }
  if (!context.mounted) return;
  await showLibraryItemMenu(
    context,
    item,
    position: at,
    badge: badge,
    show: of,
  );
}

/// The genres as a wall of low pictures: two columns on a phone, three or
/// four where there is room.
class _GenreTiles extends StatelessWidget {
  const _GenreTiles({required this.genres, this.every = false});

  final List<SearchGenre> genres;

  /// The page of all genres: no heading, and none left out.
  final bool every;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final scale = MediaQuery.textScalerOf(context).scale(10) / 10;
    final inset = d.pageInsets.left;
    return LayoutBuilder(
      builder: (context, box) {
        final room = box.maxWidth - 2 * inset;
        final gap = d.isTv ? 18.0 : (d.isPhone ? 10.0 : 16.0);
        final n = every ? genres.length : math.min(genres.length, searchGenres);
        // Of four and three columns the one that leaves fewer genres out.
        final wide = every || n % 4 <= n % 3 ? 4 : 3;
        final columns = room >= 620 && scale <= 1.5
            ? wide
            : (scale > 1.5 && room < 620 ? 1 : 2);
        // Whole rows only: a last tile alone reads as a mistake. The others
        // are behind «All».
        final count = every || n < columns ? n : n - n % columns;
        final width = (room - gap * (columns - 1)) / columns;
        final all = count < genres.length && !every
            ? () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const SearchGenresScreen(),
                ),
              )
            : null;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // A remote goes down through the tiles: «All» is their last row
            // there.
            if (!every)
              _Heading(l.searchGenresTitle, onAll: d.isTv ? null : all),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: inset),
              child: FocusTraversalGroup(
                child: Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: [
                    for (final (i, g) in genres.take(count).indexed)
                      SizedBox(
                        width: width.floorToDouble(),
                        child: _GenreTile(
                          genre: g,
                          tall: scale,
                          autofocus: every && d.isTv && i == 0,
                        ),
                      ),
                    if (all != null && d.isTv)
                      KButton(
                        key: const ValueKey('search-genres-all'),
                        label: l.searchGenresAll,
                        icon: Icons.chevron_right,
                        onPressed: all,
                      ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _GenreTile extends StatelessWidget {
  const _GenreTile({
    required this.genre,
    required this.tall,
    this.autofocus = false,
  });

  final bool autofocus;

  final SearchGenre genre;
  final double tall;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final lamp = genre.lamp;
    final name = genreName(context.l10n, genre.name);
    return KFocusable(
      autofocus: autofocus,
      key: ValueKey('search-genre-${genre.name}'),
      onActivate: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => SearchGenreScreen(genre: genre.name),
        ),
      ),
      lift: true,
      semanticLabel: name,
      builder: (context, active) => SizedBox(
        height: math.max(d.isTv ? 92 : (d.isPhone ? 92 : 128), 48 + 26 * tall),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Artwork(
              url: lamp.backdropUrl ?? posterOf(context, lamp),
              seed: lamp.id,
              style: ArtStyle.backdrop,
            ),
            // The name stands on the shaded start of the picture.
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: AlignmentDirectional.bottomStart,
                  end: AlignmentDirectional.topEnd,
                  colors: [
                    for (final a in const [.84, .74, .44, .2, .12])
                      KColors.sunken.withValues(alpha: a),
                  ],
                  stops: const [0, .3, .56, .8, 1],
                ),
              ),
            ),
            Align(
              alignment: AlignmentDirectional.bottomStart,
              child: Padding(
                padding: EdgeInsets.all(d.isPhone ? 12 : 16),
                child: ExcludeSemantics(
                  child: Text(
                    name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: KColors.onArt,
                      fontWeight: FontWeight.w700,
                      height: 1.15,
                    ),
                  ),
                ),
              ),
            ),
            // A dark picture keeps its shape on the dark page.
            DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(d.cardRadius),
                border: Border.all(color: KColors.stroke),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Every title of a genre, movies and shows, the newest first.
class SearchGenreScreen extends StatelessWidget {
  const SearchGenreScreen({super.key, required this.genre});

  final String genre;

  @override
  Widget build(BuildContext context) => TitledPage(
    key: const ValueKey('search-genre'),
    title: genreName(context.l10n, genre),
    body: _FromLibrary<LibraryItem>(
      read: (library) => homeCatalogFor(library).genreItems(genre, _genreLimit),
      waiting: const PosterWall(items: null),
      builder: (items, again) => PosterWall(items: items, onChanged: again),
    ),
  );
}

/// What the library has with a person (UI-087), movies and shows, the newest
/// first. [name] is the one the metadata writes.
class PersonScreen extends StatelessWidget {
  const PersonScreen({super.key, required this.name, this.photoUrl});

  final String name;
  final String? photoUrl;

  static const _limit = 500;

  Future<List<LibraryItem>> _titles(Library library) async {
    final queries = LibraryQueries.forLibrary(library);
    final pages = await Future.wait([
      for (final kind in [ItemKind.movie, ItemKind.show])
        queries.query(
          LibraryQuery(kind, filter: LibraryFilter(people: [name])),
          limit: _limit,
        ),
    ]);
    final all = [for (final p in pages) ...p.items];
    // By title already; the year decides, unknown ones last.
    final order = {for (final (n, i) in all.indexed) i: n};
    return all..sort((a, b) {
      final years = (b.year ?? 0).compareTo(a.year ?? 0);
      return years != 0 ? years : order[a]!.compareTo(order[b]!);
    });
  }

  @override
  Widget build(BuildContext context) => TitledPage(
    key: const ValueKey('person-page'),
    title: name,
    lead: SizedBox.square(
      dimension: 44,
      child: ExcludeSemantics(
        child: ClipOval(
          child: PersonPhoto(name: name, url: photoUrl),
        ),
      ),
    ),
    body: _FromLibrary<LibraryItem>(
      read: _titles,
      waiting: const PosterWall(items: null),
      builder: (items, again) => PosterWall(items: items, onChanged: again),
      empty: context.l10n.personNothing,
    ),
  );
}

/// Opens the page of a person; null where the library knows nobody.
ValueChanged<CreditPerson>? personOpener(BuildContext context) =>
    Services.of(context).library is! LibraryPeople
    ? null
    : (p) => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PersonScreen(name: p.name, photoUrl: p.photoUrl),
        ),
      );

/// Every genre of the library, the most common first.
class SearchGenresScreen extends StatelessWidget {
  const SearchGenresScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return TitledPage(
      key: const ValueKey('search-genres'),
      title: context.l10n.searchGenresAll,
      body: _FromLibrary<SearchGenre>(
        read: (library) => loadGenres(library, 100),
        inset: false,
        waiting: SliverPadding(
          padding: d.pageSides,
          sliver: SliverGrid.count(
            crossAxisCount: d.isCompact(context) ? 2 : 4,
            crossAxisSpacing: d.isPhone ? 10 : 16,
            mainAxisSpacing: d.isPhone ? 10 : 16,
            childAspectRatio: d.isCompact(context) ? 1.9 : 2.6,
            children: [for (var i = 0; i < 12; i++) const WaitingShape()],
          ),
        ),
        builder: (genres, _) =>
            SliverToBoxAdapter(child: _GenreTiles(genres: genres, every: true)),
      ),
    );
  }
}

/// A page that reads a list from the library once: shapes in its places
/// while it is read, the list, or a word on why there is none and a way on.
class _FromLibrary<T> extends StatefulWidget {
  const _FromLibrary({
    required this.read,
    required this.waiting,
    required this.builder,
    this.inset = true,
    this.empty,
  });

  final Future<List<T>> Function(Library library) read;

  /// What an empty page says; null: that of a genre.
  final String? empty;

  /// Slivers.
  final Widget waiting;

  /// The list and what reads it once more.
  final Widget Function(List<T> items, VoidCallback again) builder;

  /// The margins of the page round the list; without them it has its own.
  final bool inset;

  @override
  State<_FromLibrary<T>> createState() => _FromLibraryState<T>();
}

class _FromLibraryState<T> extends State<_FromLibrary<T>> {
  Future<List<T>>? _items;

  Future<List<T>> _read() async => widget.read(Services.read(context).library);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _items ??= _read();
  }

  /// The same list once more; the old one stays on screen meanwhile.
  Future<void> _again() async {
    try {
      final items = await _read();
      if (!mounted) return;
      // Braces: a callback that returns a future is an error of setState.
      setState(() {
        _items = SynchronousFuture(items);
      });
    } catch (e) {
      debugPrint('The page was not read again: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    Widget page(Widget sliver, {bool still = false}) => CustomScrollView(
      physics: still ? const NeverScrollableScrollPhysics() : null,
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            widget.inset ? d.pageInsets.left : 0,
            d.isTv ? 14 : 12,
            widget.inset ? d.pageInsets.right : 0,
            d.bottomOf(context) + 24,
          ),
          sliver: sliver,
        ),
      ],
    );
    // The middle of what is seen: the tabs of a phone float over the end.
    Widget note(Widget child) => Padding(
      padding: EdgeInsets.only(bottom: d.bottomOf(context)),
      child: child,
    );
    return FutureBuilder<List<T>>(
      future: _items,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return PaWaiting(
            label: l.libraryWaiting,
            child: page(widget.waiting, still: true),
          );
        }
        if (snap.hasError) {
          return note(
            EmptyState(
              key: const ValueKey('search-page-error'),
              icon: Icons.error_outline,
              title: l.searchGenreFailed,
              action: KButton(
                key: const ValueKey('search-page-retry'),
                autofocus: d.isTv,
                icon: Icons.refresh_rounded,
                label: l.commonScreenErrorRetry,
                onPressed: () => setState(() {
                  _items = _read();
                }),
              ),
            ),
          );
        }
        final items = snap.data ?? const [];
        if (items.isEmpty) {
          return note(
            EmptyState(
              key: const ValueKey('search-page-empty'),
              icon: Icons.search_off,
              art: EmptyArt.search,
              title: widget.empty ?? l.searchGenreEmpty,
              message: widget.empty == null ? l.searchGenreEmptyHint : null,
              action: d.isTv
                  ? KButton(
                      autofocus: true,
                      icon: paBackIcon,
                      label: l.commonBack,
                      onPressed: () => Navigator.of(context).maybePop(),
                    )
                  : null,
            ),
          );
        }
        return page(
          widget.builder(items, () {
            if (mounted) unawaited(_again());
          }),
        );
      },
    );
  }
}

/// Posters in as many columns as fit, built as they scroll in; null: they
/// are being read.
class PosterWall extends StatelessWidget {
  const PosterWall({super.key, required this.items, this.onChanged});

  final List<LibraryItem>? items;

  /// The menu of a title was closed: it may have changed or taken it away.
  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return SliverLayoutBuilder(
      builder: (context, box) {
        final grid = CardGridDelegate(
          foldGutter: d.foldGutter,
          minItemWidth: d.isPhone ? d.posterWidth * .8 : d.posterWidth,
          crossSpacing: d.gap,
          mainSpacing: d.isTv ? 24 : 18,
          artAspect: 1.5,
          extraHeight: cardCaptionHeight(d, MediaQuery.textScalerOf(context)),
        );
        final tiles = grid.getLayout(box);
        final width = tiles.getGeometryForChildIndex(0).crossAxisExtent;
        final items = this.items;
        if (items == null) {
          return SliverGrid.builder(
            gridDelegate: grid,
            // About four rows.
            itemCount: 4 * (box.crossAxisExtent / width).floor().clamp(1, 99),
            itemBuilder: (context, i) => Align(
              alignment: Alignment.topCenter,
              child: WaitingShape(width: width, height: width * 1.5),
            ),
          );
        }
        return SliverGrid.builder(
          gridDelegate: grid,
          itemCount: items.length,
          itemBuilder: (context, i) => PosterCard(
            item: items[i],
            width: width,
            autofocus: d.isTv && i == 0,
            onTap: () => openItem(context, items[i]),
            onContextMenu: (at) async {
              final changed = onChanged;
              await searchCardMenu(context, items[i], at);
              changed?.call();
            },
          ),
        );
      },
    );
  }
}

// ------------------------------------------------------------- best match

/// How well [title] answers [query]: 3 the same words, 2 begins with them,
/// 1 a word of it does, 0 found by something else.
int matchRank(String title, String query) {
  final t = foldName(title), q = foldName(query);
  if (q.isEmpty) return 0;
  if (t == q) return 3;
  if (t.startsWith(q)) return 2;
  return t.contains(' $q') ? 1 : 0;
}

/// The film or show the page is about: the best of the first of each group.
/// Null when only other things were found.
LibraryItem? bestMatch(List<SearchHits> groups, String query) {
  LibraryItem? best;
  var rank = -1, found = 0;
  for (final g in groups) {
    if (g.section != SearchSection.movies && g.section != SearchSection.shows) {
      continue;
    }
    for (final item in g.items.whereType<LibraryItem>()) {
      found++;
      final r = matchRank(item.title, query);
      if (r > rank) {
        best = item;
        rank = r;
      }
    }
  }
  // Found by something else than their names (a year, a line of the story):
  // none of several is «the» answer.
  if (rank < 1 && found > 1) return null;
  return best;
}

/// The best match as the banner of Search: its picture runs from the top of
/// the page, behind the field, and lights the results under it.
class BestMatchBanner extends StatefulWidget {
  const BestMatchBanner({
    super.key,
    required this.item,
    required this.top,
    required this.remember,
    this.playFocus,
  });

  /// The node of «Смотреть»: ↓ from the field lands on it.
  final FocusNode? playFocus;

  final LibraryItem item;

  /// Room the title and the field of the page take.
  final double top;

  /// Wraps the opening of the title (remembers the query).
  final void Function(VoidCallback open) remember;

  @override
  State<BestMatchBanner> createState() => _BestMatchBannerState();
}

class _BestMatchBannerState extends State<BestMatchBanner> {
  /// Where the button goes on; null: from the beginning.
  (LibraryItem, Progress)? _resume;
  StreamSubscription<void>? _watching;
  int _asked = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Told again when a progress is saved: the button is right on the way
    // back from the player.
    _watching ??= whileSeen(
      context,
      Services.read(context).library.continueWatching,
    ).listen((_) => unawaited(_look()), onError: (Object _) {});
  }

  @override
  void didUpdateWidget(BestMatchBanner old) {
    super.didUpdateWidget(old);
    if (old.item.id == widget.item.id) return;
    _resume = null;
    unawaited(_look());
  }

  @override
  void dispose() {
    _watching?.cancel();
    super.dispose();
  }

  Future<void> _look() async {
    final ask = ++_asked;
    (LibraryItem, Progress)? found;
    try {
      found = await resumePoint(Services.read(context).library, widget.item);
    } catch (e) {
      debugPrint('Progress of the best match not read: $e');
    }
    if (mounted && ask == _asked) setState(() => _resume = found);
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final item = widget.item, top = widget.top, remember = widget.remember;
    final resume = _resume;
    void open() => remember(() => openItem(context, item));
    final overview = item.overview;
    return TitleBanner(
      key: const ValueKey('search-best'),
      item: item,
      height: top + (d.isTv ? 210 : (d.isPhone ? 260 : 300)),
      top: top + (d.isTv ? 12 : 28),
      bottom: d.isTv ? 18 : 26,
      // Beside a few posters a computer has room for the picture.
      beyond: d.isDesktop ? 170 : 0,
      onTap: open,
      actions: [
        KButton(
          key: const ValueKey('search-best-play'),
          focusNode: widget.playFocus,
          // The words of the card menu and of the pages: a started title
          // goes on, and the ring says how far it is.
          label: resume == null
              ? l.commonPlay
              : item.kind == ItemKind.show
              ? l.showResumeEpisode(episodeCode(l, resume.$1))
              : l.homeResume,
          detail: resume == null ? null : formatRemaining(l, resume.$2),
          progress: resume?.$2.fraction,
          icon: Icons.play_arrow_rounded,
          primary: true,
          lens: true,
          onPressed: () =>
              remember(() => unawaited(playLibraryItem(context, item))),
        ),
        KButton(
          key: const ValueKey('search-best-open'),
          label: l.homeDetails,
          icon: Icons.info_outline,
          tall: true,
          onPressed: open,
        ),
      ],
      child: TitleFactsBuilder(
        item: item,
        builder: (context, facts) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            BannerTitle(item: item, facts: facts),
            const SizedBox(height: 6),
            BannerFacts(item: item, facts: facts),
            if (overview != null && !d.isPhone && !d.isTv) ...[
              const SizedBox(height: 8),
              Text(
                overview,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodyLarge
                    ?.copyWith(color: textOnHero),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ----------------------------------------------------------- nothing found

/// Pairs of neighbouring letters of [s], of each word on its own.
Map<String, int> _pairs(String s) {
  final out = <String, int>{};
  for (final word in foldName(s).split(' ')) {
    if (word.isEmpty) continue;
    final w = ' $word ';
    for (var i = 0; i + 1 < w.length; i++) {
      final p = w.substring(i, i + 2);
      out[p] = (out[p] ?? 0) + 1;
    }
  }
  return out;
}

/// How alike two names are spelled, 0..1 (Sørensen–Dice over letter pairs).
double spelledAlike(String a, String b) => _alike(_pairs(a), _pairs(b));

double _alike(Map<String, int> x, Map<String, int> y) {
  int total(Map<String, int> m) => m.values.fold(0, (s, n) => s + n);
  final all = total(x) + total(y);
  if (all == 0) return 0;
  var same = 0;
  x.forEach((p, n) => same += math.min(n, y[p] ?? 0));
  return 2 * same / all;
}

/// The movies and shows of [library] spelled nearly like [query], the
/// nearest first. Works through a large library in slices, so typing on is
/// never held up; [wanted] says whether the answer is still needed.
Future<List<LibraryItem>> closestTitles(
  Library library,
  String query, {
  int limit = 12,
  bool Function()? wanted,
}) async {
  const slice = 1500, enough = .34;
  final q = _pairs(query);
  if (foldName(query).length < 3) return const [];
  final found = <(double, LibraryItem)>[];
  var n = 0;
  for (final list in [library.movies(), library.shows()]) {
    for (final item in await list.first) {
      if (++n % slice == 0) {
        await Future<void>.delayed(Duration.zero);
        if (wanted?.call() == false) return const [];
      }
      final a = _alike(q, _pairs(item.title));
      if (a >= enough) found.add((a, item));
    }
  }
  found.sort((a, b) => b.$1.compareTo(a.$1));
  return [for (final (_, item) in found.take(limit)) item];
}

/// «Nothing found» and the way on: the titles spelled nearly so, then the
/// genres of the library. Two lines where the results would begin, not a
/// drawing in the middle of an empty page.
class NothingFound extends StatefulWidget {
  const NothingFound({super.key, required this.query});

  final String query;

  @override
  State<NothingFound> createState() => _NothingFoundState();
}

class _NothingFoundState extends State<NothingFound> {
  List<LibraryItem> _close = const [];
  int _asked = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_asked == 0) unawaited(_look());
  }

  @override
  void didUpdateWidget(NothingFound old) {
    super.didUpdateWidget(old);
    if (old.query != widget.query) unawaited(_look());
  }

  Future<void> _look() async {
    final ask = ++_asked;
    bool wanted() => mounted && ask == _asked;
    List<LibraryItem> close;
    try {
      close = await closestTitles(
        Services.read(context).library,
        widget.query,
        wanted: wanted,
      );
    } catch (e) {
      debugPrint('Close titles not looked up: $e');
      close = const [];
    }
    if (wanted()) setState(() => _close = close);
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          liveRegion: true,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              d.pageInsets.left,
              d.isTv ? 4 : 8,
              d.pageInsets.right,
              d.rowGap,
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l.searchNoResults(widget.query),
                    style: theme.textTheme.headlineSmall,
                    maxLines: 6,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    l.searchNoResultsHint,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      color: KColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (_close.isNotEmpty)
          Arriving(
            child: TitlesRow(
              key: const ValueKey('search-close'),
              title: l.searchMaybe,
              items: _close,
              onChanged: () {
                if (mounted) unawaited(_look());
              },
            ),
          ),
        if (_close.isNotEmpty) SizedBox(height: d.rowGap),
        const SearchStart(added: false, empty: SizedBox.shrink()),
      ],
    );
  }
}

/// Fades and rises a little when it first appears, so new results arrive and
/// the ones already there stay still. Reduce Motion: there at once.
class Arriving extends StatelessWidget {
  const Arriving({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(
      begin: MediaQuery.disableAnimationsOf(context) ? 1 : 0,
      end: 1,
    ),
    duration: const Duration(milliseconds: 260),
    curve: Curves.easeOutCubic,
    builder: (context, t, child) => Opacity(
      opacity: t,
      child: Transform.translate(offset: Offset(0, 14 * (1 - t)), child: child),
    ),
    child: child,
  );
}

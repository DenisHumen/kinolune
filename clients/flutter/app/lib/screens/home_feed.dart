// SPDX-License-Identifier: MPL-2.0
//
// Data of the Home screen (UI-007): the shared Continue row, Up Next and the
// library rows (recently added, smart shelves pinned to Home, genres). Every
// stream follows library changes (scans, the LIB-005 watcher, saved
// progress), so rows update in place without reloading the screen.
//
// The LIB-009 parts (genres from facets, smart shelves, "recently watched"
// order) need the Rust core ([RustLibrary]). On the v0 fallback library
// Home shows Continue, recently added and sources only.

import 'dart:async';

import 'package:flutter/foundation.dart'
    show Listenable, ValueListenable, visibleForTesting;

import '../fakes/fake_home_catalog.dart';
import '../fakes/fake_library.dart';
import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../library/continue_hidden.dart';
import '../sources/server_family.dart' show ServerFamily;
import '../widgets/format.dart';

/// What a card of the Continue row is; shown as a type badge.
enum ContinueKind { movie, episode, twitchVod }

/// A card of the Continue row: a library item in progress or an entry from
/// another source (a Twitch VOD), with its position.
class ContinueEntry {
  const ContinueEntry({
    required this.kind,
    required this.id,
    required this.title,
    required this.progress,
    this.item,
    this.show,
    this.imageUrl,
    this.subtitle,
    this.channelName,
    this.channelAvatarUrl,
    this.category,
    this.airedAt,
  });

  final ContinueKind kind;
  final String id;

  /// The show's title for an episode.
  final String title;
  final Progress progress;

  /// The library item; null for entries from outside the library.
  final LibraryItem? item;

  /// The show of an episode, if found.
  final LibraryItem? show;
  final String? imageUrl;

  /// Caption of a non-library entry (e.g. channel · category).
  final String? subtitle;

  /// A Twitch VOD (DSN-033): its channel's name and round avatar on the
  /// still, the stream's category and air date under it.
  final String? channelName;
  final String? channelAvatarUrl;
  final String? category;
  final DateTime? airedAt;

  DateTime get updatedAt => progress.updatedAt;
}

/// Entries for the Continue row from outside the library, merged by
/// [ContinueEntry.updatedAt]. Twitch VODs with a saved position come from
/// `TwitchService.continueEntries` (TWI-013, wired by the shell).
typedef ContinueSource = Stream<List<ContinueEntry>>;

/// Up Next: the episode after the last finished one of a show, or the next
/// title of its franchise once the show is over (META-044).
class UpNextEntry {
  const UpNextEntry({
    required this.episode,
    required this.show,
    required this.after,
    this.franchise = false,
  });

  /// What plays: an episode of [show], or [show] itself if it is a movie.
  final LibraryItem episode;
  final LibraryItem show;

  /// Another title of the franchise of what was finished.
  final bool franchise;

  /// When the previous episode was finished.
  final DateTime after;
}

/// The line under the title of an Up Next card: the episode, or the year of
/// a movie.
String? upNextSubtitle(AppLocalizations l, UpNextEntry e) =>
    e.episode.kind == ItemKind.episode
    ? '${episodeCode(l, e.episode)} · ${e.episode.title}'
    : e.episode.year?.toString();

enum HomeShelfKind { recentMovies, recentShows, smart, genre }

/// A poster row of Home.
class HomeShelf {
  const HomeShelf({required this.kind, required this.items, this.name});

  final HomeShelfKind kind;

  /// Shelf or genre name (user and metadata data, not translated).
  final String? name;
  final List<LibraryItem> items;

  /// Stable key of the row.
  String get key => '${kind.name}:${name ?? ''}';
}

/// LIB-009 queries Home needs, per library implementation.
abstract interface class HomeCatalog {
  /// Most common genres of movies and shows.
  Future<List<String>> topGenres(int count);

  /// Movies and shows of [genre], recently added first.
  Future<List<LibraryItem>> genreItems(String genre, int limit);

  /// Smart shelves pinned to Home with their first items; with
  /// [watchedLast] the fully watched titles last (UI-069).
  Future<List<(SmartShelf, List<LibraryItem>)>> pinnedShelves(
    int limit, {
    bool watchedLast = false,
  });

  /// Recently added movies or shows.
  Future<List<LibraryItem>> recentlyAdded(ItemKind kind, int limit);

  /// Shows with watched episodes, most recently watched first.
  Future<List<LibraryItem>> recentlyWatchedShows(int limit);
}

/// The catalog for [library]: the Rust core, the demo data or the reduced
/// v0 fallback.
HomeCatalog homeCatalogFor(Library library) => switch (library) {
  final RustLibrary l => RustHomeCatalog(l),
  final FakeLibrary l => FakeHomeCatalog(l),
  _ => BasicHomeCatalog(library),
};

/// Home data of one library.
class HomeFeed {
  HomeFeed(
    this.library, {
    HomeCatalog? catalog,
    this.continueSources = const [],
    this.extraChanges,
    this.watchedLast,
    this.hidden,
  }) : catalog = catalog ?? homeCatalogFor(library);

  /// Items hidden from «Продолжить просмотр» (UI-063): left out of the
  /// Continue and Up Next rows until played again; the rows follow it.
  final ContinueHidden? hidden;

  /// «Просмотренное в конце списка» (UI-069) for the smart shelves; the
  /// rows follow its changes.
  final ValueListenable<bool>? watchedLast;

  /// Changes outside the library that the rows follow too (SRV-025: the
  /// user's servers).
  final Stream<void> Function()? extraChanges;

  final Library library;
  final HomeCatalog catalog;

  /// Extra Continue entries (Twitch VODs…).
  final List<ContinueSource> continueSources;

  static const rowLimit = 20;
  static const genreRows = 6;
  static const upNextShows = 12;

  /// Emits once now and after every library change.
  Stream<void> _changes() {
    final library = this.library.continueWatching().map((_) {});
    final extra = extraChanges;
    final setting = watchedLast;
    final hidden = this.hidden;
    if (extra == null && setting == null && hidden == null) return library;
    return Stream.multi((c) {
      void changed() => c.add(null);
      setting?.addListener(changed);
      hidden?.addListener(changed);
      final subs = [
        library.listen(c.add, onError: c.addError),
        if (extra != null) extra().listen(c.add, onError: c.addError),
      ];
      c.onCancel = () async {
        setting?.removeListener(changed);
        hidden?.removeListener(changed);
        await Future.wait([for (final s in subs) s.cancel()]);
      };
    });
  }

  /// The shared Continue row, most recently played first. [extra] replaces
  /// [continueSources]: fresh streams for each subscription, since the row
  /// subscribes again whenever Home builds it anew (QA-006: when the hero
  /// appears the row moves in the list; a single-subscription source then
  /// failed with "Stream has already been listened to").
  ///
  /// The core also hands over the next episode of a finished one. That one
  /// is in the Up Next row (BUG-318); [withNext] leaves it here for a place
  /// that has no such row.
  Stream<List<ContinueEntry>> continueRow({
    List<ContinueSource>? extra,
    bool withNext = false,
  }) {
    final all = combineLatestLists([
      library.continueWatching().asyncMap(
        (rows) => _continueEntries([
          for (final r in rows)
            if (withNext || _started(r.$2)) r,
        ]),
      ),
      ...(extra ?? continueSources),
    ]).map((all) => all..sort((a, b) => b.updatedAt.compareTo(a.updatedAt)));
    final hidden = this.hidden;
    if (hidden == null) return all;
    // UI-063: hiding or showing an entry again filters the last list anew.
    return Stream.multi((c) {
      List<ContinueEntry>? last;
      void emit() {
        final rows = last;
        if (rows == null) return;
        c.add([
          for (final e in rows)
            if (e.item == null || !hidden.hides(e.item!, e.updatedAt)) e,
        ]);
      }

      hidden.addListener(emit);
      final sub = all.listen(
        (v) {
          last = v;
          emit();
        },
        onError: c.addError,
        onDone: c.close,
      );
      c.onCancel = () {
        hidden.removeListener(emit);
        return sub.cancel();
      };
    });
  }

  Future<List<ContinueEntry>> _continueEntries(
    List<(LibraryItem, Progress)> rows,
  ) async {
    final shows = <String, LibraryItem?>{};
    final out = <ContinueEntry>[];
    for (final (item, p) in rows) {
      final showId = item.showId;
      final episode = item.kind == ItemKind.episode;
      final show = episode && showId != null
          ? shows[showId] ??= await _safe(() => library.item(showId), null)
          : null;
      out.add(
        ContinueEntry(
          kind: episode ? ContinueKind.episode : ContinueKind.movie,
          id: item.id,
          title: show?.title ?? item.title,
          progress: p,
          item: item,
          show: show,
          imageUrl: item.backdropUrl ?? show?.backdropUrl,
        ),
      );
    }
    return out;
  }

  /// Up Next, most recently finished first.
  Stream<List<UpNextEntry>> upNext() => latestOnChange(_changes(), _upNext);

  Future<List<UpNextEntry>> _upNext() async {
    final out = <UpNextEntry>[];
    final shows = await _safe(
      () => catalog.recentlyWatchedShows(upNextShows),
      const <LibraryItem>[],
    );
    for (final show in shows) {
      final e = await _safe(() => _upNextOf(show), null);
      if (e != null && !(hidden?.hides(e.episode, e.after) ?? false)) {
        out.add(e);
      }
    }
    // A title of the franchise that is being watched has its own card.
    final watched = {for (final s in shows) s.id};
    final offered = <String>{};
    out.removeWhere(
      (e) =>
          e.franchise &&
          (watched.contains(e.show.id) || !offered.add(e.show.id)),
    );
    out.sort((a, b) => b.after.compareTo(a.after));
    return out;
  }

  Future<UpNextEntry?> _upNextOf(LibraryItem show) async {
    final episodes = await library.episodes(show.id).first;
    LibraryItem? last;
    Progress? lastP;
    for (final e in episodes) {
      final p = await library.progress(e.id);
      // Opened and closed at once: not a place to go on from.
      if (p == null || !(_finished(p) || _started(p))) continue;
      if (lastP == null || p.updatedAt.isAfter(lastP.updatedAt)) {
        last = e;
        lastP = p;
      }
    }
    // A started episode is in the Continue row.
    if (last == null || lastP == null || !_finished(lastP)) return null;
    // PLAY-005: the same rule the player uses for its Up Next card; episodes
    // watched before are passed over.
    var next = await library.nextEpisode(last.id);
    for (var i = 0; next != null && i < episodes.length; i++) {
      final p = await library.progress(next.id);
      if (p == null || !_finished(p)) {
        if (p != null && _started(p)) return null;
        return UpNextEntry(episode: next, show: show, after: lastP.updatedAt);
      }
      next = await library.nextEpisode(next.id);
    }
    // The show is over: what its franchise goes on with (META-044).
    return next == null ? _franchiseNext(last, lastP) : null;
  }

  Future<UpNextEntry?> _franchiseNext(LibraryItem last, Progress p) async {
    if (library is! LibraryFranchises) return null;
    final next = await (library as LibraryFranchises).franchiseNext(last.id);
    if (next == null) return null;
    final np = await library.progress(next.play.id);
    // Started: it is in the Continue row.
    if (np != null && np.positionMs > 0) return null;
    return UpNextEntry(
      episode: next.play,
      show: next.title,
      after: p.updatedAt,
      franchise: true,
    );
  }

  /// Favorites pinned to Home (LIB-010), newest first; empty on a library
  /// without favorites (the v0 fallback).
  Stream<List<LibraryItem>> favorites() => switch (library) {
    final LibraryLists l =>
      l
          .favorites(pinnedOnly: true)
          .map((items) => items.take(rowLimit).toList()),
    _ => Stream.value(const <LibraryItem>[]),
  };

  /// Every favourite film and show, whatever is pinned to Home.
  Stream<List<LibraryItem>> allFavorites() => switch (library) {
    final LibraryLists l => l.favorites().map(
      (items) => [
        for (final i in items)
          if (i.kind == ItemKind.movie || i.kind == ItemKind.show) i,
      ],
    ),
    _ => Stream.value(const <LibraryItem>[]),
  };

  /// Far enough for the Continue row.
  static bool _started(Progress p) => p.durationMs > 0
      ? p.positionMs / p.durationMs >= continueWatchingMin
      : p.positionMs > 0;

  static bool _finished(Progress p) =>
      p.watched ||
      (p.durationMs > 0 && p.positionMs / p.durationMs > continueWatchingMax);

  /// Poster rows: recently added, pinned smart shelves, genres.
  Stream<List<HomeShelf>> shelves() => latestOnChange(
    _changes(),
    () async => [...await _recentShelves(), ...await _moreShelves()],
  );

  /// The first of [shelves] alone: Home shows them near the top, and the
  /// others take a dozen queries (UI-076).
  Stream<List<HomeShelf>> recentShelves() =>
      latestOnChange(_changes(), _recentShelves);

  /// The rest of [shelves].
  Stream<List<HomeShelf>> moreShelves() =>
      latestOnChange(_changes(), _moreShelves);

  Future<List<HomeShelf>> _recentShelves() async {
    const none = <LibraryItem>[];
    final out = <HomeShelf>[];
    for (final (kind, shelf) in const [
      (ItemKind.movie, HomeShelfKind.recentMovies),
      (ItemKind.show, HomeShelfKind.recentShows),
    ]) {
      final items = await _safe(
        () => catalog.recentlyAdded(kind, rowLimit),
        none,
      );
      if (items.isNotEmpty) out.add(HomeShelf(kind: shelf, items: items));
    }
    return out;
  }

  Future<List<HomeShelf>> _moreShelves() async {
    const none = <LibraryItem>[];
    final out = <HomeShelf>[];
    final pinned = await _safe(
      () => catalog.pinnedShelves(
        rowLimit,
        watchedLast: watchedLast?.value ?? false,
      ),
      const <(SmartShelf, List<LibraryItem>)>[],
    );
    for (final (s, items) in pinned) {
      if (items.isNotEmpty) {
        out.add(
          HomeShelf(kind: HomeShelfKind.smart, name: s.name, items: items),
        );
      }
    }
    final genres = await _safe(
      () => catalog.topGenres(genreRows),
      const <String>[],
    );
    for (final g in genres) {
      final items = await _safe(() => catalog.genreItems(g, rowLimit), none);
      if (items.isNotEmpty) {
        out.add(HomeShelf(kind: HomeShelfKind.genre, name: g, items: items));
      }
    }
    return out;
  }
}

/// [run] now (once [ticks] emits) and after every tick. Ticks during a run
/// coalesce into one more run, so a burst of changes costs at most two.
Stream<T> latestOnChange<T>(Stream<void> ticks, Future<T> Function() run) {
  late StreamController<T> c;
  StreamSubscription<void>? sub;
  var busy = false;
  var dirty = false;
  Future<void> go() async {
    if (busy) {
      dirty = true;
      return;
    }
    busy = true;
    do {
      dirty = false;
      try {
        final v = await run();
        if (!c.isClosed) c.add(v);
      } catch (e, st) {
        if (!c.isClosed) c.addError(e, st);
      }
    } while (dirty && !c.isClosed);
    busy = false;
  }

  c = StreamController<T>(
    onListen: () => sub = ticks.listen((_) => go(), onError: (_) {}),
    onPause: () => sub?.pause(),
    onResume: () => sub?.resume(),
    onCancel: () => sub?.cancel(),
  );
  return c.stream;
}

/// The titles of [kind] Home shows: its row and the hero's first pick.
///
/// UI-076: one page of the core's list, in the order of the section, not
/// all of it: five thousand films held the main thread for a tenth of a
/// second before the first frame. With servers of the user ([family]) the
/// whole list is needed: their titles are compared with it.
///
/// `total` is how many there are in all, whatever was read of them (DSN-065).
Stream<LibraryPage> homeTitles(
  Library lib,
  ItemKind kind,
  ServerFamily? family,
) {
  Stream<LibraryPage> all() =>
      (kind == ItemKind.show ? lib.shows() : lib.movies()).map(
        (l) => LibraryPage(items: l, total: l.length, offset: 0),
      );
  if (lib is! RustLibrary) return all();
  return homePageOrAll(
    page: () => lib.watchQuery(LibraryQuery(kind), limit: HomeFeed.rowLimit),
    all: all,
    needsAll: () =>
        family != null && (family.active || family.titles(kind).isNotEmpty),
    changes: family,
  );
}

/// [page], or [all] from the moment [needsAll] says so ([changes] tells
/// when to ask).
@visibleForTesting
Stream<T> homePageOrAll<T>({
  required Stream<T> Function() page,
  required Stream<T> Function() all,
  required bool Function() needsAll,
  required Listenable? changes,
}) => Stream.multi((c) {
  bool? whole;
  StreamSubscription<T>? sub;
  void follow() {
    final now = needsAll();
    if (now == whole) return;
    whole = now;
    unawaited(sub?.cancel());
    sub = (now ? all : page)().listen(c.add, onError: c.addError);
  }

  follow();
  changes?.addListener(follow);
  c.onCancel = () {
    changes?.removeListener(follow);
    return sub?.cancel();
  };
});

/// The latest list of each stream, concatenated, from the first list of the
/// first stream on (UI-076: Home waits for the library, not only for Twitch);
/// another stream that has not
/// emitted yet counts as empty.
Stream<List<T>> combineLatestLists<T>(List<Stream<List<T>>> streams) {
  if (streams.length == 1) return streams.single.map((l) => [...l]);
  late StreamController<List<T>> c;
  final latest = List<List<T>>.filled(streams.length, const []);
  var firstRead = false;
  final subs = <StreamSubscription<List<T>>>[];
  c = StreamController<List<T>>(
    onListen: () {
      for (var i = 0; i < streams.length; i++) {
        subs.add(
          streams[i].listen(
            (v) {
              latest[i] = v;
              if (i == 0) firstRead = true;
              if (firstRead) c.add([for (final l in latest) ...l]);
            },
            onError: (Object e, StackTrace s) {
              if (i == 0) firstRead = true;
              c.addError(e, s);
            },
          ),
        );
      }
    },
    onPause: () {
      for (final s in subs) {
        s.pause();
      }
    },
    onResume: () {
      for (final s in subs) {
        s.resume();
      }
    },
    onCancel: () => Future.wait([for (final s in subs) s.cancel()]),
  );
  return c.stream;
}

Future<T> _safe<T>(Future<T> Function() f, T fallback) async {
  try {
    return await f();
  } catch (_) {
    return fallback;
  }
}

/// Home rows on the Rust core (LIB-009).
class RustHomeCatalog implements HomeCatalog {
  RustHomeCatalog(this.library);

  final RustLibrary library;

  static const _added = LibrarySort(field: SortField.added, descending: true);

  @override
  Future<List<String>> topGenres(int count) async {
    final counts = <String, (String, int)>{};
    for (final kind in const [ItemKind.movie, ItemKind.show]) {
      for (final g in (await library.facets(kind)).genres) {
        final key = g.value.toLowerCase();
        final (name, n) = counts[key] ?? (g.value, 0);
        counts[key] = (name, n + g.count);
      }
    }
    final sorted = counts.values.toList()
      ..sort((a, b) {
        final c = b.$2.compareTo(a.$2);
        return c != 0 ? c : a.$1.compareTo(b.$1);
      });
    return [for (final (name, _) in sorted.take(count)) name];
  }

  @override
  Future<List<LibraryItem>> genreItems(String genre, int limit) async {
    final items = <LibraryItem>[];
    for (final kind in const [ItemKind.movie, ItemKind.show]) {
      final page = await library.query(
        LibraryQuery(
          kind,
          filter: LibraryFilter(genres: [genre]),
          sort: _added,
        ),
        limit: limit,
      );
      items.addAll(page.items);
    }
    return newestFirst(items).take(limit).toList();
  }

  @override
  Future<List<(SmartShelf, List<LibraryItem>)>> pinnedShelves(
    int limit, {
    bool watchedLast = false,
  }) async => [
    for (final s in await library.shelves(pinnedOnly: true))
      (
        s,
        (watchedLast
                ? await library.query(
                    s.query.withWatchedLast(true),
                    limit: limit,
                  )
                : await library.shelfItems(s.id, limit: limit))
            .items,
      ),
  ];

  @override
  Future<List<LibraryItem>> recentlyAdded(ItemKind kind, int limit) async =>
      (await library.query(
        LibraryQuery(kind, sort: _added),
        limit: limit,
      )).items;

  @override
  Future<List<LibraryItem>> recentlyWatchedShows(int limit) async =>
      (await library.query(
        const LibraryQuery(
          ItemKind.show,
          filter: LibraryFilter(watched: {WatchState.inProgress}),
          sort: LibrarySort(field: SortField.lastWatched, descending: true),
        ),
        limit: limit,
      )).items;
}

/// Home rows on a library without LIB-009 queries (the v0 fallback):
/// recently added only.
class BasicHomeCatalog implements HomeCatalog {
  BasicHomeCatalog(this.library);

  final Library library;

  @override
  Future<List<String>> topGenres(int count) async => const [];

  @override
  Future<List<LibraryItem>> genreItems(String genre, int limit) async =>
      const [];

  @override
  Future<List<(SmartShelf, List<LibraryItem>)>> pinnedShelves(
    int limit, {
    bool watchedLast = false,
  }) async => const [];

  @override
  Future<List<LibraryItem>> recentlyAdded(ItemKind kind, int limit) =>
      library.recentlyAdded(kind: kind, limit: limit).first;

  @override
  Future<List<LibraryItem>> recentlyWatchedShows(int limit) async => const [];
}

/// [items] by [LibraryItem.addedAt], newest first (stable; unknown last).
List<LibraryItem> newestFirst(Iterable<LibraryItem> items) {
  final list = items.toList();
  final order = {for (var i = 0; i < list.length; i++) list[i].id: i};
  list.sort((a, b) {
    final x = a.addedAt, y = b.addedAt;
    if (x != null && y != null && x != y) return y.compareTo(x);
    if (x == null && y != null) return 1;
    if (x != null && y == null) return -1;
    return order[a.id]!.compareTo(order[b.id]!);
  });
  return list;
}

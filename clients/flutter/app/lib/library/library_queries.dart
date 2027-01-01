// SPDX-License-Identifier: MPL-2.0
//
// What the library grid (UI-008) asks the library: pages of a filtered and
// sorted query, the alphabet index, facets for filter chips, per-view
// preferences and watch badges. On the Rust core these are LIB-009 queries
// ([RustLibraryQueries]); the v0 fallback and the demo library answer them
// in memory ([MemoryLibraryQueries]), the v0 one without filters.

import 'dart:async';

import 'package:pa_library/pa_library.dart'
    show
        AlphabetEntry,
        FacetCount,
        LibraryFacets,
        LibraryFilter,
        LibraryPage,
        LibraryQuery,
        LibrarySort,
        SortField,
        ViewPrefs,
        WatchState;

import '../integration/library.dart';

export 'package:pa_library/pa_library.dart'
    show
        AlphabetEntry,
        FacetCount,
        HdrFilter,
        LibraryFacets,
        LibraryFilter,
        LibraryPage,
        LibraryQuery,
        LibrarySort,
        SortField,
        VideoResolution,
        ViewPrefs,
        WatchState;

/// Watch badge of a movie or show.
class ItemBadge {
  const ItemBadge(this.state, [this.progress]);

  final WatchState state;

  /// 0..1 for a movie in progress, when the position is known.
  final double? progress;

  @override
  bool operator ==(Object other) =>
      other is ItemBadge && other.state == state && other.progress == progress;

  @override
  int get hashCode => Object.hash(state, progress);
}

/// Library queries for the grid.
abstract class LibraryQueries {
  /// Queries for [library]: LIB-009 on the Rust core, the library's own
  /// ([LibraryQueriesProvider], the demo library) or in memory without
  /// filters (the v0 fallback).
  factory LibraryQueries.forLibrary(Library library) => switch (library) {
    RustLibrary() => RustLibraryQueries(library),
    LibraryQueriesProvider(:final queries) => queries,
    // The v0 grid listed the newest titles first.
    _ => MemoryLibraryQueries(library, defaultSort: recentlyAddedFirst),
  };

  /// Whether filters (and facets) are available; the v0 fallback has none.
  bool get supportsFilters;

  /// One page of [query].
  Future<LibraryPage> query(
    LibraryQuery query, {
    int offset = 0,
    int limit = 100,
  });

  /// [query] now and after every library change.
  Stream<LibraryPage> watchQuery(
    LibraryQuery query, {
    int offset = 0,
    int limit = 100,
  });

  /// Alphabet index of [query] in title order.
  Future<List<AlphabetEntry>> alphabetIndex(LibraryQuery query);

  /// What the titles of [kind] are sorted by in [field], by item id, where the
  /// item itself does not say it: when it was watched last (milliseconds), its
  /// stars. Titles without the value are left out.
  Future<Map<String, int>> sortValues(ItemKind kind, SortField field);

  /// Filter values for chips; null without filters.
  Future<LibraryFacets?> facets(ItemKind kind);

  Future<ViewPrefs> viewPrefs(String view);
  Future<void> setViewPrefs(ViewPrefs prefs);

  /// Watch badges of movies or shows by item id, now and after changes.
  /// Items without an entry are unwatched.
  Stream<Map<String, ItemBadge>> badges(ItemKind kind);

  /// Ids of the fully watched movies or shows, now and after changes
  /// (UI-068): the watched part of [badges] alone, without the in-progress
  /// lists and positions, for the cards of every grid and row.
  Stream<Set<String>> watchedIds(ItemKind kind);
}

/// The fully watched ids of [badges].
Set<String> watchedIdsOf(Map<String, ItemBadge> badges) => {
  for (final e in badges.entries)
    if (e.value.state == WatchState.watched) e.key,
};

/// A library that answers [LibraryQueries] itself (the demo library).
abstract interface class LibraryQueriesProvider {
  LibraryQueries get queries;
}

/// Newest titles first: the default of the in-memory views (demo, v0).
const recentlyAddedFirst = LibrarySort(
  field: SortField.added,
  descending: true,
);

/// Latest values of [a] and [b], once both have one. Each listener gets its
/// own pair, as often as [a] and [b] themselves may be listened to.
Stream<R> combineLatest2<A, B, R>(
  Stream<A> a,
  Stream<B> b,
  R Function(A, B) combine,
) => Stream.multi((c) {
  A? va;
  B? vb;
  var hasA = false, hasB = false;
  void emit() {
    if (hasA && hasB) c.add(combine(va as A, vb as B));
  }

  final sa = a.listen((v) {
    va = v;
    hasA = true;
    emit();
  }, onError: c.addError);
  final sb = b.listen((v) {
    vb = v;
    hasB = true;
    emit();
  }, onError: c.addError);
  // A future of its own, as a widget test cannot wait for the root zone's.
  c.onCancel = () async {
    unawaited(sa.cancel());
    unawaited(sb.cancel());
  };
});

/// Badges from "Continue watching": in-progress movies with their position,
/// shows with an episode in progress (the v0 library knows no more).
Stream<Map<String, ItemBadge>> continueWatchingBadges(Library library) =>
    library.continueWatching().map(
      (rows) => {
        for (final (item, p) in rows)
          if (item.showId case final show?)
            show: const ItemBadge(WatchState.inProgress)
          else
            item.id: ItemBadge(WatchState.inProgress, p.fraction),
      },
    );

/// LIB-009 queries of the Rust core.
class RustLibraryQueries implements LibraryQueries {
  RustLibraryQueries(this.library);

  final RustLibrary library;

  /// Upper bound of the watched / in-progress id lists behind the badges.
  static const badgeLimit = 100000;

  @override
  bool get supportsFilters => true;

  @override
  Future<LibraryPage> query(
    LibraryQuery query, {
    int offset = 0,
    int limit = 100,
  }) => library.query(query, offset: offset, limit: limit);

  @override
  Stream<LibraryPage> watchQuery(
    LibraryQuery query, {
    int offset = 0,
    int limit = 100,
  }) => library.watchQuery(query, offset: offset, limit: limit);

  @override
  Future<List<AlphabetEntry>> alphabetIndex(LibraryQuery query) =>
      library.alphabetIndex(query);

  @override
  Future<Map<String, int>> sortValues(ItemKind kind, SortField field) =>
      library.sortValues(kind, field);

  @override
  Future<LibraryFacets?> facets(ItemKind kind) => library.facets(kind);

  @override
  Future<ViewPrefs> viewPrefs(String view) => library.viewPrefs(view);

  @override
  Future<void> setViewPrefs(ViewPrefs prefs) => library.setViewPrefs(prefs);

  Stream<Set<String>> _ids(ItemKind kind, WatchState s) => library
      .watchQuery(
        LibraryQuery(kind, filter: LibraryFilter(watched: {s})),
        limit: badgeLimit,
      )
      .map((p) => {for (final i in p.items) i.id});

  @override
  Stream<Set<String>> watchedIds(ItemKind kind) =>
      _ids(kind, WatchState.watched);

  @override
  Stream<Map<String, ItemBadge>> badges(ItemKind kind) {
    final states = combineLatest2(
      _ids(kind, WatchState.watched),
      _ids(kind, WatchState.inProgress),
      (w, p) => (w, p),
    );
    return combineLatest2(states, continueWatchingBadges(library), (s, cw) {
      final (watched, inProgress) = s;
      return {
        for (final id in inProgress)
          id: cw[id] ?? const ItemBadge(WatchState.inProgress),
        for (final id in watched) id: const ItemBadge(WatchState.watched),
      };
    });
  }
}

/// Queries answered in memory from [Library.movies] / [Library.shows]: the
/// v0 fallback (no filters) and the demo library.
class MemoryLibraryQueries implements LibraryQueries {
  MemoryLibraryQueries(
    this.library, {
    this.supportsFilters = false,
    this.genresOf,
    this.peopleOf,
    this.isFavorite,
    this.badgeSource,
    this.defaultSort = const LibrarySort(),
  });

  final Library library;

  @override
  final bool supportsFilters;

  /// Genres of an item (filters and facets).
  final List<String> Function(LibraryItem item)? genresOf;

  /// Names of the people of an item, for [LibraryFilter.people].
  final Iterable<String> Function(LibraryItem item)? peopleOf;

  /// For [LibraryFilter.favorites].
  final bool Function(LibraryItem item)? isFavorite;

  /// Sort of a view without saved preferences.
  final LibrarySort defaultSort;

  /// Watch badges by kind; default: from "Continue watching".
  final Stream<Map<String, ItemBadge>> Function(ItemKind kind)? badgeSource;

  final _prefs = <String, ViewPrefs>{};

  // The last sorted result, reused by the pages of one query.
  (LibraryQuery, List<LibraryItem>, Map<String, ItemBadge>, List<LibraryItem>)?
  _cache;

  Stream<List<LibraryItem>> _items(ItemKind kind) =>
      kind == ItemKind.show ? library.shows() : library.movies();

  @override
  Stream<Map<String, ItemBadge>> badges(ItemKind kind) =>
      badgeSource?.call(kind) ?? continueWatchingBadges(library);

  @override
  Stream<Set<String>> watchedIds(ItemKind kind) =>
      badges(kind).map(watchedIdsOf);

  // Items and badges per kind, kept up to date while the queries live, so
  // every page query reads the latest state without a new subscription.
  final _hot = <ItemKind, _HotState>{};

  _HotState _hotFor(ItemKind kind) => _hot.putIfAbsent(kind, () {
    final h = _HotState();
    h.sub = combineLatest2(_items(kind), badges(kind), (i, b) => (i, b)).listen(
      h.set,
      onError: (Object e, StackTrace s) {
        // Nothing was read yet: the next question reads anew.
        if (h.value == null) {
          if (identical(_hot[kind], h)) _hot.remove(kind);
          unawaited(h.sub?.cancel());
        }
        h.fail(e, s);
      },
    );
    return h;
  });

  Future<(List<LibraryItem>, Map<String, ItemBadge>)> _current(ItemKind kind) {
    final h = _hotFor(kind);
    final v = h.value;
    if (v != null) return Future.value(v);
    final c = Completer<(List<LibraryItem>, Map<String, ItemBadge>)>();
    h.waiters.add(c);
    return c.future;
  }

  Stream<(List<LibraryItem>, Map<String, ItemBadge>)> _state(ItemKind kind) =>
      Stream.multi((c) {
        final h = _hotFor(kind);
        final v = h.value;
        if (v != null) c.add(v);
        final s = h.changes.stream.listen(c.add, onError: c.addError);
        c.onCancel = s.cancel;
      });

  List<LibraryItem> _apply(
    LibraryQuery q,
    List<LibraryItem> all,
    Map<String, ItemBadge> badges,
  ) {
    final c = _cache;
    if (c != null &&
        c.$1 == q &&
        identical(c.$2, all) &&
        identical(c.$3, badges)) {
      return c.$4;
    }
    final out = applyQuery(
      q,
      all,
      badges,
      genresOf: genresOf,
      peopleOf: peopleOf,
      isFavorite: isFavorite,
    );
    _cache = (q, all, badges, out);
    return out;
  }

  LibraryPage _page(List<LibraryItem> items, int offset, int limit) {
    final start = offset.clamp(0, items.length);
    final end = (start + limit).clamp(start, items.length);
    return LibraryPage(
      items: items.sublist(start, end),
      total: items.length,
      offset: start,
    );
  }

  @override
  Future<LibraryPage> query(
    LibraryQuery query, {
    int offset = 0,
    int limit = 100,
  }) async {
    final (all, b) = await _current(query.kind);
    return _page(_apply(query, all, b), offset, limit);
  }

  @override
  Stream<LibraryPage> watchQuery(
    LibraryQuery query, {
    int offset = 0,
    int limit = 100,
  }) =>
      _state(query.kind)
          .map((s) => _page(_apply(query, s.$1, s.$2), offset, limit));

  // It sorts by neither.
  @override
  Future<Map<String, int>> sortValues(ItemKind kind, SortField field) async =>
      const {};

  @override
  Future<List<AlphabetEntry>> alphabetIndex(LibraryQuery query) async {
    final (all, b) = await _current(query.kind);
    final byTitle = LibraryQuery(
      query.kind,
      filter: query.filter,
      sort: LibrarySort(
        descending:
            query.sort.field == SortField.title && query.sort.descending,
      ),
    );
    final index = alphabetOf(_apply(byTitle, all, b));
    if (!query.watchedLast) return index;
    return regroupedAlphabet(
      index,
      _apply(byTitle.withWatchedLast(true), all, b),
    );
  }

  @override
  Future<LibraryFacets?> facets(ItemKind kind) async {
    if (!supportsFilters) return null;
    final (all, _) = await _current(kind);
    final genres = <String, int>{};
    int? yMin, yMax;
    final decades = <int>{};
    for (final i in all) {
      for (final g in genresOf?.call(i) ?? const <String>[]) {
        genres[g] = (genres[g] ?? 0) + 1;
      }
      if (i.year case final y?) {
        if (yMin == null || y < yMin) yMin = y;
        if (yMax == null || y > yMax) yMax = y;
        decades.add(y ~/ 10 * 10);
      }
    }
    final g = genres.entries.toList()
      ..sort((a, b) => a.key.toLowerCase().compareTo(b.key.toLowerCase()));
    return LibraryFacets(
      genres: [for (final e in g) FacetCount(e.key, e.value)],
      yearMin: yMin,
      yearMax: yMax,
      decades: decades.toList()..sort((a, b) => b.compareTo(a)),
      resolutions: const [],
      hdr: const [],
      audioFormats: const [],
      audioLanguages: const [],
      sources: const [],
    );
  }

  @override
  Future<ViewPrefs> viewPrefs(String view) async =>
      _prefs[view] ??
      // Folders of the file browser (UI-006) list by name, as on the core.
      ViewPrefs(
        view,
        sort: view.startsWith('folder:') ? const LibrarySort() : defaultSort,
      );

  @override
  Future<void> setViewPrefs(ViewPrefs prefs) async =>
      _prefs[prefs.view] = prefs;
}

class _HotState {
  (List<LibraryItem>, Map<String, ItemBadge>)? value;
  final waiters = <Completer<(List<LibraryItem>, Map<String, ItemBadge>)>>[];
  final changes =
      StreamController<(List<LibraryItem>, Map<String, ItemBadge>)>.broadcast(
        sync: true,
      );
  StreamSubscription<Object?>? sub;

  void set((List<LibraryItem>, Map<String, ItemBadge>) v) {
    value = v;
    for (final w in waiters) {
      w.complete(v);
    }
    waiters.clear();
    changes.add(v);
  }

  void fail(Object error, StackTrace stack) {
    for (final w in waiters) {
      w.completeError(error, stack);
    }
    waiters.clear();
    if (changes.hasListener) changes.addError(error, stack);
  }
}

/// [query] over [all] in memory: genre, year and watch filters (file
/// filters match nothing here), then the sort. Missing values sort last in
/// both directions; ties go by title A→Z, as on the core.
List<LibraryItem> applyQuery(
  LibraryQuery query,
  List<LibraryItem> all,
  Map<String, ItemBadge> badges, {
  List<String> Function(LibraryItem item)? genresOf,
  Iterable<String> Function(LibraryItem item)? peopleOf,
  bool Function(LibraryItem item)? isFavorite,
}) {
  final f = query.filter;
  final genres = {for (final g in f.genres) g.toLowerCase()};
  final fileFilter =
      f.resolutions.isNotEmpty ||
      f.hdr.isNotEmpty ||
      f.audioFormats.isNotEmpty ||
      f.audioLanguages.isNotEmpty ||
      f.sources.isNotEmpty;
  final items = [
    for (final i in all)
      if (!fileFilter &&
          (!f.favorites || (isFavorite?.call(i) ?? false)) &&
          (f.people.isEmpty ||
              (peopleOf?.call(i) ?? const <String>[]).any(f.people.contains)) &&
          (genres.isEmpty ||
              (genresOf?.call(i) ?? const <String>[]).any(
                (g) => genres.contains(g.toLowerCase()),
              )) &&
          (f.yearMin == null || (i.year != null && i.year! >= f.yearMin!)) &&
          (f.yearMax == null || (i.year != null && i.year! <= f.yearMax!)) &&
          (f.watched.isEmpty ||
              f.watched.contains(badges[i.id]?.state ?? WatchState.unwatched)))
        i,
  ];
  final s = query.sort;
  final keys = <String, String>{};
  String titleKey(LibraryItem i) =>
      keys.putIfAbsent(i.title, () => titleSortKey(i.title));
  int byTitle(LibraryItem a, LibraryItem b) =>
      titleKey(a).compareTo(titleKey(b));
  int? key(LibraryItem i) => switch (s.field) {
    SortField.title => null,
    SortField.year => i.year,
    SortField.added => i.addedAt?.millisecondsSinceEpoch,
    SortField.duration => i.durationMs,
    // Play times are not kept in memory: by title.
    SortField.lastWatched => null,
    // Ratings (LIB-022) live in the core only.
    SortField.userRating => null,
  };
  items.sort((a, b) {
    if (s.field == SortField.title) {
      return s.descending ? byTitle(b, a) : byTitle(a, b);
    }
    final ka = key(a), kb = key(b);
    if (ka == null || kb == null) {
      if (ka != null) return -1;
      if (kb != null) return 1;
      return byTitle(a, b);
    }
    final c = s.descending ? kb.compareTo(ka) : ka.compareTo(kb);
    return c != 0 ? c : byTitle(a, b);
  });
  if (!query.watchedLast) return items;
  return watchedAfter(items, (i) => badges[i.id]?.state == WatchState.watched);
}

/// [items] with those [watched] after the others, both groups in their
/// order (UI-069).
List<LibraryItem> watchedAfter(
  List<LibraryItem> items,
  bool Function(LibraryItem item) watched,
) {
  final rest = <LibraryItem>[], seen = <LibraryItem>[];
  for (final i in items) {
    (watched(i) ? seen : rest).add(i);
  }
  return seen.isEmpty ? items : [...rest, ...seen];
}

/// [byTitle] index letters with their offsets in [grouped], the same items
/// with the watched ones last (UI-069): a letter jumps to its first title.
List<AlphabetEntry> regroupedAlphabet(
  List<AlphabetEntry> byTitle,
  List<LibraryItem> grouped,
) {
  final first = <String, int>{};
  for (var i = 0; i < grouped.length; i++) {
    first.putIfAbsent(indexLetter(grouped[i].title), () => i);
  }
  return [
    for (final e in byTitle)
      AlphabetEntry(
        letter: e.letter,
        offset: first[e.letter] ?? e.offset,
        count: e.count,
      ),
  ];
}

/// Letters whose code is after `я`, with the letter they follow in the
/// alphabet and a mark above all others.
const _lateLetters = {
  'ґ': 'г\u{10FFFE}', // l10n-ignore
  'є': 'е\u{10FFFE}', // l10n-ignore
  'і': 'и\u{10FFFE}', // l10n-ignore
  'ї': 'и\u{10FFFF}', // l10n-ignore
  'ў': 'у\u{10FFFE}', // l10n-ignore
};
final _late = RegExp('[${_lateLetters.keys.join()}]');
final _lead = RegExp(r'^[^\p{L}\p{N}]+', unicode: true);
final _article = RegExp('^(?:the|a|an) ');
final _digits = RegExp('[0-9]+');

/// The key titles are sorted by, the same rules as `sort_key` of the core
/// (BUG-621): no case, `ё` as `е`, no leading punctuation and English
/// article, numbers by value, Ukrainian letters in their places.
String titleSortKey(String title) {
  final lower = title.replaceFirst(_lead, '').toLowerCase();
  final bare = lower.replaceFirst(_article, '').replaceFirst(_lead, '');
  return nameSortKey(bare.isEmpty || !_article.hasMatch(lower) ? lower : bare);
}

/// [titleSortKey] for the names of files and folders: nothing is skipped.
String nameSortKey(String name) => name
    .toLowerCase()
    .replaceAll('ё', 'е') // l10n-ignore
    .replaceAllMapped(
      _digits,
      (m) => m[0]!.replaceFirst(RegExp('^0+'), '').padLeft(10, '0'),
    )
    .replaceAllMapped(_late, (m) => _lateLetters[m[0]]!);

/// Orders two names of files or folders by their [nameSortKey].
int compareNames(String a, String b) =>
    nameSortKey(a).compareTo(nameSortKey(b));

/// Index letter of a title: the first letter of its [titleSortKey]
/// upper-cased, `#` for digits and symbols.
String indexLetter(String title) {
  final key = titleSortKey(title);
  if (key.isEmpty) return '#';
  for (final e in _lateLetters.entries) {
    if (key.startsWith(e.value)) return e.key.toUpperCase();
  }
  final c = String.fromCharCode(key.runes.first);
  return c.toUpperCase() == c ? '#' : c.toUpperCase();
}

/// Alphabet index of a title-sorted list.
List<AlphabetEntry> alphabetOf(List<LibraryItem> byTitle) {
  final out = <AlphabetEntry>[];
  String? letter;
  var start = 0;
  for (var i = 0; i <= byTitle.length; i++) {
    final l = i < byTitle.length ? indexLetter(byTitle[i].title) : null;
    if (l == letter) continue;
    if (letter != null) {
      out.add(AlphabetEntry(letter: letter, offset: start, count: i - start));
    }
    letter = l;
    start = i;
  }
  return out;
}

/// A grid of fewer titles is a few swipes long and has no letter index.
const kAlphabetFrom = 20;

/// Scripts with a sign for every word or syllable: each title has its own.
final _signs = RegExp(
  r'[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}]',
  unicode: true,
);

/// [index] as the strip beside the grid shows it: the letters that lead
/// somewhere, each once, in the order of the grid; empty when it is of no
/// use. Titles in signs share the first of them.
List<AlphabetEntry> usefulAlphabet(List<AlphabetEntry> index) {
  final total = index.fold(0, (n, e) => n + e.count);
  if (total < kAlphabetFrom) return const [];
  final entries = [
    for (final e in index)
      if (e.count > 0 && e.offset < total) e,
  ]..sort((a, b) => a.offset.compareTo(b.offset));
  final seen = <String>{};
  final out = [
    for (final e in entries)
      if (seen.add(_signs.hasMatch(e.letter) ? '' : e.letter)) e,
  ];
  return out.length > 1 ? out : const [];
}

/// The episodes of [show] in its order, with progress.
Future<ShowEpisodes> episodesOf(Library library, String show) async {
  if (library case final LibraryEpisodes l) return l.showEpisodes(show).first;
  final items = await library.episodes(show).first;
  return orderEpisodes(
    items,
    progress: {for (final i in items) i.id: ?await library.progress(i.id)},
  );
}

// SPDX-License-Identifier: MPL-2.0
//
// In-memory implementation of the pa_library `Library` interface for the demo
// mode, screenshots and widget tests.
//
// * `FakeLibrary()` starts empty (onboarding is shown); a scan "finds" the
//   demo library so the whole flow can be tried without media files.
// * `FakeLibrary.demo()` starts with the demo library
//   (`--dart-define=KINOLUNE_DEMO=true`).

import 'dart:async';
import 'dart:typed_data' show Uint8List;

import 'package:pa_library/pa_library.dart'
    show
        DeleteEntry,
        DeleteReason,
        DeleteReport,
        LibraryMediaDelete,
        LibraryWatchMarks,
        MediaDeleteError,
        MediaDeleteException,
        WatchMarkState;

import '../integration/library.dart';
import '../library/library_queries.dart';
import '../sources/source_browser.dart' show LibraryLooseFiles;
import 'demo_data.dart';
import 'open_films.dart' show openFilmDetails;
import 'fake_online_subtitles.dart';

class FakeLibrary
    with FakeOnlineSubtitles
    implements
        Library,
        LibraryQueriesProvider,
        LibraryLists,
        LibraryDetails,
        LibraryTitleFrames,
        LibraryMusic,
        LibraryMusicMetadata,
        LibraryPeople,
        LibraryEpisodes,
        LibraryLooseFiles,
        LibraryAutoRecognition,
        LibraryContentKinds,
        LibraryTrailers,
        LibraryAchievements,
        LibraryAudiobooks,
        LibraryWatchMarks,
        LibraryMediaDelete,
        LibraryAiring,
        LibraryFranchises {
  FakeLibrary({
    this.scanStepDelay = const Duration(milliseconds: 60),
    bool openFilms = false,
  }) {
    _openFilms = openFilms;
  }

  /// A library of exactly [items] (tests: large grids), with [progress] and
  /// the [versions] of items that have several (LIB-010; the first one
  /// plays by default).
  FakeLibrary.items(
    List<LibraryItem> items, {
    List<Progress> progress = const [],
    Map<String, List<MediaVersion>> versions = const {},
    Map<String, ItemDetails> details = const {},
    Map<String, (int, int)> anidb = const {},
    this.scanStepDelay = Duration.zero,
  }) {
    _versions.addAll(versions);
    _details.addAll(details);
    _anidb.addAll(anidb);
    _sources.add(
      const MediaSource(
        id: 'src-demo',
        kind: SourceKind.localFolder,
        name: 'Demo library',
        path: '/media',
      ),
    );
    _items.value = List.of(items);
    _progress.value = {for (final p in progress) p.itemId: p};
  }

  /// The demo library; [openFilms] adds the open films (DOC-015).
  FakeLibrary.demo({
    this.scanStepDelay = const Duration(milliseconds: 60),
    bool openFilms = false,
  }) {
    _openFilms = openFilms;
    _sources.add(
      const MediaSource(
        id: 'src-demo',
        kind: SourceKind.localFolder,
        name: 'Demo library',
        path: '/media',
      ),
    );
    _load(buildDemoLibraryData(openFilms: openFilms));
    _demoDetails = true;
    // UI-009: a collection for the Detail screen's collection row.
    _collections['col-demo-coast'] = (
      demoCollectionName,
      [for (final id in demoCollectionIds) id],
    );
  }

  /// Files without an item for the file browser (UI-006): the demo's home
  /// videos and a disc image, which open in the player (or say why not).
  @override
  List<String> get looseFiles => _demoDetails ? demoLooseFiles : const [];

  /// Details of [FakeLibrary.items] by item id (UI-009).
  final Map<String, ItemDetails> _details = {};

  /// The demo library makes up details for every movie ([demoDetails]).
  bool _demoDetails = false;

  /// The demo library has the open films ([openFilmDetails]).
  bool _openFilms = false;

  @override
  Future<ItemDetails> details(String itemId) async {
    final item = _itemNow(itemId);
    return item == null
        ? _details[itemId] ?? ItemDetails.empty
        : _detailsNow(item);
  }

  @override
  Future<List<LibraryPerson>> people(String text, {int limit = 20}) async {
    final words = text.trim().toLowerCase().split(' ');
    if (text.trim().length < 2) return const [];
    final found = <String, LibraryPerson>{};
    for (final i in _items.value) {
      if (i.kind != ItemKind.movie && i.kind != ItemKind.show) continue;
      for (final c in {
        for (final c in _detailsNow(i).credits) c.name: c,
      }.values) {
        final name = c.name.toLowerCase().split(' ');
        if (!words.every((w) => name.any((n) => n.startsWith(w)))) continue;
        final was = found[c.name];
        found[c.name] = LibraryPerson(
          name: c.name,
          photoUrl: was?.photoUrl ?? c.photoUrl,
          titles: (was?.titles ?? 0) + 1,
          acts: (was?.acts ?? 0) + (c.crew ? 0 : 1),
        );
      }
    }
    return (found.values.toList()..sort((a, b) => b.titles.compareTo(a.titles)))
        .take(limit)
        .toList();
  }

  ItemDetails _detailsNow(LibraryItem item) {
    final own = _details[item.id];
    if (own != null) return own;
    if (_demoDetails) {
      if (openFilmDetails(item) case final open?) return open;
      return switch (item.kind) {
        ItemKind.movie => demoDetails(item, genres: demoGenres(item)),
        ItemKind.show => demoShowDetails(item, genres: demoGenres(item)),
        ItemKind.episode => demoEpisodeDetails(item),
        ItemKind.track => ItemDetails.empty,
      };
    }
    return ItemDetails.empty;
  }

  /// META-043: frames of titles without a poster by item id.
  final titleFrames = <String, Uint8List>{};

  @override
  Future<Uint8List?> titleFrame(String itemId) async => titleFrames[itemId];

  // ---------------------------------------------------------------------
  // trailers (UI-036)

  /// Internet trailers (TMDB videos) by item id, for tests.
  final Map<String, Trailer> onlineTrailers = {};

  /// Every [trailer] call: (item id, internet allowed).
  final List<(String, bool)> trailerRequests = [];

  /// Like the core: an own trailer file, else the server's, else (with
  /// [internet]) [onlineTrailers].
  @override
  Future<Trailer?> trailer(
    String itemId, {
    required String uiLanguage,
    required bool internet,
    String? serverUrl,
    String? language,
  }) async {
    trailerRequests.add((itemId, internet));
    final extras = (await details(itemId)).extras;
    final own =
        extras.where((e) => e.kind == MediaExtraKind.trailer).firstOrNull ??
        extras.where((e) => e.kind == MediaExtraKind.teaser).firstOrNull;
    if (own != null) {
      return Trailer(source: TrailerSource.file, extra: own, name: own.title);
    }
    if (serverUrl != null) {
      return Trailer(source: TrailerSource.server, url: serverUrl);
    }
    if (!internet) return null;
    final online = _onlineOf(itemId);
    return (language == null
            ? null
            : online.where((t) => t.language == language).firstOrNull) ??
        online.firstOrNull;
  }

  List<Trailer> _onlineOf(String itemId) => [
    ?onlineTrailers[itemId],
    ...?nextTrailers[itemId],
  ].where((t) => !refusedTrailers.contains(t.videoKey)).toList();

  @override
  Future<List<String>> trailerLanguages(
    String itemId, {
    required String uiLanguage,
  }) async => {for (final t in _onlineOf(itemId)) ?t.language}.toList();

  /// What comes after [onlineTrailers] when that one is refused or another
  /// language is chosen; for tests.
  final Map<String, List<Trailer>> nextTrailers = {};

  /// Video ids of every [refuseTrailer] call.
  final List<String?> refusedTrailers = [];

  @override
  Future<void> refuseTrailer(Trailer trailer) async =>
      refusedTrailers.add(trailer.videoKey);

  /// What each [prepareTrailers] call answers, then 0; for tests.
  final List<int> trailerBatches = [];

  /// Languages [prepareTrailers] was called with.
  final List<String> preparedLanguages = [];

  @override
  Future<int> prepareTrailers({
    required String uiLanguage,
    int limit = 40,
  }) async {
    preparedLanguages.add(uiLanguage);
    return trailerBatches.isEmpty ? 0 : trailerBatches.removeAt(0);
  }

  // ---------------------------------------------------------------------
  // episode orders (UI-010)

  /// AniDB (entry, episode) by episode id: [FakeLibrary.items] `anidb`,
  /// the demo library's [demoAnidbOrder].
  final Map<String, (int, int)> _anidb = {};
  final Map<String, EpisodeOrder> _episodeOrders = {};
  final _orderVersion = _Live<int>(0);

  /// The stored episode order of [showId] (tests).
  EpisodeOrder? storedEpisodeOrder(String showId) => _episodeOrders[showId];

  @override
  Stream<ShowEpisodes> showEpisodes(String showId, {EpisodeOrder? order}) =>
      combineLatest2(
        _items.stream,
        combineLatest2(_progress.stream, _orderVersion.stream, (p, _) => p),
        (items, progress) => orderEpisodes(
          [
            for (final i in items)
              if (i.kind == ItemKind.episode && i.showId == showId) i,
          ],
          order: order ?? _episodeOrders[showId] ?? EpisodeOrder.tmdb,
          progress: progress,
          anidb: {..._anidb, if (_demoDetails) ...demoAnidbOrder(showId)},
        ),
      );

  @override
  Future<void> setEpisodeOrder(String showId, EpisodeOrder order) async {
    _episodeOrders[showId] = order;
    _orderVersion.value = _orderVersion.value + 1;
  }

  final Duration scanStepDelay;
  final List<MediaSource> _sources = [];
  final _items = _Live<List<LibraryItem>>(const []);
  final _progress = _Live<Map<String, Progress>>(const {});
  String? _tmdbApiKey;
  int _nextId = 1;

  void _load(DemoLibraryData d) {
    _items.value = [...d.movies, ...d.shows, ...d.episodes, ...d.tracks];
    _progress.value = {for (final p in d.progress) p.itemId: p};
  }

  @override
  Future<List<MediaSource>> sources() async => List.unmodifiable(_sources);

  @override
  Future<MediaSource> addSource(MediaSource s) async {
    final src = s.id.isEmpty ? s.copyWith(id: 'src-${_nextId++}') : s;
    // An existing id updates the source, as in the real libraries.
    final i = _sources.indexWhere((x) => x.id == src.id);
    if (i >= 0) {
      _sources[i] = src;
    } else {
      _sources.add(src);
    }
    return src;
  }

  @override
  Future<void> removeSource(String id) async {
    _sources.removeWhere((s) => s.id == id);
    if (_sources.isEmpty) {
      _items.value = const [];
      _progress.value = const {};
    }
  }

  @override
  Stream<ScanProgress> scan({String? sourceId}) async* {
    if (_sources.isEmpty) {
      yield const ScanProgress(phase: ScanPhase.done, error: 'No sources');
      return;
    }
    yield ScanProgress(phase: ScanPhase.connecting, sourceId: sourceId);
    final data = buildDemoLibraryData(openFilms: _openFilms);
    final all = [...data.movies, ...data.episodes, ...data.tracks];
    final total = all.length;
    for (var i = 0; i < total; i += 7) {
      await Future<void>.delayed(scanStepDelay);
      yield ScanProgress(
        phase: ScanPhase.scanning,
        sourceId: sourceId,
        filesFound: total,
        processed: i,
        total: total,
        currentPath: all[i].filePath,
      );
    }
    _load(data);
    yield ScanProgress(
      phase: ScanPhase.done,
      sourceId: sourceId,
      filesFound: total,
      processed: total,
      total: total,
    );
  }

  /// Genres of the demo titles (the demo data has none): one or two from a
  /// fixed list, picked from the id.
  static List<String> demoGenres(LibraryItem item) {
    const genres = [
      'Drama', // l10n-ignore
      'Sci-Fi', // l10n-ignore
      'Comedy', // l10n-ignore
      'Thriller', // l10n-ignore
      'Adventure', // l10n-ignore
      'Mystery', // l10n-ignore
    ];
    var h = 0;
    for (final c in item.id.codeUnits) {
      h = (h * 31 + c) & 0x7fffffff;
    }
    final a = genres[h % genres.length];
    final b = genres[(h ~/ 7) % genres.length];
    return a == b ? [a] : [a, b];
  }

  @override
  late final LibraryQueries queries = MemoryLibraryQueries(
    this,
    supportsFilters: true,
    defaultSort: recentlyAddedFirst,
    genresOf: demoGenres,
    peopleOf: (i) => _detailsNow(i).credits.map((c) => c.name),
    isFavorite: (i) => _favorites.value.any((f) => f.$1 == i.id),
    badgeSource: badges,
  );

  /// Watch badges from the stored progress: a movie by its own, a show
  /// watched when all its episodes are, in progress when one is started.
  Stream<Map<String, ItemBadge>> badges(ItemKind kind) =>
      combineLatest2(_items.stream, _progress.stream, (items, progress) {
        final c = _badgeMaps[kind];
        if (c != null && identical(c.$1, items) && identical(c.$2, progress)) {
          return c.$3;
        }
        final out = _badgesOf(kind, items, progress);
        _badgeMaps[kind] = (items, progress, out);
        return out;
      });

  final _badgeMaps =
      <
        ItemKind,
        (List<LibraryItem>, Map<String, Progress>, Map<String, ItemBadge>)
      >{};

  static Map<String, ItemBadge> _badgesOf(
    ItemKind kind,
    List<LibraryItem> items,
    Map<String, Progress> progress,
  ) {
    final out = <String, ItemBadge>{};
    if (kind == ItemKind.show) {
      final episodes = <String, List<String>>{};
      for (final i in items) {
        if (i.kind == ItemKind.episode && i.showId != null) {
          (episodes[i.showId!] ??= []).add(i.id);
        }
      }
      for (final MapEntry(key: show, value: ids) in episodes.entries) {
        final ps = [for (final id in ids) progress[id]];
        if (ps.every((p) => p?.watched ?? false)) {
          out[show] = const ItemBadge(WatchState.watched);
        } else if (ps.any((p) => p != null && p.positionMs > 0)) {
          out[show] = const ItemBadge(WatchState.inProgress);
        }
      }
      return out;
    }
    for (final i in items) {
      if (i.kind != kind) continue;
      final p = progress[i.id];
      if (p == null) continue;
      if (p.watched || p.fraction > .95) {
        out[i.id] = const ItemBadge(WatchState.watched);
      } else if (p.fraction >= .02) {
        out[i.id] = ItemBadge(WatchState.inProgress, p.fraction);
      }
    }
    return out;
  }

  @override
  Future<void> setTmdbApiKey(String? key) async => _tmdbApiKey = key;

  @override
  Future<String?> tmdbApiKey() async => _tmdbApiKey;

  /// The last [setMetadataLanguage] value (tests).
  String? metadataLanguage;

  @override
  Future<void> setMetadataLanguage(String? language) async =>
      metadataLanguage = language;

  Stream<List<LibraryItem>> _ofKind(
    ItemKind kind, [
    bool Function(LibraryItem)? where,
  ]) => _items.stream.map(
    (all) => where == null
        ? _kindList(all, kind)
        : all.where((i) => i.kind == kind && where(i)).toList(),
  );

  // The same list for the same library state, so in-memory queries can
  // reuse their sorted result between pages.
  final _kindLists = <ItemKind, (List<LibraryItem>, List<LibraryItem>)>{};

  List<LibraryItem> _kindList(List<LibraryItem> all, ItemKind kind) {
    final c = _kindLists[kind];
    if (c != null && identical(c.$1, all)) return c.$2;
    final out = List<LibraryItem>.unmodifiable(
      all.where((i) => i.kind == kind),
    );
    _kindLists[kind] = (all, out);
    return out;
  }

  @override
  Stream<List<LibraryItem>> movies() => _ofKind(ItemKind.movie);

  @override
  Stream<List<LibraryItem>> shows() => _ofKind(ItemKind.show);

  @override
  Stream<List<LibraryItem>> episodes(String showId) =>
      _ofKind(ItemKind.episode, (i) => i.showId == showId).map(
        (l) => l
          ..sort(
            (a, b) => ((a.season ?? 0) * 1000 + (a.episode ?? 0)).compareTo(
              (b.season ?? 0) * 1000 + (b.episode ?? 0),
            ),
          ),
      );

  @override
  Stream<List<LibraryItem>> tracks() => _ofKind(ItemKind.track);

  @override
  Stream<List<LibraryItem>> recentlyAdded({
    ItemKind kind = ItemKind.movie,
    int limit = 20,
  }) => _ofKind(kind).map((l) => l.take(limit).toList());

  @override
  Future<LibraryItem?> item(String id) async {
    for (final i in _items.value) {
      if (i.id == id) return i;
    }
    return null;
  }

  @override
  Future<Progress?> progress(String itemId) async => _progress.value[itemId];

  @override
  Future<LibraryItem?> nextEpisode(String itemId) async {
    final current = await item(itemId);
    if (current == null || current.kind != ItemKind.episode) return null;
    return nextEpisodeIn(
      _items.value.where((i) => i.showId == current.showId),
      current,
    );
  }

  /// META-044: the answers of [franchiseNext] by item.
  final franchises = <String, FranchiseNext>{};

  @override
  Future<FranchiseNext?> franchiseNext(String itemId) async =>
      await nextEpisode(itemId) == null ? franchises[itemId] : null;

  @override
  Future<List<LibraryItem>> search(String query, {int limit = 100}) async {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const [];
    return _items.value
        .where(
          (i) =>
              i.kind != ItemKind.episode &&
              (i.title.toLowerCase().contains(q) ||
                  (i.artist?.toLowerCase().contains(q) ?? false) ||
                  (i.album?.toLowerCase().contains(q) ?? false)),
        )
        .take(limit)
        .toList();
  }

  @override
  Future<List<SearchGroup>> searchGrouped(
    String query, {
    int perGroup = searchPerGroupDefault,
  }) async {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const [];
    bool has(String? s) => s?.toLowerCase().contains(q) ?? false;
    final hits = _items.value.where(
      (i) =>
          has(i.title) ||
          has(i.originalTitle) ||
          has(i.artist) ||
          has(i.album) ||
          i.year?.toString() == q,
    );
    // Titles that start with the query first, as the core ranks them.
    final ranked = [
      ...hits.where((i) => i.title.toLowerCase().startsWith(q)),
      ...hits.where((i) => !i.title.toLowerCase().startsWith(q)),
    ];
    return groupSearchResults(ranked, perGroup: perGroup);
  }

  @override
  Stream<List<(LibraryItem, Progress)>> continueWatching() =>
      combineLatest2(_items.stream, _progress.stream, (items, progress) {
        final byId = {for (final i in items) i.id: i};
        final list = <(LibraryItem, Progress)>[];
        for (final p in progress.values) {
          final item = byId[p.itemId];
          if (item == null || p.durationMs <= 0) continue;
          final f = p.positionMs / p.durationMs;
          if (f >= .02 && f <= .95 && !p.watched) list.add((item, p));
        }
        return list..sort((a, b) => b.$2.updatedAt.compareTo(a.$2.updatedAt));
      });

  @override
  Future<bool> markUnwatched(String itemId) async {
    final p = _progress.value[itemId];
    if (p == null || (!p.watched && p.positionMs == 0)) return false;
    _progress.value = {
      ..._progress.value,
      itemId: Progress(
        itemId: itemId,
        positionMs: 0,
        durationMs: p.durationMs,
        updatedAt: DateTime.now(),
      ),
    };
    return true;
  }

  @override
  Future<List<WatchMarkState>> setWatchedMany(
    List<String> itemIds, {
    required bool watched,
  }) async {
    final items = {for (final i in _items.value) i.id: i};
    final next = {..._progress.value};
    final before = <WatchMarkState>[];
    final now = DateTime.now();
    for (final id in {...itemIds}) {
      final item = items[id];
      if (item == null || item.kind == ItemKind.show) continue;
      final p = next[id];
      final was = WatchMarkState(
        itemId: id,
        positionMs: p?.positionMs ?? 0,
        durationMs: p?.durationMs ?? 0,
        watched: p?.watched ?? false,
      );
      if (watched) {
        if (was.watched) continue;
        final d = item.durationMs ?? p?.durationMs ?? 0;
        next[id] = Progress(
          itemId: id,
          positionMs: d,
          durationMs: d,
          updatedAt: now,
          watched: true,
        );
      } else {
        if (p == null || (!p.watched && p.positionMs == 0)) continue;
        next[id] = Progress(
          itemId: id,
          positionMs: 0,
          durationMs: p.durationMs,
          updatedAt: now,
        );
      }
      before.add(was);
    }
    if (before.isNotEmpty) _progress.value = next;
    return before;
  }

  @override
  Future<void> restoreWatchMarks(List<WatchMarkState> states) async {
    if (states.isEmpty) return;
    final now = DateTime.now();
    _progress.value = {
      ..._progress.value,
      for (final s in states)
        s.itemId: Progress(
          itemId: s.itemId,
          positionMs: s.positionMs,
          durationMs: s.durationMs,
          updatedAt: now,
          watched: s.watched,
        ),
    };
  }

  // ---------------------------------------------------------------------
  // delete media (LIB-029)

  /// Items whose source is read only: no «Удалить», and a delete fails.
  final Set<String> readOnlyItems = {};

  /// How many deletes find the file open on the server (BUG-204).
  int busyDeletes = 0;

  /// What the source refuses a plan and a delete with (SRV-030: the own
  /// server and somebody who is not its owner); null lets them through.
  MediaDeleteError? Function()? deleteRefusal;

  /// The core's message with [deleteRefusal] (the folder of a read-only one).
  String deleteRefusalMessage = '';

  void _refuseDelete() {
    if (deleteRefusal?.call() case final e?) {
      throw MediaDeleteException(e, deleteRefusalMessage);
    }
  }

  /// Every [deleteMedia] call: (item ids, permanent).
  final List<(List<String>, bool)> deleteCalls = [];

  /// Satellites the plan lists next to a media file, by item id (tests).
  final Map<String, List<String>> deleteSatellites = {};

  /// The source of an item in the plan, by item id; 1 when not set (an
  /// album split between two sources, tests).
  final Map<String, int> deleteSourceIds = {};

  /// A show is its episodes; a movie, an episode or a track itself.
  List<LibraryItem> _deleteItems(Iterable<String> ids) {
    final wanted = ids.toSet();
    return [
      for (final i in _items.value)
        if (wanted.contains(i.id) ||
            (i.showId != null && wanted.contains(i.showId)))
          if (i.kind != ItemKind.show) i,
    ];
  }

  /// Items whose files another device deleted already: nothing to delete,
  /// but still in the library (tests, BUG-135).
  final Set<String> goneItems = {};

  /// The write probe of a sleeping NAS: [canDelete] waits for it (tests).
  Future<void>? deleteProbe;

  @override
  Future<bool> canDelete(LibraryItem item) async {
    await deleteProbe;
    return !readOnlyItems.contains(item.id) &&
        !(item.showId != null && readOnlyItems.contains(item.showId));
  }

  @override
  Future<List<DeleteEntry>> deletePlan(List<String> itemIds) async {
    _refuseDelete();
    return _plan(itemIds);
  }

  List<DeleteEntry> _plan(List<String> itemIds) => [
    for (final i in _deleteItems(itemIds))
      if (!goneItems.contains(i.id)) ...[
        DeleteEntry(
          sourceId: deleteSourceIds[i.id] ?? 1,
          relPath: i.filePath.startsWith('/')
              ? i.filePath.substring(1)
              : i.filePath,
          reason: DeleteReason.media,
          // A demo size: a lossless track, or a film or episode.
          sizeBytes: i.kind == ItemKind.track ? 40000000 : 1500000000,
        ),
        for (final s in deleteSatellites[i.id] ?? const <String>[])
          DeleteEntry(
            sourceId: deleteSourceIds[i.id] ?? 1,
            relPath: s,
            reason: DeleteReason.satellite,
            sizeBytes: 50000,
          ),
      ],
  ];

  @override
  Future<DeleteReport> deleteMedia(
    List<String> itemIds, {
    required bool permanent,
  }) async {
    _refuseDelete();
    deleteCalls.add((List.of(itemIds), permanent));
    if (itemIds.any(readOnlyItems.contains)) {
      throw const MediaDeleteException(MediaDeleteError.readOnly);
    }
    if (busyDeletes > 0) {
      busyDeletes--;
      throw const MediaDeleteException(MediaDeleteError.inUse);
    }
    final plan = await deletePlan(itemIds);
    final gone = {for (final i in _deleteItems(itemIds)) i.id};
    // A show without episodes left goes too.
    final shows =
        {
          for (final i in _items.value)
            if (i.kind == ItemKind.show) i.id,
        }..removeWhere(
          (show) =>
              _items.value.any((e) => e.showId == show && !gone.contains(e.id)),
        );
    gone.addAll(
      shows.where(
        (id) => itemIds.contains(id) || _items.value.any((e) => e.showId == id),
      ),
    );
    _items.value = [
      for (final i in _items.value)
        if (!gone.contains(i.id)) i,
    ];
    _progress.value = {
      for (final e in _progress.value.entries)
        if (!gone.contains(e.key)) e.key: e.value,
    };
    // The core answers once the queries no longer have the title; here they
    // hear of it through streams, a few microtasks later.
    for (var i = 0; i < 20; i++) {
      await Future<void>.value();
    }
    return DeleteReport(
      entries: plan.length,
      removed: gone.where((id) => !shows.contains(id)).length,
    );
  }

  /// SUB-023: what [achievements] and [itemAchievements] answer; what the
  /// next [checkAchievements] unlocks.
  List<Achievement> achievementList = [];
  final Map<String, List<Achievement>> achievementsByItem = {};
  List<Achievement> freshAchievements = [];
  final achievementsDueEvents = StreamController<void>.broadcast();
  int achievementChecks = 0;

  @override
  Stream<void> get achievementsDue => achievementsDueEvents.stream;

  @override
  Future<List<Achievement>> achievements(String language) async =>
      List.of(achievementList);

  @override
  Future<List<Achievement>> itemAchievements(
    String itemId,
    String language,
  ) async => List.of(achievementsByItem[itemId] ?? const []);

  @override
  Future<List<Achievement>> checkAchievements(String language) async {
    achievementChecks++;
    final fresh = freshAchievements;
    freshAchievements = [];
    return fresh;
  }

  @override
  void updateTimeZone(Duration offset) {}

  @override
  Future<void> saveProgress(Progress p) async {
    final watched = p.durationMs > 0 && p.positionMs / p.durationMs > .95;
    _progress.value = {
      ..._progress.value,
      p.itemId: Progress(
        itemId: p.itemId,
        positionMs: p.positionMs,
        durationMs: p.durationMs,
        updatedAt: p.updatedAt,
        watched: p.watched || watched,
      ),
    };
  }

  @override
  Future<void> fixMatch(
    String itemId, {
    int? tmdbId,
    String? title,
    int? year,
  }) async {
    _items.value = [
      for (final i in _items.value)
        if (i.id == itemId)
          LibraryItem(
            id: i.id,
            kind: i.kind,
            title: (title != null && title.isNotEmpty) ? title : i.title,
            filePath: i.filePath,
            originalTitle: i.originalTitle,
            year: year ?? i.year,
            overview: i.overview,
            posterUrl: i.posterUrl,
            backdropUrl: i.backdropUrl,
            showId: i.showId,
            season: i.season,
            episode: i.episode,
            artist: i.artist,
            album: i.album,
            trackNumber: i.trackNumber,
            durationMs: i.durationMs,
            matchConfidence: 1.0,
            tmdbId: tmdbId ?? i.tmdbId,
            addedAt: i.addedAt,
            versionCount: i.versionCount,
          )
        else
          i,
    ];
  }

  /// Watcher calls, for tests.
  int watchStarts = 0;
  bool watching = false;

  /// Automatic recognition (LIB-024): tests set [recognitionStatus];
  /// [checks] records the checks asked for.
  final checks = <({Duration minAge, bool networkBack})>[];
  RecognitionStatus _recognition = RecognitionStatus(lastCheck: DateTime.now());
  final _recognitionChanges = StreamController<RecognitionStatus>.broadcast();

  @override
  RecognitionStatus get recognitionStatus => _recognition;

  set recognitionStatus(RecognitionStatus s) {
    _recognition = s;
    _recognitionChanges.add(s);
  }

  @override
  Stream<RecognitionStatus> get recognitionStatusChanges =>
      _recognitionChanges.stream;

  @override
  Future<void> checkNow({
    Duration minAge = const Duration(minutes: 2),
    bool networkBack = false,
  }) async {
    checks.add((minAge: minAge, networkBack: networkBack));
    if (watching) {
      recognitionStatus = _recognition.copyWith(lastCheck: DateTime.now());
    }
  }

  @override
  Future<void> startWatching({
    Duration networkInterval = const Duration(minutes: 15),
    bool scanOnStart = true,
  }) async {
    watchStarts++;
    watching = true;
  }

  @override
  Future<void> stopWatching() async => watching = false;

  // -------------------------------------------------------------------
  // UI-057: when the next episode airs (tests set the answers)

  final _airing = <String, ShowAiring>{};
  final _airingChanges = StreamController<void>.broadcast();

  /// Shows whose airing was refreshed (tests: the page asks on open).
  final airingRefreshes = <String>[];

  /// New files found by a scan (tests: the next episode arrives).
  void addItems(List<LibraryItem> items) {
    _items.value = [..._items.value, ...items];
  }

  /// The metadata of [item] came (tests: a moment after the scan).
  void replaceItem(LibraryItem item) {
    _items.value = [for (final i in _items.value) i.id == item.id ? item : i];
  }

  /// What the providers answer for [ShowAiring.showId] from now on.
  void setAiring(ShowAiring a) {
    _airing[a.showId] = a;
    _airingChanges.add(null);
  }

  @override
  Future<ShowAiring?> showAiring(String showId) async => _airing[showId];

  @override
  Future<ShowAiring?> refreshAiring(String showId) async {
    airingRefreshes.add(showId);
    return _airing[showId];
  }

  @override
  Future<List<ShowAiring>> airingAll() async => _airing.values.toList();

  @override
  Future<int> refreshAiringDue() async => 0;

  @override
  Stream<void> get airingChanges => _airingChanges.stream;

  @override
  Future<void> close() async {}

  // -------------------------------------------------------------------------
  // content kinds (LIB-025), in memory: empty unless a test fills them

  /// Tracks of audiobooks, after the demo's music.
  final audiobookTracks = <MusicTrack>[];

  /// «Мои видео».
  final ownVideoList = <OwnVideo>[];

  /// What folders hold, by path (any source); «Это не то» flips them.
  final folderContents = <String, FolderContent>{};

  /// «Это не то» calls: (source id, folder).
  final notThisCalls = <(int, String)>[];
  final _kindChanges = StreamController<void>.broadcast();

  @override
  Stream<void> get contentKindChanges => _kindChanges.stream;

  /// UI-032: preview frames of «Мои видео» by file id.
  final ownVideoFrames = <int, Uint8List>{};

  @override
  Future<List<OwnVideo>> ownVideos() async => List.of(ownVideoList);

  @override
  Future<Uint8List?> ownVideoFrame(OwnVideo video) async =>
      ownVideoFrames[video.fileId];

  @override
  Future<List<String>> ownVideoPlayUris(OwnVideo video) async => [
    video.localPath ?? '/media/${video.relPath}',
  ];

  @override
  Future<Map<String, FolderContent>> folderKinds(
    int sourceId,
    String dir,
  ) async => {
    for (final f in folderContents.values)
      if (f.path.contains('/')
          ? f.path.substring(0, f.path.lastIndexOf('/')) == dir
          : dir.isEmpty)
        f.path: f,
  };

  @override
  Future<ContentKind?> notThis(int sourceId, String path) async {
    notThisCalls.add((sourceId, path));
    final f = folderContents[path];
    if (f == null) return null;
    final kind = f.kind.flipped;
    folderContents[path] = FolderContent(
      path: path,
      kind: kind,
      overridden: !f.overridden,
    );
    _kindChanges.add(null);
    return kind;
  }

  // -------------------------------------------------------------------------
  // audiobooks (MUS-018), in memory: empty unless a test fills them

  /// The books; set [audiobookList]`.value` to change them.
  final audiobookList = _Live<List<Audiobook>>(const []);

  /// Places saved through [saveBookProgress], by book key.
  final bookPlaces = <String, BookProgress>{};

  Audiobook _withPlace(Audiobook b) {
    final saved = bookPlaces[b.key];
    return saved == null ? b : b.withProgress(saved);
  }

  @override
  Stream<List<Audiobook>> audiobooks() =>
      audiobookList.stream.map((l) => [for (final b in l) _withPlace(b)]);

  @override
  Future<BookProgress?> bookProgress(String key) async =>
      bookPlaces[key] ??
      audiobookList.value.where((b) => b.key == key).firstOrNull?.progress;

  @override
  Future<void> saveBookProgress(
    String key, {
    required int positionMs,
    required int durationMs,
    bool finished = false,
  }) async {
    bookPlaces[key] = BookProgress(
      positionMs: positionMs,
      durationMs: durationMs,
      updatedAt: DateTime.now(),
      finished: finished || (durationMs > 0 && positionMs >= durationMs * .95),
    );
    audiobookList.value = audiobookList.value;
  }

  // -------------------------------------------------------------------------
  // music views, plays and audio playlists (MUS-004), in memory

  final _plays = _Live<Map<String, (int, DateTime)>>(const {});
  final _musicPlaylists = _Live<List<(String, String, List<String>)>>(const []);

  @override
  Stream<List<MusicTrack>> musicTracks() => Stream.multi((c) {
    List<LibraryItem>? items;
    var plays = _plays.value;
    void emit() {
      final now = items;
      if (now == null) return;
      c.add([
        for (final t in now)
          if (t.kind == ItemKind.track) demoMusicTrack(t, plays: plays),
        ...audiobookTracks,
      ]);
    }

    final subs = [
      _items.stream.listen((v) {
        items = v;
        emit();
      }),
      _plays.stream.skip(1).listen((v) {
        plays = v;
        emit();
      }),
    ];
    c.onCancel = () async {
      for (final s in subs) {
        await s.cancel();
      }
    };
  });

  /// MusicBrainz data of the demo artists (META-021).
  @override
  Stream<List<MusicArtistInfo>> musicArtistInfos() =>
      Stream.value(demoArtistInfos);

  @override
  Future<void> recordTrackPlay(String trackId) async {
    final (n, _) = _plays.value[trackId] ?? (0, DateTime.now());
    _plays.value = {..._plays.value, trackId: (n + 1, DateTime.now())};
  }

  @override
  bool get hasMusicPlaylists => true;

  /// Playlist id → music server it mirrors (MUS-012).
  final _musicPlaylistServers = <String, String>{};

  MusicPlaylist _musicPlaylistOf((String, String, List<String>) p) =>
      MusicPlaylist(
        id: p.$1,
        name: p.$2,
        trackCount: p.$3.length,
        server: _musicPlaylistServers[p.$1],
      );

  /// Adds a playlist as a scan of music server [server] would (MUS-012):
  /// read-only for the app.
  MusicPlaylist addServerMusicPlaylist(
    String name,
    String server,
    List<String> trackIds,
  ) {
    final p = ('mpl-${_nextId++}', name, [...trackIds]);
    _musicPlaylistServers[p.$1] = server;
    _musicPlaylists.value = [..._musicPlaylists.value, p];
    return _musicPlaylistOf(p);
  }

  void _requireOwn(String id) {
    if (_musicPlaylistServers.containsKey(id)) {
      throw StateError('playlist $id comes from a music server');
    }
  }

  @override
  Stream<List<MusicPlaylist>> musicPlaylists() => _musicPlaylists.stream.map(
    (l) => [for (final p in l.reversed) _musicPlaylistOf(p)],
  );

  @override
  Future<MusicPlaylist> createMusicPlaylist(String name) async {
    final p = ('mpl-${_nextId++}', name.trim(), <String>[]);
    _musicPlaylists.value = [..._musicPlaylists.value, p];
    return _musicPlaylistOf(p);
  }

  @override
  Future<void> renameMusicPlaylist(String id, String name) async {
    _requireOwn(id);
    _musicPlaylists.value = [
      for (final p in _musicPlaylists.value)
        p.$1 == id ? (p.$1, name.trim(), p.$3) : p,
    ];
  }

  @override
  Future<void> restoreMusicPlaylist(String id) async {
    final back = _deletedMusic.remove(id);
    if (back != null) _musicPlaylists.value = [..._musicPlaylists.value, back];
  }

  final Map<String, (String, String, List<String>)> _deletedMusic = {};

  @override
  Future<void> deleteMusicPlaylist(String id) async {
    _requireOwn(id);
    for (final p in _musicPlaylists.value) {
      if (p.$1 == id) _deletedMusic[id] = p;
    }
    _musicPlaylists.value = [
      for (final p in _musicPlaylists.value)
        if (p.$1 != id) p,
    ];
  }

  @override
  Future<List<LibraryItem>> musicPlaylistItems(String id) async {
    for (final p in _musicPlaylists.value) {
      if (p.$1 == id) return _itemsNow(p.$3);
    }
    return const [];
  }

  /// Changes the tracks of playlist [id]; returns whether they changed.
  bool _editMusicPlaylist(String id, List<String> Function(List<String>) f) {
    _requireOwn(id);
    var changed = false;
    _musicPlaylists.value = [
      for (final p in _musicPlaylists.value)
        if (p.$1 == id)
          () {
            final next = f(p.$3);
            changed = next.length != p.$3.length;
            return (p.$1, p.$2, next);
          }()
        else
          p,
    ];
    return changed;
  }

  @override
  Future<bool> addToMusicPlaylist(String id, String trackId) async =>
      _editMusicPlaylist(
        id,
        (ids) => ids.contains(trackId) ? ids : [...ids, trackId],
      );

  @override
  Future<bool> removeFromMusicPlaylist(String id, String trackId) async =>
      _editMusicPlaylist(
        id,
        (ids) => [
          for (final t in ids)
            if (t != trackId) t,
        ],
      );

  @override
  Future<int> addAllToMusicPlaylist(String id, List<String> trackIds) async {
    var added = 0;
    for (final t in trackIds) {
      if (await addToMusicPlaylist(id, t)) added++;
    }
    return added;
  }

  @override
  Future<void> reorderMusicPlaylist(String id, List<String> trackIds) async {
    _editMusicPlaylist(
      id,
      (ids) => [
        for (final t in trackIds)
          if (ids.contains(t)) t,
        for (final t in ids)
          if (!trackIds.contains(t)) t,
      ],
    );
  }

  // -------------------------------------------------------------------------
  // versions, favorites, collections, playlists (LIB-010), in memory

  final Map<String, List<MediaVersion>> _versions = {};
  final Map<String, String> _defaultVersions = {};

  /// Favorites, newest first: item id and "pinned to Home".
  final _favorites = _Live<List<(String, bool)>>(const []);
  final Map<String, (String, List<String>)> _playlists = {};

  /// Playlist id → media server it mirrors (Plex, NET-013).
  final _playlistServers = <String, String>{};
  final _playlistChanges = StreamController<void>.broadcast();

  @override
  Stream<void> get playlistChanges => _playlistChanges.stream;

  /// Marks playlist [id] as the mirror of one on [server].
  void setPlaylistServer(String id, String server) =>
      _playlistServers[id] = server;
  final Map<String, (String, List<String>)> _collections = {};

  LibraryItem? _itemNow(String id) {
    for (final i in _items.value) {
      if (i.id == id) return i;
    }
    return null;
  }

  List<LibraryItem> _itemsNow(Iterable<String> ids) => [
    for (final id in ids) ?_itemNow(id),
  ];

  @override
  Future<List<MediaVersion>> versions(String itemId) async {
    final all = _versions[itemId] ?? const <MediaVersion>[];
    if (all.isEmpty) return const [];
    final chosen = _defaultVersions[itemId] ?? all.first.id;
    return [
      for (final v in all)
        MediaVersion(
          id: v.id,
          label: v.label,
          resolution: v.resolution,
          hdr: v.hdr,
          edition: v.edition,
          filePath: v.filePath,
          streamUri: v.streamUri,
          sizeBytes: v.sizeBytes,
          durationMs: v.durationMs,
          isDefault: v.id == chosen,
          ways: v.ways,
        ),
    ];
  }

  @override
  Future<void> setDefaultVersion(String itemId, String? versionId) async {
    final all = _versions[itemId] ?? const <MediaVersion>[];
    if (versionId != null && !all.any((v) => v.id == versionId)) {
      throw ArgumentError.value(versionId, 'versionId', 'no such version');
    }
    if (versionId == null) {
      _defaultVersions.remove(itemId);
    } else {
      _defaultVersions[itemId] = versionId;
    }
    final v = (await versions(itemId)).where((v) => v.isDefault).firstOrNull;
    if (v == null) return;
    _items.value = [
      for (final i in _items.value)
        i.id == itemId ? i.withFile(v.filePath, streamUri: v.streamUri) : i,
    ];
  }

  @override
  Stream<List<LibraryItem>> favorites({bool pinnedOnly = false}) =>
      combineLatest2(
        _favorites.stream,
        _items.stream,
        (favs, _) => _itemsNow([
          for (final (id, pinned) in favs)
            if (pinned || !pinnedOnly) id,
        ]),
      );

  @override
  Future<bool> isFavorite(String itemId) async =>
      _favorites.value.any((f) => f.$1 == itemId);

  @override
  Future<void> setFavorite(String itemId, bool favorite) async {
    final rest = [
      for (final f in _favorites.value)
        if (f.$1 != itemId) f,
    ];
    final had = rest.length != _favorites.value.length;
    if (favorite == had) return;
    _favorites.value = favorite ? [(itemId, true), ...rest] : rest;
  }

  @override
  Future<void> setFavoritePinned(String itemId, bool pinned) async {
    _favorites.value = [
      for (final f in _favorites.value) f.$1 == itemId ? (f.$1, pinned) : f,
    ];
  }

  MediaCollection _collectionOf(String id) {
    final (name, ids) = _collections[id]!;
    return MediaCollection(id: id, name: name, itemCount: ids.length);
  }

  @override
  Future<List<MediaCollection>> collections() async =>
      [for (final id in _collections.keys) _collectionOf(id)]
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  @override
  Future<List<MediaCollection>> itemCollections(String itemId) async => [
    for (final MapEntry(:key, :value) in _collections.entries)
      if (value.$2.contains(itemId)) _collectionOf(key),
  ];

  @override
  Future<List<LibraryItem>> collectionItems(String id) async =>
      _itemsNow(_collections[id]?.$2 ?? const []);

  @override
  Future<MediaCollection> createCollection(String name) async {
    final id = 'col-${_nextId++}';
    _collections[id] = (name.trim(), []);
    return _collectionOf(id);
  }

  @override
  Future<void> renameCollection(String id, String name) async {
    final c = _collections[id];
    if (c != null) _collections[id] = (name.trim(), c.$2);
  }

  @override
  Future<void> deleteCollection(String id) async {
    _collections.remove(id);
  }

  @override
  Future<bool> addToCollection(String id, String itemId) async {
    final ids = _collections[id]?.$2;
    if (ids == null || ids.contains(itemId)) return false;
    ids.add(itemId);
    return true;
  }

  @override
  Future<bool> removeFromCollection(String id, String itemId) async =>
      _collections[id]?.$2.remove(itemId) ?? false;

  VideoPlaylist _playlistOf(String id) {
    final (name, ids) = _playlists[id]!;
    return VideoPlaylist(
      id: id,
      name: name,
      itemCount: ids.length,
      server: _playlistServers[id],
    );
  }

  @override
  Future<List<VideoPlaylist>> playlists() async => [
    for (final id in _playlists.keys.toList().reversed) _playlistOf(id),
  ];

  @override
  Future<VideoPlaylist> createPlaylist(String name) async {
    final id = 'pl-${_nextId++}';
    _playlists[id] = (name.trim(), []);
    _playlistChanges.add(null);
    return _playlistOf(id);
  }

  @override
  Future<void> renamePlaylist(String id, String name) async {
    final p = _playlists[id];
    if (p != null) _playlists[id] = (name.trim(), p.$2);
    _playlistChanges.add(null);
  }

  @override
  Future<void> deletePlaylist(String id) async {
    if (_playlists.remove(id) case final gone?) _deletedPlaylists[id] = gone;
    _playlistChanges.add(null);
  }

  final Map<String, (String, List<String>)> _deletedPlaylists = {};

  @override
  Future<void> restorePlaylist(String id) async {
    if (_deletedPlaylists.remove(id) case final back?) _playlists[id] = back;
    _playlistChanges.add(null);
  }

  @override
  Future<List<LibraryItem>> playlistItems(String id) async =>
      _itemsNow(_playlists[id]?.$2 ?? const []);

  /// A movie or episode, or every episode of a show.
  List<String> _playable(String itemId) {
    final item = _itemNow(itemId);
    if (item == null) return const [];
    if (item.kind != ItemKind.show) return [itemId];
    return [
      for (final i in _items.value)
        if (i.kind == ItemKind.episode && i.showId == itemId) i.id,
    ];
  }

  @override
  Future<int> addToPlaylist(String id, String itemId) async {
    final ids = _playlists[id]?.$2;
    if (ids == null) throw ArgumentError.value(id, 'id', 'no such playlist');
    var added = 0;
    for (final i in _playable(itemId)) {
      if (!ids.contains(i)) {
        ids.add(i);
        added++;
      }
    }
    _playlistChanges.add(null);
    return added;
  }

  @override
  Future<int> removeFromPlaylist(String id, String itemId) async {
    final ids = _playlists[id]?.$2;
    if (ids == null) return 0;
    var removed = 0;
    for (final i in _playable(itemId)) {
      if (ids.remove(i)) removed++;
    }
    _playlistChanges.add(null);
    return removed;
  }

  @override
  Future<void> reorderPlaylist(String id, List<String> itemIds) async {
    final ids = _playlists[id]?.$2;
    if (ids == null) return;
    final first = [
      for (final i in itemIds)
        if (ids.contains(i)) i,
    ];
    final rest = [
      for (final i in ids)
        if (!first.contains(i)) i,
    ];
    ids
      ..clear()
      ..addAll([...first, ...rest]);
    _playlistChanges.add(null);
  }
}

/// A tiny "behaviour subject": new listeners get the current value first.
class _Live<T> {
  _Live(this._value);

  T _value;
  final _ctrl = StreamController<T>.broadcast();

  T get value => _value;
  set value(T v) {
    _value = v;
    _ctrl.add(v);
  }

  /// As the streams of the real library, it may be listened to again: a list
  /// that scrolls builds its blocks anew (BUG-125).
  Stream<T> get stream => Stream.multi((c) {
    c.add(_value);
    final sub = _ctrl.stream.listen(
      c.add,
      onError: c.addError,
      onDone: c.close,
    );
    // A future of its own: that of `cancel` belongs to the root zone, and
    // what waits for it in a widget test waits forever.
    c.onCancel = () async {
      unawaited(sub.cancel());
    };
  });
}

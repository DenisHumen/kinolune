// SPDX-License-Identifier: MPL-2.0
//
// One library of all the user's own Kinolune servers (SRV-025, ADR-0193
// «Семья серверов»). The core asks every server the app has as a source
// (`pa_remote::Family` over FRB) and unites the answers: a work on two
// servers is one card with two sources. The titles of a server that does not
// answer stay as they were (UI-085): without colour, with the reason on their
// page, and downloaded ones play. The library screens (movies, shows, home
// shelves, search) show the union through [FamilyLibraryQueries],
// [FamilyHomeCatalog] and [ServerFamily.merge].
//
// "Settings → Servers → Merge servers" (server_family_screen.dart) gives
// the servers one family key over the owner's pinned TLS sessions
// ([FamilyAdmin]). The user's own servers on the LAN are free: nothing here
// goes through our cloud.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart'
    show AppLifecycleListener, AppLifecycleState, WidgetsBinding;

import '../integration/library.dart';
import '../library/library_queries.dart';
import '../screens/home_feed.dart';

/// How a server of the user answers now.
enum FamilyServerState {
  online,

  /// Did not answer: its titles stay, without colour.
  offline,

  /// Wants a new sign-in (the user has to act).
  signIn,
}

/// A server of the user: one of the app's Kinolune sources.
@immutable
class FamilyServer {
  const FamilyServer({
    required this.sourceId,
    required this.name,
    required this.address,
    required this.state,
    this.serverId,
    this.ownName,
  });

  /// The app's source of the server.
  final String sourceId;
  final String name;

  /// `https://host:port`.
  final String address;
  final FamilyServerState state;

  /// Known once it answered.
  final String? serverId;

  /// What the server calls itself; null: an older server, or not known.
  final String? ownName;

  /// `host:port`, as other members of a family link to it.
  String get peerAddress {
    final i = address.indexOf('://');
    final rest = i < 0 ? address : address.substring(i + 3);
    return rest.endsWith('/') ? rest.substring(0, rest.length - 1) : rest;
  }

  @override
  bool operator ==(Object other) =>
      other is FamilyServer &&
      other.sourceId == sourceId &&
      other.name == name &&
      other.address == address &&
      other.state == state &&
      other.serverId == serverId &&
      other.ownName == ownName;

  @override
  int get hashCode =>
      Object.hash(sourceId, name, address, state, serverId, ownName);
}

/// One server that has a title.
@immutable
class FamilySource {
  const FamilySource({
    required this.serverId,
    required this.serverName,
    required this.libraryId,
    required this.path,
    this.sourceId,
    this.contentId,
  });

  final String serverId;

  /// The app's source of that server, if any.
  final String? sourceId;
  final String serverName;
  final int libraryId;

  /// Path inside the server's library.
  final String path;

  /// Equal for the same file on two servers (LIB-034); null: not known.
  final String? contentId;

  @override
  bool operator ==(Object other) =>
      other is FamilySource &&
      other.serverId == serverId &&
      other.sourceId == sourceId &&
      other.serverName == serverName &&
      other.libraryId == libraryId &&
      other.path == path &&
      other.contentId == contentId;

  @override
  int get hashCode =>
      Object.hash(serverId, sourceId, serverName, libraryId, path, contentId);
}

/// A title of the united catalog.
@immutable
class FamilyTitle {
  const FamilyTitle({
    required this.key,
    required this.kind,
    required this.title,
    required this.sources,
    this.originalTitle,
    this.year,
    this.overview,
    this.tmdbId,
    this.durationMs,
    this.addedAt,
    this.posterPath,
  });

  /// `tmdb:movie:<id>` or the global id of the item.
  final String key;
  final ItemKind kind;
  final String title;
  final String? originalTitle;
  final int? year;
  final String? overview;
  final int? tmdbId;
  final int? durationMs;
  final DateTime? addedAt;

  /// Poster in the app's cache folder.
  final String? posterPath;

  /// Every server that has it now.
  final List<FamilySource> sources;

  /// The [sources] with different files: the same file on two servers is
  /// one, and nothing asks which of them to play (LIB-034).
  List<FamilySource> get choices {
    final seen = <String>{};
    return [
      for (final s in sources)
        if (s.contentId == null || seen.add(s.contentId!)) s,
    ];
  }

  /// The servers to play the file of [source] from, [source] first.
  List<FamilySource> waysTo(FamilySource source) => [
    source,
    for (final s in sources)
      if (s != source && s.contentId != null && s.contentId == source.contentId)
        s,
  ];

  /// Id of its card ([isFamilyItem]).
  String get itemId => '$familyItemPrefix$key';

  /// The card of the library screens.
  FamilyTitle withSources(List<FamilySource> sources) => FamilyTitle(
    key: key,
    kind: kind,
    title: title,
    sources: sources,
    originalTitle: originalTitle,
    year: year,
    overview: overview,
    tmdbId: tmdbId,
    durationMs: durationMs,
    addedAt: addedAt,
    posterPath: posterPath,
  );

  LibraryItem toItem() => LibraryItem(
    id: itemId,
    kind: kind,
    title: title,
    originalTitle: originalTitle,
    year: year,
    overview: overview,
    posterUrl: posterPath == null ? null : Uri.file(posterPath!).toString(),
    filePath: sources.isEmpty ? '' : sources.first.path,
    durationMs: durationMs,
    tmdbId: tmdbId,
    addedAt: addedAt,
  );
}

/// The united catalog of one kind, as last read.
@immutable
class FamilyCatalogSnapshot {
  const FamilyCatalogSnapshot({
    required this.titles,
    required this.servers,
    this.morePosters = false,
  });

  static const empty = FamilyCatalogSnapshot(titles: [], servers: []);

  final List<FamilyTitle> titles;
  final List<FamilyServer> servers;

  /// Some posters were not read in time: ask again (BUG-415).
  final bool morePosters;
}

/// Ids of the cards of the united catalog start with this.
const familyItemPrefix = 'family:';

/// Whether [item] is a card of the united catalog (not of the app's own
/// library): its page opens once the library has it (`openFamilyTitle`).
bool isFamilyItem(LibraryItem item) => item.id.startsWith(familyItemPrefix);

/// A family member as one server sees it.
@immutable
class FamilyMemberState {
  const FamilyMemberState({
    this.serverId,
    this.address,
    this.connected = false,
    this.lastSeen,
    this.name,
    this.silentSince,
    this.lagOps,
    this.clockDiverged = false,
    this.needsUpdate,
  });

  final String? serverId;
  final String? address;
  final bool connected;
  final DateTime? lastSeen;
  final String? name;

  /// Silent for over 30 days: the others do not wait for it any more.
  final DateTime? silentSince;

  /// Changes it does not have yet; null from an older server.
  final int? lagOps;
  final bool clockDiverged;
  final FamilyNeedsUpdate? needsUpdate;
}

/// Which of two servers is too old for the other: the one that was asked
/// or the member it tells about.
enum FamilyNeedsUpdate { asked, member }

/// Where the family of a server comes from.
enum FamilyManaged { none, api, config, other }

/// The server family of one server.
@immutable
class FamilyStatus {
  const FamilyStatus({
    required this.serverId,
    this.familyId,
    this.managed = FamilyManaged.none,
    this.members = const [],
  });

  final String serverId;

  /// Public id of the family; null outside one.
  final String? familyId;
  final FamilyManaged managed;
  final List<FamilyMemberState> members;
}

/// Why a family call failed: `forbidden` (not the owner), `unauthorized`,
/// `conflict` (the family is in the server's config file), `network`…
class FamilyException implements Exception {
  const FamilyException(this.code, [this.message = '']);

  final String code;
  final String message;

  @override
  String toString() => 'FamilyException($code): $message';
}

/// The owner's session on one server, over its pinned TLS connection.
abstract class FamilyAdmin {
  Future<FamilyStatus> status();

  /// Puts the server into the family of [key], linking to [peers]
  /// (`host:port`); a different key replaces its family.
  Future<void> join(String key, List<String> peers);

  /// The key of its family, null outside one.
  Future<String?> key();

  /// Takes a server that is gone for good off the member list.
  Future<void> removeMember(String serverId);

  Future<void> leave();

  /// Ends a session signed in with a password (a source's session stays).
  void close();
}

/// The core side of the family.
abstract class ServerFamilyLink {
  /// Movies or shows of every server that answers, united. New posters are
  /// read for [posterWait] at most.
  Future<FamilyCatalogSnapshot> catalog(
    ItemKind kind, {
    Duration posterWait = const Duration(seconds: 2),
  });

  /// The id of [title] in the app's own library, which gets it from [source]
  /// when the scan has not reached it yet (BUG-415); null when the server
  /// has it no more or the scan needs longer.
  Future<String?> itemOf(FamilyTitle title, FamilySource source);

  /// Scans source [sourceId] quietly: its server has something new.
  Future<void> recheck(String sourceId);

  /// Search on every server that answers, united.
  Future<FamilyCatalogSnapshot> search(String text, {int limit = 40});

  /// What the player opens for [source]; null when it cannot be played.
  Future<String?> streamUri(FamilySource source);

  /// The session of source [sourceId] (the account it signed in with).
  Future<FamilyAdmin> admin(String sourceId);

  /// The owner's session signed in with a password.
  Future<FamilyAdmin> signIn(
    FamilyServer server, {
    required String user,
    required String password,
  });

  /// A new family key; it never leaves the app except to the servers.
  String newKey();
}

/// The united catalog for the screens: read lazily per kind, refreshed on
/// demand and (in the app) every minute; a change notifies.
class ServerFamily extends ChangeNotifier {
  ServerFamily(this.link);

  final ServerFamilyLink link;

  final _catalogs = <ItemKind, FamilyCatalogSnapshot>{};
  final _loading = <ItemKind, Future<void>>{};
  List<FamilyServer> _servers = const [];
  Timer? _timer;
  AppLifecycleListener? _lifecycle;
  bool _disposed = false;

  /// The active profile is limited (a child, an age, a list of folders).
  /// The core checks that for the files it knows; a title only a server
  /// names has neither a folder nor an age here, so it is not shown
  /// (BUG-487). A scan of the server brings it with both.
  bool Function() limited = () => false;
  bool _wasLimited = false;

  /// The profile changed: the screens are told when [limited] did.
  void profileChanged() {
    final now = limited();
    if (now == _wasLimited || _disposed) return;
    _wasLimited = now;
    notifyListeners();
  }

  /// The user's servers as last seen.
  List<FamilyServer> get servers => _servers;

  /// Titles of [kind] as last read; starts a first read. None for a
  /// [limited] profile.
  List<FamilyTitle> titles(ItemKind kind) => limited() ? const [] : _read(kind);

  List<FamilyTitle> _read(ItemKind kind) {
    final c = _catalogs[kind];
    if (c == null) unawaited(refresh(kind));
    final titles = c?.titles ?? const <FamilyTitle>[];
    return withoutDeleted(titles);
  }

  /// [titles] of a server without what was deleted here ([deleted]).
  List<FamilyTitle> withoutDeleted(List<FamilyTitle> titles) => _deleted.isEmpty
      ? titles
      : [
          for (final t in titles)
            if (!_deleted.containsKey((t.kind, t.key))) t,
        ];

  /// What the person deleted while a server still names it, and since when.
  final _deleted = <(ItemKind, String), DateTime>{};

  /// A server that names a title this long after it was deleted still has it.
  static const _deletedFor = Duration(minutes: 10);

  /// [items] were deleted in the app (BUG-759). Their servers are asked once
  /// a minute, and until then a film would come back as the card of a server.
  void deleted(Iterable<LibraryItem> items) {
    if (_disposed) return;
    final now = DateTime.now();
    final had = _deleted.length;
    for (final MapEntry(key: kind, value: c) in _catalogs.entries) {
      for (final t in c.titles) {
        if (items.any((i) => _same(i, t))) _deleted[(kind, t.key)] = now;
      }
    }
    if (_deleted.length != had) notifyListeners();
  }

  /// A title the server no longer names may come again as a new one.
  void _forgetDeleted(ItemKind kind, FamilyCatalogSnapshot answer) {
    if (_deleted.isEmpty) return;
    final named = {for (final t in answer.titles) t.key};
    final old = DateTime.now().subtract(_deletedFor);
    _deleted.removeWhere(
      (k, since) =>
          k.$1 == kind && !named.contains(k.$2) || since.isBefore(old),
    );
  }

  /// Reads [kind] again (now, or joins a read that runs). The titles come
  /// first, the posters of a big library after them (BUG-415).
  Future<void> refresh(ItemKind kind) => _loading[kind] ??= () async {
    try {
      var next = await link.catalog(kind);
      _take(kind, next);
      while (next.morePosters && !_disposed) {
        final had = _posters(next);
        next = await link.catalog(
          kind,
          posterWait: const Duration(seconds: 20),
        );
        _take(kind, next);
        // Nothing came: the next minute tries again.
        if (_posters(next) <= had) break;
      }
    } catch (e) {
      // Silently: the screens keep what they have (a first read that
      // failed counts as empty, so it is not asked again on every build).
      _catalogs[kind] ??= FamilyCatalogSnapshot.empty;
      debugPrint('Server family: $e');
    } finally {
      _loading.remove(kind);
    }
  }();

  static int _posters(FamilyCatalogSnapshot c) =>
      c.titles.where((t) => t.posterPath != null).length;

  void _take(ItemKind kind, FamilyCatalogSnapshot answer) {
    if (_disposed) return;
    _forgetDeleted(kind, answer);
    final before = _catalogs[kind];
    final next = before == null ? answer : _withSilent(before, answer);
    _catalogs[kind] = next;
    final serversChanged = !listEquals(next.servers, _servers);
    _servers = next.servers;
    if (before != null) _tellNews(before, next.titles);
    if (before == null ||
        serversChanged ||
        !_sameTitles(before.titles, next.titles)) {
      notifyListeners();
    }
  }

  /// [next] with the titles of [before] that only servers which do not answer
  /// now have (UI-085): a server that is switched off still has its films.
  static FamilyCatalogSnapshot _withSilent(
    FamilyCatalogSnapshot before,
    FamilyCatalogSnapshot next,
  ) {
    final silent = {
      for (final s in next.servers)
        if (s.state != FamilyServerState.online) s.sourceId,
    };
    if (silent.isEmpty) return next;
    final here = {for (final t in next.titles) t.key};
    final kept = [
      for (final t in before.titles)
        if (!here.contains(t.key))
          if ([
                for (final s in t.sources)
                  if (silent.contains(s.sourceId)) s,
              ]
              case final sources when sources.isNotEmpty)
            t.withSources(sources),
    ];
    if (kept.isEmpty) return next;
    return FamilyCatalogSnapshot(
      titles: [...next.titles, ...kept],
      servers: next.servers,
      morePosters: next.morePosters,
    );
  }

  /// Cards of the united catalog whose every server is one of [down], the
  /// app's ids of sources.
  Set<String> onlyOn(Set<String> down) => {
    for (final c in _catalogs.values)
      for (final t in c.titles)
        if (t.sources.isNotEmpty &&
            t.sources.every((s) => down.contains(s.sourceId)))
          t.itemId,
  };

  /// A server found something new, or learned what a file is: its files are
  /// looked at now, not in a quarter of an hour (BUG-415). A server that has
  /// only come back tells no news of its own.
  void _tellNews(FamilyCatalogSnapshot before, List<FamilyTitle> next) {
    final silent = {
      for (final s in before.servers)
        if (s.state != FamilyServerState.online) s.sourceId,
    };
    final had = {
      for (final t in before.titles)
        for (final s in t.sources) (t.key, s.serverId, s.path),
    };
    final known = {
      for (final t in before.titles)
        for (final s in t.sources)
          if (!silent.contains(s.sourceId)) s.serverId,
    };
    final news = {
      for (final t in next)
        for (final s in t.sources)
          if (known.contains(s.serverId) &&
              !had.contains((t.key, s.serverId, s.path)))
            ?s.sourceId,
    };
    for (final id in news) {
      unawaited(
        link
            .recheck(id)
            .catchError((Object e) => debugPrint('Server not checked: $e')),
      );
    }
  }

  /// Reads movies and shows again.
  Future<void> refreshAll() async {
    await Future.wait([refresh(ItemKind.movie), refresh(ItemKind.show)]);
  }

  /// Refreshes every [period] (the app; tests call [refreshAll]) while the
  /// app is on the screen, and when it comes back to it: music goes on with
  /// the phone locked, and nobody looks at the catalog then (BUG-731).
  void startAutoRefresh([Duration period = const Duration(minutes: 1)]) {
    _timer?.cancel();
    _timer = Timer.periodic(period, (_) {
      final state = WidgetsBinding.instance.lifecycleState;
      if (state == AppLifecycleState.hidden ||
          state == AppLifecycleState.paused) {
        return;
      }
      unawaited(refreshAll());
    });
    // Not onResume: a computer resumes on every click into the window.
    _lifecycle ??= AppLifecycleListener(onShow: () => unawaited(refreshAll()));
  }

  static bool _sameTitles(List<FamilyTitle> a, List<FamilyTitle> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].key != b[i].key ||
          a[i].title != b[i].title ||
          a[i].year != b[i].year ||
          a[i].posterPath != b[i].posterPath ||
          !listEquals(a[i].sources, b[i].sources)) {
        return false;
      }
    }
    return true;
  }

  /// Keeps titles found by the search, so their cards open
  /// ([titleOf]).
  void remember(Iterable<FamilyTitle> titles) {
    for (final t in titles) {
      _found[t.itemId] = t;
    }
  }

  final _found = <String, FamilyTitle>{};

  /// The title of card [itemId], if it is one of the united catalog.
  FamilyTitle? titleOf(String itemId) {
    if (limited()) return null;
    if (_found[itemId] case final t?) return t;
    for (final c in _catalogs.values) {
      for (final t in c.titles) {
        if (t.itemId == itemId) return t;
      }
    }
    return null;
  }

  /// Addresses of servers that do not answer now.
  Set<String> get offlineAddresses => {
    for (final s in _servers)
      if (s.state == FamilyServerState.offline) s.address,
  };

  /// Ticks on every change, for streams that follow the catalog.
  Stream<void> changes() => Stream.multi((c) {
    void tick() => c.add(null);
    addListener(tick);
    c.onCancel = () => removeListener(tick);
  });

  /// Whether the union changes anything: the user has a server.
  bool get active => _servers.isNotEmpty;

  /// [base] items of the app's library with the united catalog: titles that
  /// only the servers have are added (one card per work). Order: [base]
  /// first.
  List<LibraryItem> merge(ItemKind kind, List<LibraryItem> base) {
    final titles = this.titles(kind);
    if (!active && titles.isEmpty) return base;
    final kept = visible(base);
    final extra = [
      for (final t in titles)
        if (!kept.any((i) => _same(i, t))) t.toItem(),
    ];
    return extra.isEmpty && kept.length == base.length
        ? base
        : [...kept, ...extra];
  }

  /// [items] whose own poster is not there yet with the one their server
  /// has (BUG-415).
  List<LibraryItem> withPosters(ItemKind kind, List<LibraryItem> items) {
    final posters = {
      for (final t in _read(kind))
        if ((t.tmdbId, t.posterPath) case (final int id, final String path))
          id: path,
    };
    if (posters.isEmpty) return items;
    return [
      for (final i in items)
        if (posters[i.tmdbId] case final path?
            when i.storedPosterUrl == null && i.posterFolder == null)
          i.withPoster(Uri.file(path).toString())
        else
          i,
    ];
  }

  /// [items] without those of a server that is off which another server that
  /// answers has too: its card plays, so it takes the place (a file of the
  /// app's library on a server: its path starts with the server's address).
  /// Everything else of a server that is off stays.
  List<LibraryItem> visible(List<LibraryItem> items) {
    final off = offlineAddresses;
    // A limited profile does not get the card that would take the place.
    if (off.isEmpty || limited()) return items;
    final answers = {
      for (final s in _servers)
        if (s.state == FamilyServerState.online) s.sourceId,
    };
    bool elsewhere(LibraryItem i) =>
        off.any((a) => i.filePath.startsWith('$a/')) &&
        (_catalogs[i.kind]?.titles ?? const <FamilyTitle>[]).any(
          (t) =>
              t.sources.any((s) => answers.contains(s.sourceId)) && _same(i, t),
        );
    return [
      for (final i in items)
        if (!elsewhere(i)) i,
    ];
  }

  /// Titles of [kind] the app's library does not have as [base].
  List<LibraryItem> extra(ItemKind kind, List<LibraryItem> base) => [
    for (final t in titles(kind))
      if (!base.any((i) => _same(i, t))) t.toItem(),
  ];

  /// Whether [t] is one of the app's library [items].
  bool has(List<LibraryItem> items, FamilyTitle t) =>
      items.any((i) => _same(i, t));

  /// An item of the app's library is the same work as [t]: same TMDB id,
  /// or (one of them has no id) the same title and year, or the same file of
  /// the same server.
  bool _same(LibraryItem i, FamilyTitle t) {
    if (i.kind != t.kind) return false;
    if (t.tmdbId != null && i.tmdbId != null) return i.tmdbId == t.tmdbId;
    // The card may play a copy from elsewhere: its path tells nothing then.
    if (i.year != null && i.year == t.year) {
      final title = _plainTitle(i.title);
      if (title.isNotEmpty &&
          (title == _plainTitle(t.title) ||
              title == _plainTitle(t.originalTitle ?? ''))) {
        return true;
      }
    }
    return t.sources.any((s) {
      final server = _servers.where((x) => x.serverId == s.serverId);
      return server.any(
        (x) =>
            i.filePath.startsWith('${x.address}/') &&
            i.filePath.endsWith('/${s.path}'),
      );
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _lifecycle?.dispose();
    super.dispose();
  }
}

/// [LibraryQueries] of the app's library with the united catalog of the
/// user's servers (SRV-025). Without a server it only passes through.
class FamilyLibraryQueries implements LibraryQueries {
  FamilyLibraryQueries(this.base, this.family);

  final LibraryQueries base;
  final ServerFamily family;

  /// Largest page asked from [base] while merging.
  static const _all = 1 << 20;

  @override
  bool get supportsFilters => base.supportsFilters;

  bool _passThrough(LibraryQuery q) {
    family.titles(q.kind); // starts the first read
    return !family.active && family.titles(q.kind).isEmpty;
  }

  /// Titles of the servers that match [q]: only filters a title of a
  /// server can answer (year, watch state); file filters, genres, labels
  /// and ratings leave them out.
  List<LibraryItem> _extra(LibraryQuery q, List<LibraryItem> base) {
    final f = q.filter;
    if (f.genres.isNotEmpty ||
        f.categories.isNotEmpty ||
        f.tags.isNotEmpty ||
        f.ratings.isNotEmpty ||
        f.people.isNotEmpty ||
        f.favorites) {
      return const [];
    }
    return applyQuery(
      LibraryQuery(q.kind, filter: f),
      family.extra(q.kind, base),
      const {},
    );
  }

  /// [all] of [base] with the servers' titles. With [LibraryQuery.watchedLast]
  /// the [watched] ids of [base] go last again after the re-sort (UI-069);
  /// the servers' titles have no watch state here.
  List<LibraryItem> _merge(
    LibraryQuery q,
    List<LibraryItem> all, [
    Set<String> watched = const {},
  ]) {
    final kept = family.withPosters(q.kind, family.visible(all));
    final extra = _extra(q, kept);
    if (extra.isEmpty) return kept;
    final merged = [...kept, ...extra];
    // Sorts the core keeps alone (last played, rating) keep its order.
    final s = q.sort;
    final sorted =
        s.field == SortField.lastWatched || s.field == SortField.userRating
        ? merged
        : applyQuery(LibraryQuery(q.kind, sort: s), merged, const {});
    if (!q.watchedLast) return sorted;
    return watchedAfter(sorted, (i) => watched.contains(i.id));
  }

  /// Watched ids of [base] for [q], when it puts them last.
  Stream<Set<String>> _watched(LibraryQuery q) =>
      q.watchedLast ? base.watchedIds(q.kind) : Stream.value(const <String>{});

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
    if (_passThrough(query)) {
      return base.query(query, offset: offset, limit: limit);
    }
    final all = await base.query(query, limit: _all);
    final watched = await _watched(query).first;
    return _page(_merge(query, all.items, watched), offset, limit);
  }

  @override
  Stream<LibraryPage> watchQuery(
    LibraryQuery query, {
    int offset = 0,
    int limit = 100,
  }) => Stream.multi((c) {
    (List<LibraryItem>, Set<String>)? last;
    var passThrough = _passThrough(query);
    StreamSubscription<Object?>? sub;
    void emit() {
      if (last case (final l, final w)) {
        c.add(_page(_merge(query, l, w), offset, limit));
      }
    }

    void listen() {
      unawaited(sub?.cancel());
      sub = passThrough
          ? base
                .watchQuery(query, offset: offset, limit: limit)
                .listen(c.add, onError: c.addError)
          : combineLatest2(
              base.watchQuery(query, limit: _all),
              _watched(query),
              (p, w) => (p.items, w),
            ).listen((v) {
              last = v;
              emit();
            }, onError: c.addError);
    }

    void onFamily() {
      final now = _passThrough(query);
      if (now != passThrough) {
        passThrough = now;
        last = null;
        listen();
      } else if (!passThrough) {
        emit();
      }
    }

    listen();
    family.addListener(onFamily);
    c.onCancel = () {
      family.removeListener(onFamily);
      return sub?.cancel();
    };
  });

  @override
  Future<List<AlphabetEntry>> alphabetIndex(LibraryQuery query) async {
    if (_passThrough(query)) return base.alphabetIndex(query);
    final byTitle = LibraryQuery(
      query.kind,
      filter: query.filter,
      sort: LibrarySort(
        descending:
            query.sort.field == SortField.title && query.sort.descending,
      ),
    );
    final all = await base.query(byTitle, limit: _all);
    final index = alphabetOf(_merge(byTitle, all.items));
    if (!query.watchedLast) return index;
    final grouped = byTitle.withWatchedLast(true);
    return regroupedAlphabet(
      index,
      _merge(
        grouped,
        (await base.query(grouped, limit: _all)).items,
        await _watched(grouped).first,
      ),
    );
  }

  /// The servers' titles are not known to have been watched or rated here.
  @override
  Future<Map<String, int>> sortValues(ItemKind kind, SortField field) =>
      base.sortValues(kind, field);

  @override
  Future<LibraryFacets?> facets(ItemKind kind) => base.facets(kind);

  @override
  Future<ViewPrefs> viewPrefs(String view) => base.viewPrefs(view);

  @override
  Future<void> setViewPrefs(ViewPrefs prefs) => base.setViewPrefs(prefs);

  @override
  Stream<Map<String, ItemBadge>> badges(ItemKind kind) => base.badges(kind);

  @override
  Stream<Set<String>> watchedIds(ItemKind kind) => base.watchedIds(kind);
}

/// The Home rows of the app's library with the united catalog (SRV-025):
/// "recently added" takes the servers' titles in.
class FamilyHomeCatalog implements HomeCatalog {
  FamilyHomeCatalog(this.base, this.family);

  final HomeCatalog base;
  final ServerFamily family;

  @override
  Future<List<LibraryItem>> recentlyAdded(ItemKind kind, int limit) async {
    final own = family.withPosters(
      kind,
      family.visible(await base.recentlyAdded(kind, limit)),
    );
    final extra = family.extra(kind, own);
    if (extra.isEmpty) return own;
    final all = [...own, ...extra]
      ..sort(
        (a, b) => (b.addedAt?.millisecondsSinceEpoch ?? 0).compareTo(
          a.addedAt?.millisecondsSinceEpoch ?? 0,
        ),
      );
    return all.take(limit).toList();
  }

  @override
  Future<List<LibraryItem>> genreItems(String genre, int limit) async =>
      family.visible(await base.genreItems(genre, limit));

  @override
  Future<List<(SmartShelf, List<LibraryItem>)>> pinnedShelves(
    int limit, {
    bool watchedLast = false,
  }) async => [
    for (final (s, items) in await base.pinnedShelves(
      limit,
      watchedLast: watchedLast,
    ))
      (s, family.visible(items)),
  ];

  @override
  Future<List<String>> topGenres(int count) => base.topGenres(count);

  @override
  Future<List<LibraryItem>> recentlyWatchedShows(int limit) async =>
      family.visible(await base.recentlyWatchedShows(limit));
}

/// [title] without case, spaces and punctuation: «Safety Last!» of one
/// source is «Safety Last» of another.
String _plainTitle(String title) => title.toLowerCase().replaceAll(
  RegExp(r'[^\p{L}\p{N}]+', unicode: true),
  '',
);

// SPDX-License-Identifier: MPL-2.0
//
// EXT-005: the library on an Apple Watch: small pages of cards for the
// channel of the watch (watch_remote.dart). The words are in
// docs/design/watch/contract.md §1 and §3.
//
// The watch gets no paths, addresses or media keys: a picture is named by a
// hash, and where it is read from stays between Dart and Swift. Titles are
// not logged.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show StringCharacters;

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../library/library_queries.dart';
import '../profiles/profile_controller.dart';
import '../screens/home_feed.dart';
import '../services/app_services.dart';
import '../services/preferences.dart';
import '../widgets/artwork.dart' show kDemoArtScheme;
import '../widgets/artwork_image.dart';

/// FNV-1a 64 of [text] in UTF-8, 16 lowercase hex digits.
String watchHash(String text) {
  var h = 0xcbf29ce484222325;
  for (final byte in utf8.encode(text)) {
    // 64 bits, the rest is cut off.
    h = (h ^ byte) * 0x100000001b3;
  }
  String half(int v) => v.toRadixString(16).padLeft(8, '0');
  return half(h >>> 32) + half(h & 0xffffffff);
}

typedef _Page = Future<Map<String, Object?>?> Function(
  Map<Object?, Object?> args,
);

/// A picture and the title it belongs to.
typedef _Picture = ({String url, String owner});

class WatchLibrary {
  WatchLibrary(this.services);

  final AppServices services;

  static const continueLimit = 6;
  static const pageLimit = 20;
  static const episodesLimit = 30;
  static const titleLimit = 80;
  static const artLimit = 4;

  /// The search for the files of one `art` request.
  static const artTime = Duration(seconds: 4);

  ProfileController get _profiles => services.profileControl;
  Library get _library => services.library;

  /// In the language of the app: a notification has no context.
  AppLocalizations get l10n =>
      lookupAppLocalizations(services.locale.value ?? services.systemLocale());

  /// «Mute channel» of a notification (EXT-003).
  Future<void> muteChannel(String login) =>
      services.liveNotifications.muteChannel(login);

  /// What [gate] and [privacy] depend on.
  late final Listenable changes = Listenable.merge([services, _profiles]);

  /// Why the watch gets nothing now: 'starting' (not loaded), 'locked' (the
  /// app itself would ask for a PIN or a profile first); null: it does.
  String? get gate {
    if (!services.loaded) return 'starting';
    final active = _profiles.active;
    final locked =
        services.onboardingPending ||
        _profiles.locked ||
        _profiles.available && active == null ||
        _profiles.pickerPending &&
            active != null &&
            ProfileController.asksOwnPin(active);
    return locked ? 'locked' : null;
  }

  /// What the watch may keep: `scope` (whose library it is, absent without
  /// a profile), `keep` (its files may stay on the watch), `locked`.
  Future<Map<String, Object?>> privacy() async {
    if (!services.loaded) return const {};
    String? library;
    try {
      library = await _libraryId();
    } catch (e) {
      debugPrint('Watch library: no library id: ${e.runtimeType}');
    }
    // Read after the wait: a lock may have closed meanwhile.
    final active = _profiles.active, no = gate;
    return {
      if (library != null && active != null) 'scope': _scope(library, active),
      'keep': no == null && _profiles.mayLeaveApp,
      'locked': no == 'locked',
    };
  }

  /// The device the watch started a title on last.
  Future<String?> lastDevice() async {
    try {
      return await services.preferences.read(Preferences.watchLastDevice);
    } catch (e) {
      debugPrint('Watch library: no last device: ${e.runtimeType}');
      return null;
    }
  }

  /// Only the choice of the next time: without it the title plays all the
  /// same.
  Future<void> startedOn(String device) async {
    try {
      await services.preferences.write(Preferences.watchLastDevice, device);
    } catch (e) {
      debugPrint('Watch library: last device not kept: ${e.runtimeType}');
    }
  }

  /// The film or episode [id] when this mode lets the watch start it; with
  /// [shows] a show, too (a link on this device, BUG-272).
  Future<LibraryItem?> startable(String id, {bool shows = false}) async {
    final item = await _library.item(id);
    final plays =
        item?.kind == ItemKind.movie ||
        item?.kind == ItemKind.episode ||
        shows && item?.kind == ItemKind.show;
    return plays && await _allowed(id) ? item : null;
  }

  /// Null: not a library call (refresh, key, select, devices, start).
  Future<Map<String, Object?>?> answer(
    String method,
    Map<Object?, Object?> args,
  ) async {
    final _Page? page = switch (method) {
      'home' => _home,
      'list' => _list,
      'title' => _title,
      'episodes' => _episodes,
      'search' => _search,
      'art' => _art,
      _ => null,
    };
    if (page == null) return null;
    if (gate case final no?) return {'ok': false, 'no': no};
    final profile = _profiles.active?.id;
    final Map<String, Object?>? read;
    try {
      read = await page(args);
    } catch (e) {
      // The text of an error may hold a path or a title.
      debugPrint('Watch library: $method not read: ${e.runtimeType}');
      return {'ok': false, 'no': 'starting'};
    }
    // While it was read, a lock may have closed or the profile changed.
    if (gate case final no?) return {'ok': false, 'no': no};
    if (_profiles.active?.id != profile) return {'ok': false, 'no': 'starting'};
    if (read == null) return {'ok': false, 'no': 'gone'};
    return {'ok': true, 'page': read};
  }

  // ---- pages; null: there is no such thing, or not in this mode

  Future<Map<String, Object?>?> _home(Map<Object?, Object?> _) async {
    final library = await _libraryId();
    final simple = _profiles.justWatchActive;
    final (movies, shows, favorites, rows) = await (
      simple ? Future.value(false) : _has(ItemKind.movie),
      simple ? Future.value(false) : _has(ItemKind.show),
      _favorites(),
      _continue(),
    ).wait;
    return {
      'scope': _scope(library, _profiles.active),
      'keep': gate == null && _profiles.mayLeaveApp,
      'sections': [
        if (movies) 'movies',
        if (shows) 'shows',
        if (movies || shows) 'recent',
        if (favorites.isNotEmpty) 'favorites',
      ],
      'search': !simple && !_profiles.searchLocked && (movies || shows),
      'continue': [
        for (final e in rows.take(continueLimit))
          _card(library, e.item!, show: e.show, progress: e.progress),
      ],
    };
  }

  Future<Map<String, Object?>?> _list(Map<Object?, Object?> args) async {
    final of = args['of'], offset = _offset(args);
    if (offset == null) return null;
    if (_profiles.justWatchActive && of != 'favorites') return null;
    switch (of) {
      case 'movies' || 'shows':
        final page = await LibraryQueries.forLibrary(_library).query(
          LibraryQuery(of == 'movies' ? ItemKind.movie : ItemKind.show),
          offset: offset,
          limit: pageLimit,
        );
        return _items(page.items, offset, page.total);
      case 'recent':
        final catalog = homeCatalogFor(_library);
        final (movies, shows) = await (
          catalog.recentlyAdded(ItemKind.movie, pageLimit),
          catalog.recentlyAdded(ItemKind.show, pageLimit),
        ).wait;
        final all = newestFirst([...movies, ...shows]).take(pageLimit).toList();
        return _items(all.skip(offset).toList(), offset, all.length);
      case 'favorites':
        final all = await _favorites();
        return _items(
          all.skip(offset).take(pageLimit).toList(),
          offset,
          all.length,
        );
    }
    return null;
  }

  Future<Map<String, Object?>?> _title(Map<Object?, Object?> args) async {
    final id = args['id'];
    if (id is! String) return null;
    final item = await _library.item(id);
    if (item == null || item.kind == ItemKind.track) return null;
    if (!await _allowed(id)) return null;
    final library = await _libraryId();
    if (item.kind == ItemKind.show) {
      final episodes = await showEpisodes(id);
      final next = showContinueTarget(episodes.episodes)?.episode;
      return {
        'card': _card(library, item),
        if (next != null)
          'play': _card(
            library,
            next.item,
            show: item,
            progress: next.progress,
          ),
        if (episodes.episodes.isNotEmpty && !_profiles.justWatchActive)
          'seasons': _seasons(episodes),
      };
    }
    final show = await _showOf(item);
    final play = _card(
      library,
      item,
      show: show,
      progress: await _library.progress(id),
    );
    // An episode opens the page of its show, with itself to play. The «just
    // watch» mode has no such page: the show may not be on its screen.
    if (show == null || _profiles.justWatchActive) {
      return {'card': play, 'play': play};
    }
    return {
      'card': _card(library, show),
      'play': play,
      'seasons': _seasons(await showEpisodes(show.id)),
    };
  }

  static List<Map<String, Object?>> _seasons(ShowEpisodes episodes) => [
    for (final n in episodes.seasons)
      {'n': n, 'count': episodes.inSeason(n).length},
  ];

  Future<Map<String, Object?>?> _episodes(Map<Object?, Object?> args) async {
    final id = args['id'], season = args['season'], offset = _offset(args);
    if (id is! String || season is! int || offset == null) return null;
    if (_profiles.justWatchActive) return null;
    final show = await _library.item(id);
    if (show?.kind != ItemKind.show) return null;
    final all = (await showEpisodes(id)).inSeason(season);
    if (all.isEmpty) return null;
    final library = await _libraryId();
    return {
      'items': [
        for (final e in all.skip(offset).take(episodesLimit))
          _card(library, e.item, show: show, progress: e.progress),
      ],
      'offset': offset,
      'total': all.length,
    };
  }

  Future<Map<String, Object?>?> _search(Map<Object?, Object?> args) async {
    final text = args['q'];
    if (_profiles.justWatchActive || _profiles.searchLocked) return null;
    if (text is! String) return null;
    final q = text.trim();
    if (q.isEmpty || q.characters.length > titleLimit) return null;
    final groups = await _library.searchGrouped(q, perGroup: pageLimit);
    List<LibraryItem> of(ItemKind kind) => [
      for (final g in groups)
        if (g.kind == kind) ...g.items,
    ];
    // The best film, the best show, and so on: neither hides the other.
    final movies = of(ItemKind.movie), shows = of(ItemKind.show);
    final all = [
      for (var i = 0; i < math.max(movies.length, shows.length); i++) ...[
        if (i < movies.length) movies[i],
        if (i < shows.length) shows[i],
      ],
    ].take(pageLimit).toList();
    return _items(all, 0, all.length);
  }

  /// `files` maps a key to a file, a loopback address or `asset:…`; Swift
  /// reads it. A key in no list was not found in time: to be asked again.
  Future<Map<String, Object?>?> _art(Map<Object?, Object?> args) async {
    final items = args['items'], shape = args['shape'];
    if (items is! List || items.isEmpty) return null;
    if (shape != 'poster' && shape != 'wide') return null;
    final files = <String, String>{}, none = <String>{}, stale = <String>{};
    final library = await _libraryId();
    Future<void> find(String id, String key) async {
      final item = await _library.item(id);
      final picture = item == null || !await _allowed(id)
          ? null
          : _picture(item, await _showOf(item), '$shape');
      if (picture == null) {
        none.add(key);
      } else if (_artKey(library, '$shape', picture) != key) {
        stale.add(key);
      } else {
        final file = await _source(picture.url, shape == 'poster' ? 180 : 400);
        if (file == null) {
          none.add(key);
        } else {
          files[key] = file;
        }
      }
    }

    await Future.wait([
      for (final ask in items.take(artLimit))
        if (ask case {'id': final String id, 'key': final String key})
          find(id, key).catchError((Object e) {
            debugPrint('Watch library: no picture: ${e.runtimeType}');
          }),
    ]).timeout(artTime, onTimeout: () => const []);
    // Copies: a late file must not change the answer on its way.
    return {
      'files': {...files},
      'none': [...none],
      'stale': [...stale],
    };
  }

  // ---- parts

  String? _known;

  /// Throws when it was never read.
  Future<String> _libraryId() async {
    try {
      return _known = await services.sync.libraryId().timeout(
        const Duration(seconds: 2),
      );
    } catch (_) {
      if (_known case final known?) return known;
      rethrow;
    }
  }

  static String _scope(String library, LibraryProfile? p) =>
      watchHash('$library|${p?.id ?? ''}|${p?.syncId ?? ''}');

  static int? _offset(Map<Object?, Object?> args) => switch (args['offset']) {
    null => 0,
    final int n when n >= 0 => n,
    _ => null,
  };

  Future<bool> _has(ItemKind kind) async =>
      (await LibraryQueries.forLibrary(
        _library,
      ).query(LibraryQuery(kind), limit: 1)).total >
      0;

  HomeFeed get _feed => HomeFeed(_library, hidden: services.continueHidden);

  Future<List<ContinueEntry>> _continue() async => [
    for (final e in await _feed.continueRow(extra: const []).first)
      if (e.item != null && e.item!.kind != ItemKind.track) e,
  ];

  /// Films, shows and episodes; tracks are not for the watch.
  Future<List<LibraryItem>> _favorites() async => switch (_library) {
    final LibraryLists l => [
      for (final i in await l.favorites().first)
        if (i.kind != ItemKind.track) i,
    ],
    _ => const [],
  };

  /// The episodes of [show] in its order, with progress.
  Future<ShowEpisodes> showEpisodes(String show) async {
    final library = _library;
    if (library is LibraryEpisodes) {
      return (library as LibraryEpisodes).showEpisodes(show).first;
    }
    final items = await library.episodes(show).first;
    return orderEpisodes(
      items,
      progress: {for (final i in items) i.id: ?await library.progress(i.id)},
    );
  }

  Future<LibraryItem?> _showOf(LibraryItem item) async => switch (item.showId) {
    final show? when item.kind == ItemKind.episode => _library.item(show),
    _ => null,
  };

  /// The «just watch» mode (UI-047) opens only what its one screen has.
  Future<bool> _allowed(String id) async {
    if (!_profiles.justWatchActive) return true;
    final favorites = await _favorites();
    if (favorites.any((f) => f.id == id)) return true;
    if ((await _continue()).any((e) => e.id == id)) return true;
    if ((await _feed.upNext().first).any((e) => e.episode.id == id)) {
      return true;
    }
    // The episode a favourite show starts with.
    final show = (await _library.item(id))?.showId;
    if (show == null || !favorites.any((f) => f.id == show)) return false;
    final next = showContinueTarget((await showEpisodes(show)).episodes);
    return next?.episode.item.id == id;
  }

  /// A page of [items] without progress: reading it for each is slow.
  Future<Map<String, Object?>> _items(
    List<LibraryItem> items,
    int offset,
    int total,
  ) async {
    final library = await _libraryId();
    final shows = <String, LibraryItem?>{};
    for (final i in items) {
      final show = i.showId;
      if (show != null && !shows.containsKey(show)) {
        shows[show] = await _showOf(i);
      }
    }
    return {
      'items': [
        for (final i in items) _card(library, i, show: shows[i.showId]),
      ],
      'offset': offset,
      'total': total,
    };
  }

  static String _short(String text) {
    final c = text.characters;
    return c.length <= titleLimit ? text : '${c.take(titleLimit - 1)}…';
  }

  static Map<String, Object?> _card(
    String library,
    LibraryItem item, {
    LibraryItem? show,
    Progress? progress,
  }) {
    final episode = item.kind == ItemKind.episode;
    final p = progress;
    final length = p != null && p.durationMs > 0
        ? p.durationMs
        : item.durationMs ?? 0;
    final seen = p != null && (p.watched || p.fraction > continueWatchingMax);
    final at = seen ? 0 : resumePositionMs(p);
    final poster = _picture(item, show, 'poster');
    final wide = _picture(item, show, 'wide');
    return {
      'id': item.id,
      'kind': item.kind.name,
      'title': _short(show?.title ?? item.title),
      if (!episode) 'year': ?item.year,
      if (episode && show != null && item.title.isNotEmpty)
        'name': _short(item.title),
      if (episode) ...{'season': ?item.season, 'episode': ?item.episode},
      if (at > 0 && length > 0) ...{
        'pct': (at * 100 / length).round().clamp(1, 99),
        'leftMs': math.max(0, length - at),
      },
      if (length > 0) 'durMs': length,
      if (seen) 'seen': true,
      if (poster != null) 'art': _artKey(library, 'poster', poster),
      if (wide != null) 'wide': _artKey(library, 'wide', wide),
    };
  }

  /// The poster of an episode is that of its show; its wide picture is its
  /// own, else the show's. The drawn art of the demo is no picture.
  static _Picture? _picture(LibraryItem item, LibraryItem? show, String shape) {
    _Picture? of(LibraryItem? i) {
      final url = shape == 'poster' ? i?.posterUrl : i?.backdropUrl;
      if (i == null || url == null || url.isEmpty) return null;
      return url.startsWith(kDemoArtScheme) ? null : (url: url, owner: i.id);
    }

    if (item.kind != ItemKind.episode) return of(item);
    return (shape == 'wide' ? of(item) : null) ?? of(show);
  }

  /// The address of a loopback picture holds a token of this process, so
  /// the title names it.
  static String _artKey(String library, String shape, _Picture p) => watchHash(
    '1|$shape|${isLoopbackUrl(p.url) ? '$library/${p.owner}' : p.url}',
  );

  /// Where Swift reads [url]; null: it cannot be had.
  static Future<String?> _source(String url, int width) async {
    if (isLoopbackUrl(url) || url.startsWith(kAssetArtScheme)) return url;
    if (url.startsWith('http://') || url.startsWith('https://')) {
      return appArtworkCache?.resolve(url, width: width);
    }
    return url.startsWith('file://') ? Uri.parse(url).toFilePath() : url;
  }
}

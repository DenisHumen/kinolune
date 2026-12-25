// SPDX-License-Identifier: MPL-2.0
//
// The music library as the car shows it (MUS-014): lists of short rows, cut
// to what CarPlay takes. Pure: a snapshot of the library in, pages out;
// lib/platform/carplay.dart sends them over the channel.
//
// CarPlay gives an audio app a few tabs, a limited number of rows (fewer
// while the car moves) and five screens in depth, Now Playing included. So
// the deepest way is tab → letters → artist → album → Now Playing.

import 'dart:math';

import '../../integration/library.dart';
import '../../l10n/l10n.dart';
import 'smart_playlists.dart';

/// What a tap on a row does.
enum CarPlayItemKind {
  /// Opens the page [CarPlayItem.id].
  page,

  /// Plays the page from this track.
  track,

  /// Plays the page in a random order.
  shuffle,
}

/// A row of a list.
class CarPlayItem {
  const CarPlayItem({
    required this.id,
    required this.title,
    required this.kind,
    this.subtitle,
    this.art,
    this.track,
  });

  final String id;
  final String title;
  final CarPlayItemKind kind;
  final String? subtitle;

  /// The address of the cover; asked for with `cover`.
  final String? art;

  /// The library id of the track, for the «playing» mark.
  final String? track;

  Map<String, Object?> toMap() => {
    'id': id,
    'title': title,
    'kind': kind.name,
    'subtitle': subtitle,
    'art': art,
    'track': track,
  };
}

/// A list.
class CarPlayPage {
  const CarPlayPage({
    required this.id,
    required this.title,
    required this.items,
    required this.empty,
  });

  final String id;
  final String title;
  final List<CarPlayItem> items;

  /// Shown instead of the rows when there are none.
  final String empty;

  Map<String, Object?> toMap() => {
    'id': id,
    'title': title,
    'items': [for (final i in items) i.toMap()],
    'empty': empty,
  };
}

/// Tracks to play and where from.
typedef CarPlayQueue = ({
  List<MusicTrack> tracks,
  int index,
  bool shuffle,
  String source,
});

/// The pages of one state of the library.
class CarPlayPages {
  CarPlayPages({
    required this.l10n,
    required this.index,
    required this.playlistItems,
    this.favoriteIds = const [],
    this.playlists = const [],
    this.smartPlaylists = const [],
  });

  static const recent = 'recent';
  static const albums = 'albums';
  static const artists = 'artists';
  static const playlistsTab = 'playlists';
  static const favorites = 'favorites';

  /// Albums of «Recently played»: a short list, not the whole history.
  static const recentLimit = 30;

  final AppLocalizations l10n;
  final MusicIndex index;

  /// Favorites of the library, newest first (tracks among other things).
  final List<String> favoriteIds;
  final List<MusicPlaylist> playlists;
  final List<SmartPlaylist> smartPlaylists;

  /// Tracks of an audio playlist.
  final Future<List<LibraryItem>> Function(String id) playlistItems;

  late final Map<String, MusicTrack> _byId = {
    for (final t in index.tracks) t.id: t,
  };

  /// The tabs, at most [tabs] of them with at most [limit] rows each. With
  /// no tab left for the favorites they come first among the playlists.
  List<CarPlayPage> root({required int tabs, required int limit}) {
    final own = tabs >= 5;
    return [
      _recent(limit),
      _albums(limit),
      _artists(limit),
      _playlists(limit, withFavorites: !own),
      if (own) _tracks(favorites, l10n.homeFavorites, _favorites, limit),
    ].take(max(tabs, 0)).toList();
  }

  /// The page [id] with at most [limit] rows; null when it is gone.
  Future<CarPlayPage?> page(
    String id, {
    required int limit,
    bool favoritesTab = false,
  }) async {
    switch (id) {
      case recent:
        return _recent(limit);
      case albums:
        return _albums(limit);
      case artists:
        return _artists(limit);
      case playlistsTab:
        return _playlists(limit, withFavorites: !favoritesTab);
    }
    final (kind, key) = _split(id);
    switch (kind) {
      case albums:
        final part = _part(key, index.albums);
        return part == null
            ? null
            : _page(
                id,
                _range(part, _albumTitle),
                part.take(limit).map(_albumRow),
              );
      case artists:
        final part = _part(key, index.artists);
        return part == null
            ? null
            : _page(
                id,
                _range(part, (a) => a.name),
                part.take(limit).map(_artistRow),
              );
      case 'artist':
        return _artist(id, key, limit);
    }
    final list = await _list(id);
    return list == null
        ? null
        : _tracks(id, list.title, list.tracks, limit, art: kind != 'album');
  }

  /// What a tap on [item] of the page [id] plays; null when it is gone.
  Future<CarPlayQueue?> queue(String id, String item) async {
    final list = await _list(id);
    if (list == null || list.tracks.isEmpty) return null;
    final tracks = list.tracks;
    if (item == CarPlayItemKind.shuffle.name) {
      return (tracks: tracks, index: 0, shuffle: true, source: list.title);
    }
    // The place and the id: a playlist may hold a track twice, and the
    // library may have changed since the page was shown.
    final (place, track) = _split(item);
    var i = int.tryParse(place) ?? -1;
    if (i < 0 || i >= tracks.length || tracks[i].id != track) {
      i = tracks.indexWhere((t) => t.id == track);
    }
    return i < 0
        ? null
        : (tracks: tracks, index: i, shuffle: false, source: list.title);
  }

  // -- tabs -------------------------------------------------------------------

  CarPlayPage _recent(int limit) => _page(
    recent,
    l10n.musicRecentlyPlayed,
    index
        .recentlyPlayedAlbums(limit: min(limit, recentLimit))
        .take(limit)
        .map(_albumRow),
    empty: index.isEmpty ? null : l10n.carplayNothingPlayed,
  );

  CarPlayPage _albums(int limit) => _page(
    albums,
    l10n.musicSectionAlbums,
    _rows(albums, index.albums, limit, _albumTitle, _albumRow),
  );

  CarPlayPage _artists(int limit) => _page(
    artists,
    l10n.musicSectionArtists,
    _rows(artists, index.artists, limit, (a) => a.name, _artistRow),
  );

  CarPlayPage _playlists(int limit, {required bool withFavorites}) {
    final favorite = withFavorites ? _favorites : const <MusicTrack>[];
    return _page(
      playlistsTab,
      l10n.musicSectionPlaylists,
      [
        if (favorite.isNotEmpty)
          CarPlayItem(
            id: favorites,
            kind: CarPlayItemKind.page,
            title: l10n.homeFavorites,
            subtitle: l10n.musicTrackCount(favorite.length),
            art: _art(favorite.first),
          ),
        for (final p in smartPlaylists)
          CarPlayItem(
            id: 'smart:${p.id}',
            kind: CarPlayItemKind.page,
            title: p.name,
            subtitle: l10n.musicPlaylistTrackCount(
              p.evaluate(index.tracks).length,
            ),
          ),
        for (final p in playlists)
          CarPlayItem(
            id: 'playlist:${p.id}',
            kind: CarPlayItemKind.page,
            title: p.name,
            subtitle: l10n.musicPlaylistTrackCount(p.trackCount),
          ),
      ].take(limit),
      empty: l10n.musicPlaylistsEmpty,
    );
  }

  List<MusicTrack> get _favorites => [for (final id in favoriteIds) ?_byId[id]];

  // -- pages ------------------------------------------------------------------

  CarPlayPage? _artist(String id, String key, int limit) {
    final a = index.artists.where((a) => a.key == key).firstOrNull;
    if (a == null) return null;
    return _page(
      id,
      a.name,
      [
        if (a.tracks.length > 1) _shuffleRow,
        for (final x in [...a.albums, ...a.appearsOn]) _albumRow(x),
      ].take(limit),
    );
  }

  /// The tracks behind a page that plays.
  Future<({String title, List<MusicTrack> tracks})?> _list(String id) async {
    if (id == favorites) {
      return (title: l10n.homeFavorites, tracks: _favorites);
    }
    final (kind, key) = _split(id);
    switch (kind) {
      case 'album':
        final a = index.albumByKey(key);
        return a == null ? null : (title: _albumTitle(a), tracks: a.tracks);
      case 'artist':
        final a = index.artists.where((a) => a.key == key).firstOrNull;
        return a == null ? null : (title: a.name, tracks: a.tracks);
      case 'smart':
        final p = smartPlaylists.where((p) => p.id == key).firstOrNull;
        return p == null
            ? null
            : (title: p.name, tracks: p.evaluate(index.tracks));
      case 'playlist':
        final p = playlists.where((p) => p.id == key).firstOrNull;
        if (p == null) return null;
        return (
          title: p.name,
          tracks: [
            for (final i in await playlistItems(p.id))
              _byId[i.id] ?? MusicTrack.fromItem(i),
          ],
        );
    }
    return null;
  }

  CarPlayPage _tracks(
    String id,
    String title,
    List<MusicTrack> tracks,
    int limit, {
    bool art = true,
  }) => _page(
    id,
    title,
    [
      if (tracks.length > 1) _shuffleRow,
      // The rows past the limit are not shown, but they play.
      for (final (i, t) in tracks.take(limit).indexed)
        CarPlayItem(
          id: '$i:${t.id}',
          kind: CarPlayItemKind.track,
          title: t.title,
          subtitle: t.artist,
          art: art ? _art(t) : null,
          track: t.id,
        ),
    ].take(limit),
    empty: id == favorites ? l10n.carplayNoFavorites : null,
  );

  // -- rows -------------------------------------------------------------------

  CarPlayPage _page(
    String id,
    String title,
    Iterable<CarPlayItem> items, {
    String? empty,
  }) => CarPlayPage(
    id: id,
    title: title,
    items: items.toList(),
    empty: empty ?? l10n.musicEmptyTitle,
  );

  CarPlayItem get _shuffleRow => CarPlayItem(
    id: CarPlayItemKind.shuffle.name,
    kind: CarPlayItemKind.shuffle,
    title: l10n.musicShuffleAll,
  );

  CarPlayItem _albumRow(MusicAlbum a) => CarPlayItem(
    id: 'album:${a.key}',
    kind: CarPlayItemKind.page,
    title: _albumTitle(a),
    subtitle: a.artist ?? l10n.musicUnknownArtist,
    art: a.artUrl,
  );

  CarPlayItem _artistRow(MusicArtist a) => CarPlayItem(
    id: 'artist:${a.key}',
    kind: CarPlayItemKind.page,
    title: a.name,
    subtitle: a.albums.isEmpty
        ? l10n.musicTrackCount(a.tracks.length)
        : l10n.musicAlbumCount(a.albums.length),
    art: a.artUrl,
  );

  String _albumTitle(MusicAlbum a) => a.title ?? l10n.musicUnknownAlbum;

  static String? _art(MusicTrack t) => t.item.posterUrl ?? t.coverUrl;

  // -- long lists -------------------------------------------------------------

  /// The rows of a sorted list; one longer than [limit] comes as ranges of
  /// letters («A – K»), so its end can be reached too.
  static Iterable<CarPlayItem> _rows<T>(
    String id,
    List<T> list,
    int limit,
    String Function(T) title,
    CarPlayItem Function(T) row,
  ) {
    if (limit <= 0) return const [];
    if (list.length <= limit) return list.map(row);
    final parts = min((list.length / limit).ceil(), limit);
    final size = min((list.length / parts).ceil(), limit);
    return [
      for (
        var from = 0;
        from < list.length && from < parts * size;
        from += size
      )
        CarPlayItem(
          id: '$id:$from+$size',
          kind: CarPlayItemKind.page,
          title: _range(
            list.sublist(from, min(from + size, list.length)),
            title,
          ),
        ),
    ];
  }

  static List<T>? _part<T>(String key, List<T> list) {
    final m = RegExp(r'^(\d+)\+(\d+)$').firstMatch(key);
    if (m == null) return null;
    final from = int.parse(m[1]!);
    if (from >= list.length) return null;
    return list.sublist(from, min(from + int.parse(m[2]!), list.length));
  }

  static String _range<T>(List<T> part, String Function(T) title) {
    final a = _letter(title(part.first)), b = _letter(title(part.last));
    return a == b ? a : '$a – $b';
  }

  static String _letter(String title) {
    final t = title.trim();
    return t.isEmpty ? '#' : String.fromCharCode(t.runes.first).toUpperCase();
  }

  /// `kind:key`; the key may hold colons itself.
  static (String, String) _split(String id) {
    final i = id.indexOf(':');
    return i < 0 ? (id, '') : (id.substring(0, i), id.substring(i + 1));
  }
}

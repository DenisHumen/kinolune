// SPDX-License-Identifier: MPL-2.0
//
// Pages of the music library (MUS-004, 01 §4.11): album (format badge,
// discs, more by the artist), artist (popular tracks, albums, appears on)
// and a track list (genre, composer, folder, mix, playlist). Albums and
// playlists of network tracks can be downloaded for offline (NET-019);
// playlists of a music server (MUS-012) are marked and not edited here.
// An album and a track can be deleted from their source (LIB-029): the
// album menu (album_menu.dart), «Удалить альбом» in the «•••» of the album
// page and «Удалить» in the track menu.
//
// DSN-054: every page opens out of the cover that was touched and is lit by
// it; one white button, the rest are quiet round ones and the «•••» menu.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../features/music/playlist_actions.dart';
import '../../integration/library.dart';
import '../../l10n/l10n.dart';
import '../../offline/offline_ui.dart';
import '../../services/app_services.dart';
import '../../shell/film_route.dart' show filmRoute;
import '../../theme/kinolune_theme.dart';
import '../../widgets/artwork.dart';
import '../../widgets/cards.dart';
import '../../widgets/focusable.dart';
import '../../widgets/format.dart';
import '../detail_actions.dart';
import '../../widgets/local_pictures.dart';
import 'album_menu.dart';
import 'music_dialog.dart';
import 'music_play.dart';
import 'playlist_io.dart';
import 'music_widgets.dart';
import '../../widgets/long_press_menu.dart';
import '../../widgets/undo_snack.dart';
import '../media_delete_ui.dart';

void openAlbum(BuildContext context, MusicIndex index, MusicAlbum album) =>
    Navigator.of(context).push(
      filmRoute(
        context,
        coverOrigin(album.artSeed),
        (_) => AlbumScreen(index: index, album: album),
      ),
    );

void openArtist(BuildContext context, MusicIndex index, MusicArtist artist) =>
    Navigator.of(context).push(
      filmRoute(
        context,
        artistOrigin(artist.name),
        (_) => ArtistScreen(index: index, artist: artist),
      ),
    );

void openTrackList(
  BuildContext context, {
  required String overline,
  required String title,
  required List<MusicTrack> tracks,
  LibraryItem? artItem,
  String? coverUrl,
  String? artSeed,
}) => Navigator.of(context).push(
  filmRoute(
    context,
    coverOrigin(artSeed ?? title),
    (_) => TrackListScreen(
      overline: overline,
      title: title,
      tracks: tracks,
      artItem: artItem,
      coverUrl: coverUrl,
      artSeed: artSeed ?? title,
    ),
  ),
);

/// A track row that plays [list] from [i] ([source] names the list in the
/// queue); long press or right click opens the track menu: Play Next, Add
/// to Queue, Add to playlist (MUS-003). [onRemove]: the list is the user's
/// own playlist, the menu takes the track out of it (BUG-295).
Widget musicTrackRow(
  BuildContext context,
  List<MusicTrack> list,
  int i, {
  bool showArt = false,
  bool badge = false,
  int? number,
  String? subtitle,
  String? source,
  ValueChanged<MusicTrack>? onRemove,
}) {
  final t = list[i];
  final music = libraryMusic(Services.read(context).library);
  return TrackTile(
    key: ValueKey('track-${t.id}'),
    track: t.item,
    showArt: showArt,
    number: number,
    subtitle: subtitle,
    badge: badge ? t.formatLabel : null,
    onTap: () => playMusic(context, list, index: i, source: source),
    onContextMenu: (at) => showTrackMenu(
      context,
      music,
      t,
      position: at,
      onRemove: onRemove == null ? null : () => onRemove(t),
    ),
  );
}

/// The track menu in the UI-063 style (long press, right click, the menu
/// key or a held OK): the cover lifts into a preview (title, artists,
/// album) with a quick row (Play, Play Next, Add to Queue), «Add to
/// playlist» when the library keeps playlists, «Убрать из плейлиста» with
/// [onRemove] (a track of the user's playlist) and «Удалить» (LIB-029) in
/// red at the bottom, not on a kid profile: greyed out with «только
/// чтение» when the source of the track cannot be written. [position] is
/// where the gesture was (global).
Future<void> showTrackMenu(
  BuildContext context,
  LibraryMusic music,
  MusicTrack track, {
  Offset? position,
  VoidCallback? onRemove,
}) async {
  final l = context.l10n;
  final services = Services.read(context);
  final delete = services.profileControl.restricted
      ? MediaDeleteOffer.none
      : await mediaDeleteOffer(services.library, [track.item]);
  if (!context.mounted) return;
  final readOnly = delete == MediaDeleteOffer.readOnly;
  LongPressMenuAction<String> entry(
    Key key,
    String a,
    IconData icon,
    String label,
  ) => LongPressMenuAction(
    value: a,
    key: key,
    icon: icon,
    label: label,
    destructive: a == 'delete',
    enabled: !(a == 'delete' && readOnly),
    note: a == 'delete' && readOnly ? l.libraryDeleteReadOnlyNote : null,
  );
  final choice = await showLongPressMenu<String>(
    context,
    label: l.commonCardMenuLabel(track.title),
    origin: position ?? centreOfScreen(context),
    preview: LongPressMenuPreview(
      aspectRatio: 1,
      art: Builder(
        builder: (context) => Artwork(
          url: posterOf(context, track.item) ?? track.coverUrl,
          seed: track.albumId ?? track.id,
          style: ArtStyle.album,
        ),
      ),
      title: track.title,
      subtitle: [
        if (track.artists.isNotEmpty) track.artists.join(', '),
        ?track.item.album,
      ].join(' · '),
    ),
    quick: [
      entry(
        const ValueKey('track-menu-play'),
        'play',
        Icons.play_arrow_rounded,
        l.musicPlay,
      ),
      entry(
        const ValueKey('track-menu-next'),
        'next',
        Icons.playlist_play_rounded,
        l.musicPlayNext,
      ),
      entry(
        const ValueKey('track-menu-queue'),
        'queue',
        Icons.queue_music_rounded,
        l.musicAddToQueue,
      ),
    ],
    sections: [
      [
        if (music.hasMusicPlaylists)
          entry(
            const ValueKey('track-menu-playlist'),
            'playlist',
            Icons.playlist_add_rounded,
            l.musicAddToPlaylist,
          ),
        if (onRemove != null)
          entry(
            const ValueKey('track-menu-remove'),
            'remove',
            Icons.playlist_remove_rounded,
            l.musicPlaylistRemoveTrack,
          ),
      ],
      [
        if (delete != MediaDeleteOffer.none)
          entry(
            const ValueKey('track-menu-delete'),
            'delete',
            Icons.delete_forever_outlined,
            l.libraryDeleteAction,
          ),
      ],
    ],
  );
  if (!context.mounted) return;
  switch (choice) {
    case 'play':
      playMusic(context, [track], source: track.title);
    case 'next':
      await queueMusic(context, [track], next: true);
    case 'queue':
      await queueMusic(context, [track], next: false);
    case 'playlist':
      await showAddToMusicPlaylist(context, music, track);
    case 'remove':
      onRemove?.call();
    case 'delete':
      await confirmDeleteMedia(context, track.item);
  }
}

/// The middle of the screen, global: where a menu opened without a
/// gesture position grows from.
Offset centreOfScreen(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  return Offset(size.width / 2, size.height / 2);
}

/// Picks an audio playlist (or makes a new one) and adds [track] to it.
Future<void> showAddToMusicPlaylist(
  BuildContext context,
  LibraryMusic music,
  MusicTrack track,
) async {
  final playlists = await music.musicPlaylists().first;
  if (!context.mounted) return;
  final l = context.l10n;
  final name = TextEditingController();
  final own = [
    for (final p in playlists)
      // MUS-012: a server's playlist is changed on the server.
      if (!p.fromServer) p,
  ];
  final chosen = await showMusicDialog<Object>(
    context,
    (context) => MusicDialog(
      title: l.musicAddToPlaylist,
      action: l.libraryPlaylistCreate,
      onAction: () => Navigator.pop(context, name.text.trim()),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (own.isEmpty)
            Text(
              l.musicPlaylistsEmpty,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          for (final p in own)
            TrackRow(
              key: ValueKey('music-add-to-${p.id}'),
              title: p.name,
              subtitle: l.musicPlaylistTrackCount(p.trackCount),
              art: PlaylistCovers(
                music: music,
                playlist: p,
                builder: (covers) => PlaylistArt(name: p.name, covers: covers),
              ),
              onTap: () => Navigator.pop(context, p),
            ),
          const SizedBox(height: 14),
          MusicField(
            fieldKey: const ValueKey('track-playlist-name'),
            name: l.libraryPlaylistNew,
            controller: name,
            // Nothing to pick: the name is the only way on.
            autofocus: own.isEmpty,
            onSubmitted: (v) => Navigator.pop(context, v.trim()),
          ),
        ],
      ),
    ),
  );
  name.dispose();
  if (!context.mounted) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final MusicPlaylist playlist;
  switch (chosen) {
    case final MusicPlaylist p:
      playlist = p;
    case final String n when n.isNotEmpty:
      playlist = await music.createMusicPlaylist(n);
    default:
      return;
  }
  final added = await music.addToMusicPlaylist(playlist.id, track.id);
  if (!context.mounted) return;
  messenger
    ?..removeCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(
          added
              ? l.libraryPlaylistAdded(playlist.name)
              : l.libraryPlaylistAlready(playlist.name),
        ),
      ),
    );
}

/// «Слушать»: the one white button of a page of music.
Widget _playButton(
  BuildContext context,
  List<MusicTrack> tracks, {
  String? source,
}) {
  final d = KDensity.of(context);
  return KButton(
    key: const ValueKey('music-play'),
    label: context.l10n.musicPlay,
    icon: Icons.play_arrow_rounded,
    primary: true,
    lens: true,
    expand: CoverHero.stacked(context),
    autofocus: !d.isPhone,
    onPressed: tracks.isEmpty
        ? null
        : () => playMusic(context, tracks, source: source),
  );
}

Widget _shuffleButton(
  BuildContext context,
  List<MusicTrack> tracks, {
  String? source,
}) => DetailRoundButton(
  key: const ValueKey('music-shuffle'),
  icon: Icons.shuffle_rounded,
  label: context.l10n.commonShuffle,
  onPressed: tracks.isEmpty
      ? null
      : () => playMusic(context, tracks, shuffle: true, source: source),
);

/// «Следующими» and «В очередь» of a «•••» menu.
DetailMenuSection _queueSection(
  BuildContext context,
  List<MusicTrack> tracks,
) => DetailMenuSection([
  if (tracks.isNotEmpty) ...[
    DetailMenuEntry(
      key: const ValueKey('music-more-next'),
      icon: Icons.playlist_play_rounded,
      label: context.l10n.musicPlayNext,
      onPick: () => queueMusic(context, tracks, next: true),
    ),
    DetailMenuEntry(
      key: const ValueKey('music-more-queue'),
      icon: Icons.queue_music_rounded,
      label: context.l10n.musicAddToQueue,
      onPick: () => queueMusic(context, tracks, next: false),
    ),
  ],
]);

class AlbumScreen extends StatelessWidget {
  const AlbumScreen({super.key, required this.index, required this.album});

  final MusicIndex index;
  final MusicAlbum album;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final tracks = album.tracks;
    final format = album.formatLabel;
    final artist = album.artist == null
        ? null
        : index.artistNamed(album.artist!);
    final more = [
      for (final a in artist?.albums ?? const <MusicAlbum>[])
        if (a.key != album.key) a,
    ];
    final discs = album.isMultiDisc ? album.discs : const [1];
    final title = albumTitle(l, album);
    final artUrl = coverOf(context, album.artItem, album.artUrl);
    return MusicPage(
      slivers: [
        SliverToBoxAdapter(
          child: CoverPageHeader(
            art: Artwork(
              url: artUrl,
              seed: album.artSeed,
              style: ArtStyle.album,
            ),
            artUrl: artUrl,
            artSeed: album.artSeed,
            // «Album» goes without saying.
            overline: switch (album.albumType) {
              'Single' => l.musicSingleLabel,
              'EP' => l.musicEpLabel,
              _ => null,
            },
            title: title,
            link: HeaderLink(
              key: const ValueKey('music-album-artist'),
              label: albumArtist(l, album),
              // On a TV the way is in «•••»: one more stop above the button
              // would stand in the way of the remote.
              onTap: artist == null || d.isTv
                  ? null
                  : () => openArtist(context, index, artist),
            ),
            facts: [
              if (album.year != null) '${album.year}',
              l.musicTrackCount(tracks.length),
              formatRuntime(l, album.durationMs),
            ].where((s) => s.isNotEmpty).join('  ·  '),
            // META-021: MusicBrainz genres, label and first release.
            details: [
              if (album.genres.isNotEmpty) album.genres.join(', '),
              ?album.label,
              if (album.originalYear != null &&
                  album.year != null &&
                  album.originalYear! < album.year!)
                l.musicFirstReleased(album.originalYear!),
            ].join('  ·  '),
            badges: [
              if (format != null) FormatBadge(format, hiRes: album.isHiRes),
            ],
            primary: _playButton(context, tracks, source: title),
            round: [
              _shuffleButton(context, tracks, source: title),
              // NET-019: the album's network tracks on the device.
              ?offlineListButton(
                context,
                key: const ValueKey('music-album-download'),
                label: l.offlineDownloadAlbum,
                items: [for (final t in tracks) t.item],
                round: true,
              ),
              _AlbumMore(index: index, album: album, artist: artist),
            ],
          ),
        ),
        for (final disc in discs) ...[
          if (discs.length > 1)
            SliverPadding(
              padding: musicPagePadding(d),
              sliver: SliverToBoxAdapter(
                child: Padding(
                  key: ValueKey('disc-$disc'),
                  padding: const EdgeInsets.fromLTRB(10, 16, 10, 6),
                  child: Row(
                    children: [
                      Text(
                        l.musicDisc(disc),
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          SliverPadding(
            padding: musicPagePadding(d),
            sliver: SliverList.list(
              children: [
                for (var i = 0; i < tracks.length; i++)
                  if ((tracks[i].discNumber ?? 1) == disc || discs.length == 1)
                    musicTrackRow(
                      context,
                      tracks,
                      i,
                      source: albumTitle(l, album),
                      subtitle:
                          tracks[i].artists.length > 1 ||
                              tracks[i].artist != album.artist
                          ? tracks[i].artists.join(', ')
                          // The artist of the album stands under its title.
                          : '',
                    ),
              ],
            ),
          ),
        ],
        if (more.isNotEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: 28),
              child: AlbumRow(
                title: l.musicMoreBy(artist!.name),
                albums: more,
                onOpen: (a) => openAlbum(context, index, a),
                onMenu: (a, at) =>
                    showAlbumMenu(context, index, a, position: at),
              ),
            ),
          ),
      ],
    );
  }
}

class ArtistScreen extends StatelessWidget {
  const ArtistScreen({super.key, required this.index, required this.artist});

  final MusicIndex index;
  final MusicArtist artist;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final popular = artist.popular.take(5).toList();
    final info = artist.info;
    final begin = info?.beginYear;
    final end = info?.endYear;
    final artUrl = coverOf(context, artist.artItem, artist.artUrl);
    return MusicPage(
      slivers: [
        SliverToBoxAdapter(
          child: CoverPageHeader(
            circle: true,
            art: Artwork(
              url: artUrl,
              seed: artist.artSeed,
              style: ArtStyle.album,
            ),
            artUrl: artUrl,
            artSeed: artist.artSeed,
            title: artist.name,
            facts: [
              l.musicAlbumCount(artist.albums.length),
              l.musicTrackCount(artist.tracks.length),
            ].join('  ·  '),
            // META-021: MusicBrainz type, country, years and genres.
            details: info == null
                ? null
                : [
                    if (info.isGroup) l.musicArtistGroup,
                    ?info.country,
                    if (begin != null && end != null)
                      l.musicArtistYears(begin, end)
                    else if (begin != null)
                      l.musicArtistSince(begin),
                    if (info.genres.isNotEmpty) info.genres.join(', '),
                  ].join('  ·  '),
            primary: _playButton(context, artist.tracks, source: artist.name),
            round: [
              _shuffleButton(context, artist.tracks, source: artist.name),
              DetailMoreButton(
                title: artist.name,
                sections: () => [_queueSection(context, artist.tracks)],
              ),
            ],
          ),
        ),
        if (popular.isNotEmpty)
          SliverPadding(
            padding: musicPagePadding(d),
            sliver: SliverList.list(
              children: [
                MusicSectionTitle(l.musicPopular),
                for (var i = 0; i < popular.length; i++)
                  musicTrackRow(
                    context,
                    popular,
                    i,
                    source: artist.name,
                    showArt: true,
                    subtitle: popular[i].playCount > 0
                        ? l.musicPlayCount(popular[i].playCount)
                        : popular[i].item.album,
                  ),
              ],
            ),
          ),
        if (artist.albums.isNotEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: 24),
              child: AlbumRow(
                title: l.musicSectionAlbums,
                albums: artist.albums,
                onOpen: (a) => openAlbum(context, index, a),
                onMenu: (a, at) =>
                    showAlbumMenu(context, index, a, position: at),
              ),
            ),
          ),
        if (artist.appearsOn.isNotEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: 24),
              child: AlbumRow(
                title: l.musicAppearsOn,
                albums: artist.appearsOn,
                onOpen: (a) => openAlbum(context, index, a),
                onMenu: (a, at) =>
                    showAlbumMenu(context, index, a, position: at),
              ),
            ),
          ),
      ],
    );
  }
}

/// Tracks of a genre, a composer, a folder, a mix or a playlist.
class TrackListScreen extends StatelessWidget {
  const TrackListScreen({
    super.key,
    required this.overline,
    required this.title,
    required this.tracks,
    required this.artSeed,
    this.artItem,
    this.coverUrl,
    this.art,
    this.round = const [],
    this.more = const [],
    this.onRemove,
    this.empty,
  });

  final String overline;
  final String title;
  final List<MusicTrack> tracks;

  /// The track whose local picture stands on the page, else [coverUrl].
  final LibraryItem? artItem;
  final String? coverUrl;
  final String artSeed;

  /// Instead of that cover, which still lights the page.
  final Widget? art;

  /// More round buttons after Shuffle (a playlist's download).
  final List<Widget> round;

  /// More of the «•••» menu (export, the rules of a smart playlist).
  final List<DetailMenuSection> more;

  /// Takes a track out of the list (the user's own playlist).
  final ValueChanged<MusicTrack>? onRemove;

  /// Said in place of the tracks when there are none.
  final String? empty;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final total = tracks.fold<int>(0, (s, t) => s + (t.item.durationMs ?? 0));
    final artUrl = posterOf(context, artItem) ?? coverUrl;
    return MusicPage(
      slivers: [
        SliverToBoxAdapter(
          child: CoverPageHeader(
            art:
                art ??
                Artwork(url: artUrl, seed: artSeed, style: ArtStyle.album),
            artUrl: artUrl,
            artSeed: artSeed,
            overline: overline,
            title: title,
            facts: [
              l.musicTrackCount(tracks.length),
              formatRuntime(l, total),
            ].where((s) => s.isNotEmpty).join('  ·  '),
            primary: _playButton(context, tracks, source: title),
            round: [
              _shuffleButton(context, tracks, source: title),
              ...round,
              DetailMoreButton(
                title: title,
                sections: () => [_queueSection(context, tracks), ...more],
              ),
            ],
          ),
        ),
        if (empty case final text? when tracks.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: 24),
              child: EmptyState(icon: Icons.queue_music, title: text),
            ),
          ),
        SliverPadding(
          padding: musicPagePadding(d),
          sliver: SliverList.builder(
            itemCount: tracks.length,
            itemBuilder: (context, i) => musicTrackRow(
              context,
              tracks,
              i,
              source: title,
              showArt: true,
              badge: !d.isPhone,
              onRemove: onRemove,
            ),
          ),
        ),
      ],
    );
  }
}

/// A playlist page: its tracks are loaded from the library, again after
/// every change. The user's own playlist is renamed and deleted here
/// (BUG-295); a server's one is changed on the server (MUS-012).
class MusicPlaylistScreen extends StatefulWidget {
  const MusicPlaylistScreen({
    super.key,
    required this.index,
    required this.playlist,
    this.covers,
  });

  final MusicIndex index;
  final MusicPlaylist playlist;

  /// The covers its card had: the page opens out of them.
  final List<CoverArt>? covers;

  @override
  State<MusicPlaylistScreen> createState() => _MusicPlaylistScreenState();
}

class _MusicPlaylistScreenState extends State<MusicPlaylistScreen> {
  late final _music = libraryMusic(Services.read(context).library);
  late final _byId = {for (final t in widget.index.tracks) t.id: t};
  late MusicPlaylist _playlist = widget.playlist;
  List<MusicTrack> _tracks = const [];
  List<LibraryItem>? _items;
  StreamSubscription<List<MusicPlaylist>>? _changes;
  int _load = 0;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
    _changes = _music.musicPlaylists().listen((all) {
      final now = all.where((p) => p.id == _playlist.id).firstOrNull;
      // Deleted: the page is closing with its last look.
      if (now == null || !mounted) return;
      setState(() => _playlist = now);
      unawaited(_reload());
    });
  }

  @override
  void dispose() {
    unawaited(_changes?.cancel());
    super.dispose();
  }

  Future<void> _reload() async {
    final load = ++_load;
    final items = await _music.musicPlaylistItems(_playlist.id);
    if (!mounted || load != _load) return;
    setState(() {
      _loaded = true;
      _items = items;
      _tracks = [for (final i in items) _byId[i.id] ?? MusicTrack.fromItem(i)];
    });
  }

  Future<void> _rename() async {
    final l = context.l10n;
    final name = await askPlaylistName(
      context,
      title: l.musicPlaylistRenameTitle,
      initial: _playlist.name,
      action: l.commonSave,
    );
    if (name == null || name == _playlist.name) return;
    await _music.renameMusicPlaylist(_playlist.id, name);
  }

  /// At once, with «Отменить» (QA-015): the list comes back with its tracks.
  Future<void> _delete() async {
    final l = context.l10n;
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final music = _music;
    final name = _playlist.name;
    final ids = [
      for (final i in await music.musicPlaylistItems(_playlist.id)) i.id,
    ];
    await music.deleteMusicPlaylist(_playlist.id);
    unawaited(nav.maybePop());
    final undone = await showUndoSnack(
      messenger,
      message: l.musicPlaylistDeleted(name),
      undoLabel: l.commonUndo,
    );
    if (undone) await createPlaylistWith(music, name, ids);
  }

  Future<void> _removeTrack(MusicTrack track) async {
    final l = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final music = _music;
    final id = _playlist.id;
    final after = [
      for (final t in _tracks.skipWhile((t) => t.id != track.id).skip(1)) t.id,
    ];
    if (!await music.removeFromMusicPlaylist(id, track.id)) return;
    final undone = await showUndoSnack(
      messenger,
      message: l.musicPlaylistTrackRemoved(track.title),
      undoLabel: l.commonUndo,
    );
    if (!undone) return;
    // The library adds to the end: what stood after the track follows it.
    await music.addToMusicPlaylist(id, track.id);
    for (final next in after) {
      if (await music.removeFromMusicPlaylist(id, next)) {
        await music.addToMusicPlaylist(id, next);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final tracks = _tracks;
    final covers = switch (_items) {
      final items? => playlistCovers(items, context),
      null => widget.covers,
    };
    final own = !_playlist.fromServer;
    return TrackListScreen(
      overline: switch (_playlist.server) {
        final server? => l.musicServerPlaylistLabel(server),
        null => l.musicPlaylistLabel,
      },
      title: _playlist.name,
      tracks: tracks,
      art: PlaylistArt(name: _playlist.name, covers: covers),
      coverUrl: covers?.firstOrNull?.url ?? kDemoArtScheme,
      artSeed: covers?.firstOrNull?.seed ?? _playlist.name,
      onRemove: own ? _removeTrack : null,
      empty: !_loaded
          ? null
          : own
          ? l.musicPlaylistEmptyHint
          : l.musicPlaylistEmpty,
      round: [
        ?offlineListButton(
          context,
          key: const ValueKey('music-playlist-download'),
          label: l.offlineDownloadPlaylist,
          items: [for (final t in tracks) t.item],
          round: true,
        ),
      ],
      more: [
        DetailMenuSection([
          if (own)
            DetailMenuEntry(
              key: const ValueKey('music-playlist-rename'),
              icon: Icons.edit_outlined,
              label: l.filesRename,
              onPick: () => unawaited(_rename()),
            ),
          DetailMenuEntry(
            key: const ValueKey('music-playlist-export'),
            icon: Icons.file_upload_outlined,
            label: l.musicM3uExport,
            enabled: tracks.isNotEmpty,
            onPick: () => exportM3u(context, _playlist.name, tracks),
          ),
        ]),
        if (own)
          DetailMenuSection([
            DetailMenuEntry(
              key: const ValueKey('music-playlist-delete'),
              icon: Icons.delete_outline_rounded,
              label: l.musicSmartDelete,
              destructive: true,
              onPick: () => unawaited(_delete()),
            ),
          ]),
      ],
    );
  }
}

/// «•••» of the album page: the queue, the artist (a TV has no link under
/// the title) and «Удалить альбом» (LIB-029): there once the source of the
/// tracks is known to be writable (not on a kid profile), last and red;
/// after the delete the page closes.
class _AlbumMore extends StatefulWidget {
  const _AlbumMore({
    required this.index,
    required this.album,
    required this.artist,
  });

  final MusicIndex index;
  final MusicAlbum album;
  final MusicArtist? artist;

  @override
  State<_AlbumMore> createState() => _AlbumMoreState();
}

class _AlbumMoreState extends State<_AlbumMore> {
  bool _deletable = false;

  @override
  void initState() {
    super.initState();
    canDeleteAlbum(context, widget.album).then((ok) {
      if (mounted && ok) setState(() => _deletable = true);
    });
  }

  Future<void> _delete() async {
    if (await confirmDeleteAlbum(context, widget.album) && mounted) {
      await Navigator.of(context).maybePop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final artist = widget.artist;
    return DetailMoreButton(
      title: albumTitle(l, widget.album),
      sections: () => [
        _queueSection(context, widget.album.tracks),
        DetailMenuSection([
          if (artist != null)
            DetailMenuEntry(
              key: const ValueKey('music-more-artist'),
              icon: Icons.person_outline,
              label: l.musicGoToArtist,
              onPick: () => openArtist(context, widget.index, artist),
            ),
        ]),
        DetailMenuSection([
          if (_deletable)
            DetailMenuEntry(
              key: albumDeleteKey,
              icon: Icons.delete_forever_outlined,
              label: l.libraryDeleteAlbum,
              destructive: true,
              onPick: _delete,
            ),
        ]),
      ],
    );
  }
}

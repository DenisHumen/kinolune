// SPDX-License-Identifier: MPL-2.0
//
// Pages of the music library (MUS-004, 01 §4.11): album (format badge,
// discs, more by the artist), artist (popular tracks, albums, appears on)
// and a track list (genre, composer, folder, mix, playlist). Albums and
// playlists of network tracks can be downloaded for offline (NET-019);
// playlists of a music server (MUS-012) are marked and not edited here.
// An album and a track can be deleted from their source (LIB-029): the
// album menu (album_menu.dart), «Удалить альбом» on the album page and
// «Удалить» in the track menu.

import 'package:material_ui/material_ui.dart';

import '../../integration/library.dart';
import '../../l10n/l10n.dart';
import '../../offline/offline_ui.dart';
import '../../services/app_services.dart';
import '../../theme/kinolune_theme.dart';
import '../../widgets/artwork.dart';
import '../../widgets/focusable.dart';
import '../../widgets/format.dart';
import '../../widgets/local_pictures.dart';
import 'album_menu.dart';
import 'music_play.dart';
import 'playlist_io.dart';
import 'music_widgets.dart';
import '../../widgets/k_overlays.dart';
import '../../widgets/long_press_menu.dart';
import '../media_delete_ui.dart';

void openAlbum(BuildContext context, MusicIndex index, MusicAlbum album) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AlbumScreen(index: index, album: album),
      ),
    );

void openArtist(BuildContext context, MusicIndex index, MusicArtist artist) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ArtistScreen(index: index, artist: artist),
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
  MaterialPageRoute<void>(
    builder: (_) => TrackListScreen(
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
/// to Queue, Add to playlist (MUS-003).
Widget musicTrackRow(
  BuildContext context,
  List<MusicTrack> list,
  int i, {
  bool showArt = false,
  bool badge = false,
  int? number,
  String? subtitle,
  String? source,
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
    onContextMenu: (at) => showTrackMenu(context, music, t, position: at),
  );
}

/// The track menu in the UI-063 style (long press, right click, the menu
/// key or a held OK): the cover lifts into a preview (title, artists,
/// album) with a quick row (Play, Play Next, Add to Queue), «Add to
/// playlist» when the library keeps playlists and «Удалить» (LIB-029) in
/// red at the bottom, not on a kid profile: greyed out with «только
/// чтение» when the source of the track cannot be written. [position] is
/// where the gesture was (global).
Future<void> showTrackMenu(
  BuildContext context,
  LibraryMusic music,
  MusicTrack track, {
  Offset? position,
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
  final chosen = await showKDialog<Object>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(l.musicAddToPlaylist),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!playlists.any((p) => !p.fromServer))
                Text(l.musicPlaylistsEmpty),
              // MUS-012: a server's playlist is changed on the server.
              for (final p in playlists.where((p) => !p.fromServer))
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.queue_music),
                  title: Text(p.name),
                  subtitle: Text(l.musicPlaylistTrackCount(p.trackCount)),
                  onTap: () => Navigator.pop(context, p),
                ),
              const SizedBox(height: 8),
              TextField(
                controller: name,
                decoration: InputDecoration(labelText: l.libraryPlaylistName),
                onSubmitted: (v) => Navigator.pop(context, v.trim()),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.commonCancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, name.text.trim()),
          child: Text(l.libraryPlaylistCreate),
        ),
      ],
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

List<Widget> _playButtons(
  BuildContext context,
  List<MusicTrack> tracks, {
  bool autofocus = false,
  String? source,
}) {
  final l = context.l10n;
  return [
    KButton(
      label: l.musicPlay,
      icon: Icons.play_arrow_rounded,
      primary: true,
      autofocus: autofocus,
      onPressed: () => playMusic(context, tracks, source: source),
    ),
    KButton(
      label: l.commonShuffle,
      icon: Icons.shuffle,
      onPressed: () =>
          playMusic(context, tracks, shuffle: true, source: source),
    ),
  ];
}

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
    return MusicPage(
      slivers: [
        SliverPadding(
          padding: musicPagePadding(d, bottom: 24),
          sliver: SliverToBoxAdapter(
            child: MusicPageHeader(
              art: Artwork(
                url: coverOf(context, album.artItem, album.artUrl),
                seed: album.artSeed,
                style: ArtStyle.album,
              ),
              overline: switch (album.albumType) {
                'Single' => l.musicSingleLabel,
                'EP' => l.musicEpLabel,
                _ => l.musicAlbumLabel,
              },
              title: albumTitle(l, album),
              facts: [
                albumArtist(l, album),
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
              buttons: [
                ..._playButtons(
                  context,
                  tracks,
                  autofocus: !d.isPhone,
                  source: albumTitle(l, album),
                ),
                if (artist != null && !d.isTv)
                  KButton(
                    label: artist.name,
                    icon: Icons.person_outline,
                    onPressed: () => openArtist(context, index, artist),
                  ),
                // NET-019: the album's network tracks on the device.
                ?offlineListButton(
                  context,
                  key: const ValueKey('music-album-download'),
                  label: l.offlineDownloadAlbum,
                  items: [for (final t in tracks) t.item],
                ),
                // LIB-029: every track of the album, after a confirmation.
                _AlbumDeleteButton(album: album),
              ],
            ),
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
                      Icon(
                        Icons.album_outlined,
                        size: 18,
                        color: KColors.accent,
                      ),
                      const SizedBox(width: 8),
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
                          : null,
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
    return MusicPage(
      slivers: [
        SliverPadding(
          padding: musicPagePadding(d, bottom: 8),
          sliver: SliverToBoxAdapter(
            child: MusicPageHeader(
              art: ClipOval(
                child: Artwork(
                  url: coverOf(context, artist.artItem, artist.artUrl),
                  seed: artist.artSeed,
                  style: ArtStyle.album,
                ),
              ),
              overline: l.musicArtistLabel,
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
              buttons: _playButtons(
                context,
                artist.tracks,
                autofocus: !d.isPhone,
                source: artist.name,
              ),
            ),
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
    this.actions = const [],
  });

  final String overline;
  final String title;
  final List<MusicTrack> tracks;

  /// The track whose local picture stands on the page, else [coverUrl].
  final LibraryItem? artItem;
  final String? coverUrl;
  final String artSeed;

  /// More header buttons after Play and Shuffle (a playlist's export…).
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final total = tracks.fold<int>(0, (s, t) => s + (t.item.durationMs ?? 0));
    return MusicPage(
      slivers: [
        SliverPadding(
          padding: musicPagePadding(d, bottom: 20),
          sliver: SliverToBoxAdapter(
            child: MusicPageHeader(
              art: Artwork(
                url: posterOf(context, artItem) ?? coverUrl,
                seed: artSeed,
                style: ArtStyle.album,
              ),
              overline: overline,
              title: title,
              facts: [
                l.musicTrackCount(tracks.length),
                formatRuntime(l, total),
              ].where((s) => s.isNotEmpty).join('  ·  '),
              buttons: [
                ..._playButtons(
                  context,
                  tracks,
                  autofocus: !d.isPhone,
                  source: title,
                ),
                ...actions,
              ],
            ),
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
            ),
          ),
        ),
      ],
    );
  }
}

/// A playlist page: its tracks are loaded from the library.
class MusicPlaylistScreen extends StatelessWidget {
  const MusicPlaylistScreen({
    super.key,
    required this.index,
    required this.playlist,
  });

  final MusicIndex index;
  final MusicPlaylist playlist;

  @override
  Widget build(BuildContext context) {
    final music = libraryMusic(Services.read(context).library);
    final byId = {for (final t in index.tracks) t.id: t};
    return FutureBuilder<List<LibraryItem>>(
      future: music.musicPlaylistItems(playlist.id),
      builder: (context, snap) {
        final tracks = [
          for (final i in snap.data ?? const <LibraryItem>[])
            byId[i.id] ?? MusicTrack.fromItem(i),
        ];
        return TrackListScreen(
          overline: switch (playlist.server) {
            final server? => context.l10n.musicServerPlaylistLabel(server),
            null => context.l10n.musicPlaylistLabel,
          },
          title: playlist.name,
          tracks: tracks,
          artItem: tracks.firstOrNull?.item,
          artSeed: tracks.isEmpty ? playlist.name : tracks.first.folder,
          actions: [
            ?offlineListButton(
              context,
              key: const ValueKey('music-playlist-download'),
              label: context.l10n.offlineDownloadPlaylist,
              items: [for (final t in tracks) t.item],
            ),
            KButton(
              key: const ValueKey('music-playlist-export'),
              label: context.l10n.musicM3uExport,
              icon: Icons.file_upload_outlined,
              onPressed: tracks.isEmpty
                  ? null
                  : () => exportM3u(context, playlist.name, tracks),
            ),
          ],
        );
      },
    );
  }
}

/// «Удалить альбом» on the album page (LIB-029): shown once the source of
/// the tracks is known to be writable (not on a kid profile); after the
/// delete the page closes.
class _AlbumDeleteButton extends StatefulWidget {
  const _AlbumDeleteButton({required this.album});

  final MusicAlbum album;

  @override
  State<_AlbumDeleteButton> createState() => _AlbumDeleteButtonState();
}

class _AlbumDeleteButtonState extends State<_AlbumDeleteButton> {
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
    if (!_deletable) return const SizedBox.shrink();
    return KButton(
      key: albumDeleteKey,
      icon: Icons.delete_forever_outlined,
      label: context.l10n.libraryDeleteAlbum,
      onPressed: _delete,
    );
  }
}

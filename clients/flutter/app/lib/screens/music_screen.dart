// SPDX-License-Identifier: MPL-2.0
//
// The Music section (MUS-004, 01 §4.11). One switch for all of it (DSN-054):
// * Home — the album played last, large, its cover lighting the page; then
//   recently played, frequently played, mixes (by genre, from the favorites;
//   stable order), recently added albums, artists. On a TV the album under
//   the remote takes the large place;
// * Playlists, artists, albums, tracks, genres, composers, folders, with the
//   «Downloaded», «Hi-Res» and «Lossless» filters behind one button; the
//   picked ones stay in sight.
// Audiobooks (LIB-025) are left out: they have their own section
// (MUS-018, lib/screens/audiobooks/).
// Albums and artists open their pages (lib/screens/music/music_pages.dart).
// Works on every library: the Rust core gives formats and play counts, the
// v0 library plain tracks ([libraryMusic]).

import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaCrescent;

import '../errors/error_view.dart';
import '../errors/friendly_errors.dart' show ErrorFix;
import '../features/music/music_handoff_ui.dart';
import '../features/music/smart_playlists.dart';
import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../profiles/grown_ups_only.dart';
import '../services/app_services.dart';
import '../shell/app_shell.dart' show AppShellState, Section;
import '../shell/film_route.dart' show filmRoute;
import '../theme/kinolune_theme.dart';
import '../widgets/anchored_grid.dart';
import '../widgets/artwork.dart';
import '../widgets/cards.dart';
import '../widgets/focusable.dart';
import '../widgets/glass_pill.dart' show FilterPill;
import '../widgets/liquid_tabs.dart';
import 'audiobooks/audiobooks_screen.dart' show BooksRow;
import 'detail_actions.dart';
import '../widgets/local_pictures.dart';
import 'library_lists_ui.dart' show libraryListsOf;
import 'music/album_menu.dart';
import 'music/music_pages.dart';
import 'music/music_play.dart';
import 'music/music_widgets.dart';
import 'music/playlist_io.dart';
import 'music/playlist_menu.dart';
import 'music/smart_playlist_pages.dart';
import 'sources_screen.dart';
import '../widgets/k_panel.dart';
import '../widgets/waiting.dart';

export 'music/music_widgets.dart' show TrackTile;

/// Sections of the music library.
enum MusicSection {
  playlists,
  artists,
  albums,
  tracks,
  genres,
  composers,
  folders,
}

class MusicScreen extends StatefulWidget {
  const MusicScreen({super.key});

  @override
  State<MusicScreen> createState() => _MusicScreenState();
}

class _MusicScreenState extends State<MusicScreen> {
  LibraryMusic? _music;
  Stream<List<MusicTrack>>? _tracks;
  Stream<List<LibraryItem>>? _favorites;
  Stream<List<MusicPlaylist>>? _playlists;

  /// MusicBrainz data of artists (META-021), on the Rust core only.
  Stream<List<MusicArtistInfo>>? _artistInfos;
  List<MusicArtistInfo> _infos = const [];
  StreamSubscription<List<MusicArtistInfo>>? _infoSub;

  /// Null: Home.
  MusicSection? _section;

  /// TV: the key of the album under the remote; it stands in the large place
  /// and lights the page. Only the key: the album itself may change or go
  /// with the next index.
  String? _lamp;
  final _lampLater = Debouncer(const Duration(milliseconds: 160));
  final Set<MusicChip> _chips = {};

  List<MusicTrack>? _indexed;
  MusicIndex _index = MusicIndex.empty;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final services = Services.of(context);
    final music = libraryMusic(services.library);
    if (!identical(music, _music)) {
      _music = music;
      _tracks = music.musicTracks();
      _favorites = libraryListsOf(context)?.favorites();
      _playlists = music.musicPlaylists();
      _infoSub?.cancel();
      _artistInfos = switch (music) {
        final LibraryMusicMetadata m => m.musicArtistInfos(),
        _ => null,
      };
      _infoSub = _artistInfos?.listen((infos) {
        if (!mounted) return;
        setState(() {
          _infos = infos;
          _indexed = null; // rebuild the index with the new data
        });
      }, onError: (_) {});
    }
  }

  @override
  void dispose() {
    _infoSub?.cancel();
    _lampLater.dispose();
    super.dispose();
  }

  MusicIndex _indexOf(List<MusicTrack> tracks) {
    if (!identical(tracks, _indexed)) {
      _indexed = tracks;
      _index = MusicIndex([
        for (final t in tracks)
          if (!t.audiobook) t,
      ], artistInfo: _infos);
      MusicPlayRecorder.of(Services.read(context)).register(tracks);
    }
    return _index;
  }

  void _go(MusicSection? section) => setState(() => _section = section);

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return StreamBuilder<List<MusicTrack>>(
      stream: _tracks,
      builder: (context, snap) {
        final index = _indexOf(snap.data ?? const []);
        return CustomScrollView(
          clipBehavior: Clip.none,
          slivers: [
            SliverToBoxAdapter(child: _title(context, index)),
            if (snap.hasError && !snap.hasData)
              // Its own scroll: the view measures its width (LayoutBuilder).
              SliverFillRemaining(
                child: Center(
                  child: SingleChildScrollView(
                    child: FriendlyErrorView(
                      text: context.l10n.errorIo,
                      fix: ErrorFix.retry,
                      details: '${snap.error}',
                      fixKey: const ValueKey('music-retry'),
                      onFix: () =>
                          setState(() => _tracks = _music!.musicTracks()),
                    ),
                  ),
                ),
              )
            else if (!snap.hasData)
              // Being read: the shapes of what comes, not «No music yet».
              const SliverToBoxAdapter(child: CoverShelfShape(tabs: true))
            else if (index.isEmpty)
              EmptySliver(child: _empty(context))
            else ...[
              SliverToBoxAdapter(child: _switch(context)),
              if (_section case final section?)
                ..._librarySlivers(context, index, section)
              else
                ..._homeSlivers(context, index),
            ],
            SliverToBoxAdapter(
              child: SizedBox(height: d.bottomOf(context) + 90),
            ),
          ],
        );
      },
    );
  }

  /// The name of the page and what belongs to all of it.
  Widget _title(BuildContext context, MusicIndex index) {
    final l = context.l10n;
    return PageTitle(
      l.navMusic,
      trailing: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 8,
        children: [
          // MUS-015: continue on / take from another device.
          const MusicHandoffButton(),
          if (!index.isEmpty)
            DetailRoundButton(
              key: const ValueKey('music-shuffle-all'),
              label: l.musicShuffleAll,
              icon: Icons.shuffle_rounded,
              onPressed: () => playMusic(context, index.tracks, shuffle: true),
            ),
          if (_section != null && _section != MusicSection.playlists)
            _FilterButton(
              chips: _chips,
              onToggle: (c) => setState(
                () => _chips.contains(c) ? _chips.remove(c) : _chips.add(c),
              ),
            ),
        ],
      ),
    );
  }

  Widget _empty(BuildContext context) {
    final l = context.l10n;
    return EmptyState(
      icon: Icons.library_music_outlined,
      picture: const PaCrescent(size: 132),
      title: l.musicEmptyTitle,
      message: l.musicEmptyMessage,
      action: GrownUpsOnly(
        child: KButton(
          key: const ValueKey('music-empty-sources'),
          primary: true,
          lens: true,
          autofocus: KDensity.of(context).isTv,
          icon: Icons.create_new_folder_outlined,
          label: l.musicAddSource,
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const SourcesScreen()),
          ),
        ),
      ),
    );
  }

  /// Home and the sections of the library in one row.
  Widget _switch(BuildContext context) {
    final l = context.l10n;
    return _PillRow(
      child: LiquidTabs(
        children: [
          LiquidTab(
            key: const ValueKey('music-tab-home'),
            label: l.musicTabHome,
            selected: _section == null,
            onTap: () => _go(null),
          ),
          for (final s in MusicSection.values)
            LiquidTab(
              key: ValueKey('music-section-${s.name}'),
              label: _sectionLabel(l, s),
              selected: _section == s,
              onTap: () => _go(s),
            ),
        ],
      ),
    );
  }

  // -- Home ------------------------------------------------------------------

  List<Widget> _homeSlivers(BuildContext context, MusicIndex index) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final recent = index.recentlyPlayedAlbums(limit: 13);
    final frequent = index.frequentlyPlayed(limit: d.isPhone ? 5 : 6);
    final added = index.recentlyAddedAlbums(limit: 12);
    // The large place: what was played last, else what came last; on a TV
    // the album under the remote.
    final first = recent.firstOrNull ?? added.firstOrNull;
    final lit = d.isTv && _lamp != null ? index.albumByKey(_lamp!) : null;
    final hero = lit ?? first;
    void light(MusicAlbum a) => _lampLater(() {
      if (mounted && _lamp != a.key) setState(() => _lamp = a.key);
    });
    final artists = [...index.artists]
      ..sort((a, b) => b.tracks.length.compareTo(a.tracks.length));
    Widget gap(Widget child) => Padding(
      padding: EdgeInsets.only(bottom: d.rowGap),
      child: child,
    );
    return [
      SliverList.list(
        children: [
          if (hero != null)
            CoverHero(
              key: const ValueKey('music-hero'),
              url: coverOf(context, hero.artItem, hero.artUrl),
              seed: hero.artSeed,
              // Only the first of its row is the last one.
              overline: hero.lastPlayedAt != null
                  ? hero.key == recent.firstOrNull?.key
                        ? l.musicLastPlayed
                        : l.musicRecentlyPlayed
                  : l.musicLastAdded,
              title: albumTitle(l, hero),
              subtitle: albumArtist(l, hero),
              detail: [
                if (hero.year != null) '${hero.year}',
                l.musicTrackCount(hero.tracks.length),
              ].join('  ·  '),
              primary: KButton(
                key: const ValueKey('music-hero-play'),
                label: l.musicPlay,
                icon: Icons.play_arrow_rounded,
                primary: true,
                lens: true,
                expand: CoverHero.stacked(context),
                onPressed: () => playMusic(
                  context,
                  hero.tracks,
                  source: albumTitle(l, hero),
                ),
              ),
              onOpen: () => openAlbum(context, index, hero),
              onMenu: (at) => showAlbumMenu(context, index, hero, position: at),
            ),
          if (recent.isEmpty && frequent.isEmpty)
            Padding(
              padding: musicPagePadding(d, bottom: d.rowGap),
              child: Text(
                l.musicHomeEmpty,
                style: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(color: KColors.textSecondary),
              ),
            ),
          // The first one stands above, large.
          if (recent.length > 1)
            gap(
              AlbumRow(
                key: const ValueKey('music-recent'),
                title: l.musicRecentlyPlayed,
                albums: d.isTv ? recent : recent.skip(1).toList(),
                onHighlight: d.isTv ? light : null,
                onOpen: (a) => openAlbum(context, index, a),
                onMenu: (a, at) =>
                    showAlbumMenu(context, index, a, position: at),
              ),
            ),
          if (frequent.isNotEmpty)
            gap(
              Padding(
                key: const ValueKey('music-frequent'),
                padding: musicPagePadding(d),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: EdgeInsets.only(bottom: d.isTv ? 6 : 10),
                      child: Semantics(
                        container: true,
                        header: true,
                        child: Text(
                          l.musicFrequentlyPlayed,
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                    ),
                    _TrackColumns(tracks: frequent, columns: d.isPhone ? 1 : 2),
                  ],
                ),
              ),
            ),
          StreamBuilder<List<LibraryItem>>(
            stream: _favorites,
            builder: (context, fav) {
              final mixes = index.mixes(
                favoriteIds: {for (final f in fav.data ?? const []) f.id},
              );
              if (mixes.isEmpty) return const SizedBox.shrink();
              return gap(
                MediaRow(
                  key: const ValueKey('music-mixes'),
                  title: l.musicMixes,
                  itemCount: mixes.length,
                  height: albumRowHeight(d, MediaQuery.textScalerOf(context)),
                  itemBuilder: (context, i) {
                    final m = mixes[i];
                    final name = m.kind == MusicMixKind.favorites
                        ? l.musicMixFavorites
                        : l.musicMixGenre(m.name);
                    return AlbumCard(
                      width: d.albumWidth,
                      seed: 'mix:${m.key}',
                      artUrl: coverOf(context, m.artItem, m.artUrl),
                      title: name,
                      subtitle: l.musicTrackCount(m.tracks.length),
                      onTap: () => openTrackList(
                        context,
                        overline: l.musicMixLabel,
                        title: name,
                        tracks: m.tracks,
                        artItem: m.artItem,
                        coverUrl: m.tracks.firstOrNull?.coverUrl,
                        artSeed: 'mix:${m.key}',
                      ),
                    );
                  },
                ),
              );
            },
          ),
          if (added.isNotEmpty)
            gap(
              AlbumRow(
                key: const ValueKey('music-added'),
                title: l.musicRecentlyAdded,
                albums: added,
                onHighlight: d.isTv ? light : null,
                onOpen: (a) => openAlbum(context, index, a),
                onMenu: (a, at) =>
                    showAlbumMenu(context, index, a, position: at),
              ),
            ),
          if (artists.isNotEmpty)
            gap(
              MediaRow(
                key: const ValueKey('music-artists'),
                title: l.musicSectionArtists,
                itemCount: artists.length,
                height: albumRowHeight(d, MediaQuery.textScalerOf(context)),
                onSeeAll: () => _go(MusicSection.artists),
                itemBuilder: (context, i) => ArtistCard(
                  width: d.albumWidth,
                  artist: artists[i],
                  onTap: () => openArtist(context, index, artists[i]),
                ),
              ),
            ),
          // DSN-071: a TV has one tab for all that is listened to.
          if (AppShellState.booksInMusic(context))
            ListenableBuilder(
              listenable: Services.of(context).audiobooks,
              builder: (context, _) => BooksRow(
                rowKey: const ValueKey('music-audiobooks'),
                books: Services.of(context).audiobooks.books,
                onSeeAll: () => context
                    .findAncestorStateOfType<AppShellState>()
                    ?.openSection(Section.audiobooks),
              ),
            ),
        ],
      ),
    ];
  }

  // -- Library ---------------------------------------------------------------

  String _sectionLabel(AppLocalizations l, MusicSection s) => switch (s) {
    MusicSection.playlists => l.musicSectionPlaylists,
    MusicSection.artists => l.musicSectionArtists,
    MusicSection.albums => l.musicSectionAlbums,
    MusicSection.tracks => l.musicSectionTracks,
    MusicSection.genres => l.musicSectionGenres,
    MusicSection.composers => l.musicSectionComposers,
    MusicSection.folders => l.musicSectionFolders,
  };

  List<Widget> _librarySlivers(
    BuildContext context,
    MusicIndex all,
    MusicSection section,
  ) {
    final d = KDensity.of(context);
    final l = context.l10n;
    if (section == MusicSection.playlists) {
      return _playlistSlivers(context, all);
    }
    final index = all.filter(_chips);
    // Only the picked filters stay in sight; a touch takes one off.
    final chips = _chips.isEmpty
        ? const SliverToBoxAdapter()
        : SliverToBoxAdapter(
            child: _PillRow(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  for (final c in MusicChip.values)
                    if (_chips.contains(c))
                      FilterPill(
                        key: ValueKey('music-picked-${c.name}'),
                        label: _chipLook(l, c).$1,
                        icon: Icons.close_rounded,
                        selected: true,
                        onTap: () => setState(() => _chips.remove(c)),
                      ),
                ],
              ),
            ),
          );
    if (index.isEmpty) {
      return [
        chips,
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: 40),
            child: EmptyState(
              icon: Icons.filter_alt_off_outlined,
              title: l.musicNoMatches,
            ),
          ),
        ),
      ];
    }
    final body = switch (section) {
      MusicSection.playlists => const SliverToBoxAdapter(),
      MusicSection.albums => AlbumGrid(
        albums: index.albums,
        onOpen: (a) => openAlbum(context, all, a),
        onMenu: (a, at) => showAlbumMenu(context, all, a, position: at),
      ),
      MusicSection.artists => AnchoredSliverGrid(
        gridDelegate: CardGridDelegate(
          foldGutter: d.foldGutter,
          minItemWidth: d.albumWidth,
          mainSpacing: 18,
          crossSpacing: d.gap,
          artAspect: 1,
          extraHeight: cardCaptionHeight(d, MediaQuery.textScalerOf(context)),
        ),
        delegate: SliverChildBuilderDelegate(
          (context, i) => LayoutBuilder(
            builder: (context, c) => ArtistCard(
              width: c.maxWidth,
              artist: index.artists[i],
              onTap: () => openArtist(
                context,
                all,
                all.artistNamed(index.artists[i].name) ?? index.artists[i],
              ),
            ),
          ),
          childCount: index.artists.length,
        ),
      ),
      MusicSection.tracks => SliverList.builder(
        itemCount: index.tracks.length,
        itemBuilder: (context, i) => musicTrackRow(
          context,
          index.tracks,
          i,
          showArt: true,
          badge: !d.isPhone,
        ),
      ),
      MusicSection.genres => _groupList(
        context,
        index.genres,
        Icons.local_offer_outlined,
        l.musicGenreLabel,
        empty: l.musicGenresEmpty,
      ),
      MusicSection.composers => _groupList(
        context,
        index.composers,
        Icons.edit_note,
        l.musicComposerLabel,
        empty: l.musicComposersEmpty,
      ),
      MusicSection.folders => _groupList(
        context,
        index.folders,
        Icons.folder_outlined,
        l.musicFolderLabel,
        hidden: commonParentFolder(index.folders.map((g) => g.name)),
      ),
    };
    return [chips, SliverPadding(padding: musicPagePadding(d), sliver: body)];
  }

  Widget _groupList(
    BuildContext context,
    List<MusicGroup> groups,
    IconData icon,
    String overline, {
    String? empty,
    String hidden = '',
  }) {
    final l = context.l10n;
    if (groups.isEmpty) {
      return SliverToBoxAdapter(
        child: EmptyState(
          icon: icon,
          title: _chips.isEmpty ? empty ?? l.musicNoMatches : l.musicNoMatches,
        ),
      );
    }
    return SliverList.builder(
      itemCount: groups.length,
      itemBuilder: (context, i) {
        final g = groups[i];
        final name = g.name.substring(hidden.length);
        return _ListRow(
          key: ValueKey('music-group-${g.key}'),
          icon: icon,
          url: coverOf(context, g.artItem, g.artUrl),
          seed: g.artSeed,
          title: name,
          subtitle: l.musicTrackCount(g.tracks.length),
          onTap: () => openTrackList(
            context,
            overline: overline,
            title: name,
            tracks: g.tracks,
            artItem: g.artItem,
            coverUrl: g.tracks.firstOrNull?.coverUrl,
            artSeed: g.artSeed,
          ),
        );
      },
    );
  }

  List<Widget> _playlistSlivers(BuildContext context, MusicIndex index) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final music = _music!;
    final smart = Services.read(context).smartPlaylists;
    void open(Widget page, String name) =>
        Navigator.of(context)
            .push(filmRoute(context, coverOrigin(name), (_) => page));
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.only(bottom: 4),
          // One line that runs on past the edge, like the switch above.
          child: _PillRow(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 10,
              children: [
                if (music.hasMusicPlaylists)
                  KButton(
                    key: const ValueKey('music-playlist-new'),
                    icon: Icons.add_rounded,
                    label: l.libraryPlaylistNew,
                    onPressed: () => _newPlaylist(context, music),
                  ),
                KButton(
                  key: const ValueKey('music-smart-new'),
                  icon: Icons.auto_awesome_rounded,
                  label: l.musicSmartNew,
                  onPressed: () => editSmartPlaylist(context),
                ),
                if (music.hasMusicPlaylists)
                  KButton(
                    key: const ValueKey('music-playlist-import'),
                    icon: Icons.file_download_outlined,
                    label: l.musicM3uImport,
                    onPressed: () => importM3u(context, music),
                  ),
              ],
            ),
          ),
        ),
      ),
      ValueListenableBuilder<List<SmartPlaylist>>(
        valueListenable: smart.playlists,
        builder: (context, smartLists, _) => StreamBuilder<List<MusicPlaylist>>(
          stream: _playlists,
          builder: (context, snap) {
            final lists = snap.data ?? const <MusicPlaylist>[];
            // A playlist has the covers of its music; what kind it is
            // stands on them.
            final cards = <Widget Function(double width)>[
              for (final p in smartLists)
                (w) => _playlistCard(
                  key: ValueKey('music-smart-${p.id}'),
                  width: w,
                  name: p.name,
                  covers: playlistCovers([
                    for (final t in p.evaluate(index.tracks)) t.item,
                  ], context),
                  mark: Icons.auto_awesome_rounded,
                  subtitle: l.musicPlaylistTrackCount(
                    p.evaluate(index.tracks).length,
                  ),
                  onTap: (_) => open(
                    SmartPlaylistScreen(index: index, playlistId: p.id),
                    p.name,
                  ),
                  onMenu: (at, covers, subtitle) => showSmartPlaylistMenu(
                    context,
                    p,
                    p.evaluate(index.tracks),
                    covers: covers,
                    subtitle: subtitle,
                    position: at,
                  ),
                ),
              for (final p in lists)
                (w) => PlaylistCovers(
                  key: ValueKey('music-playlist-${p.id}'),
                  music: music,
                  playlist: p,
                  builder: (covers) => _playlistCard(
                    width: w,
                    name: p.name,
                    covers: covers,
                    // MUS-012: a playlist of a music server.
                    mark: p.fromServer ? Icons.cloud_queue : null,
                    subtitle: p.fromServer
                        ? l.musicServerPlaylistSubtitle(
                            p.server!,
                            l.musicPlaylistTrackCount(p.trackCount),
                          )
                        : l.musicPlaylistTrackCount(p.trackCount),
                    onTap: (covers) => open(
                      MusicPlaylistScreen(
                        index: index,
                        playlist: p,
                        covers: covers,
                      ),
                      p.name,
                    ),
                    onMenu: (at, covers, subtitle) => showPlaylistMenu(
                      context,
                      music,
                      index,
                      p,
                      covers: covers,
                      subtitle: subtitle,
                      position: at,
                    ),
                  ),
                ),
            ];
            final note = !music.hasMusicPlaylists
                ? l.musicPlaylistsUnavailable
                : cards.isEmpty && snap.hasData
                ? l.musicPlaylistsEmpty
                : null;
            final grid = CardGridDelegate(
              foldGutter: d.foldGutter,
              minItemWidth: d.albumWidth,
              mainSpacing: 18,
              crossSpacing: d.gap,
              artAspect: 1,
              extraHeight: cardCaptionHeight(
                d,
                MediaQuery.textScalerOf(context),
              ),
            );
            return SliverPadding(
              padding: musicPagePadding(d),
              sliver: SliverMainAxisGroup(
                slivers: [
                  if (note != null)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 20),
                        child: Text(
                          note,
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(color: KColors.textSecondary),
                        ),
                      ),
                    ),
                  // The smart ones are known at once: they do not wait.
                  if (cards.isEmpty && !snap.hasData && !snap.hasError)
                    WaitingWall(
                      key: const ValueKey('music-playlists-waiting'),
                      grid: grid,
                      aspect: 1,
                    ),
                  AnchoredSliverGrid(
                    gridDelegate: grid,
                    delegate: SliverChildBuilderDelegate(
                      (context, i) => LayoutBuilder(
                        builder: (context, c) => cards[i](c.maxWidth),
                      ),
                      childCount: cards.length,
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    ];
  }

  Widget _playlistCard({
    Key? key,
    required double width,
    required String name,
    required List<CoverArt>? covers,
    required String subtitle,
    required ValueChanged<List<CoverArt>?> onTap,
    required void Function(Offset at, List<CoverArt>? covers, String subtitle)
    onMenu,
    IconData? mark,
  }) => AlbumCard(
    key: key,
    width: width,
    seed: name,
    art: (_) => PlaylistArt(name: name, covers: covers),
    mark: mark,
    title: name,
    subtitle: subtitle,
    onTap: () => onTap(covers),
    onContextMenu: (at) => onMenu(at, covers, subtitle),
  );

  Future<void> _newPlaylist(BuildContext context, LibraryMusic music) async {
    final name = await askPlaylistName(
      context,
      title: context.l10n.libraryPlaylistNew,
    );
    if (name != null) await music.createMusicPlaylist(name);
  }
}

/// The words and the sign of a filter.
(String, IconData) _chipLook(AppLocalizations l, MusicChip c) => switch (c) {
  MusicChip.downloaded => (l.musicChipDownloaded, Icons.download_done_rounded),
  MusicChip.hiRes => (l.musicChipHiRes, Icons.high_quality_outlined),
  MusicChip.lossless => (l.musicChipLossless, Icons.graphic_eq_rounded),
};

/// The filters of the library behind one button: its glass menu says which
/// are on.
class _FilterButton extends StatelessWidget {
  const _FilterButton({required this.chips, required this.onToggle});

  final Set<MusicChip> chips;
  final ValueChanged<MusicChip> onToggle;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Builder(
      builder: (context) => DetailRoundButton(
        key: const ValueKey('music-filters'),
        icon: CupertinoIcons.line_horizontal_3_decrease,
        label: l.musicFilters,
        selected: chips.isNotEmpty,
        onPressed: () {
          final box = context.findRenderObject();
          showDetailMenu(
            context,
            label: l.musicFilters,
            anchor: box is RenderBox && box.hasSize
                ? box.localToGlobal(Offset.zero) & box.size
                : null,
            sections: [
              DetailMenuSection(title: l.musicFilters, [
                for (final c in [
                  MusicChip.downloaded,
                  MusicChip.hiRes,
                  MusicChip.lossless,
                ])
                  DetailMenuEntry(
                    key: ValueKey('music-chip-${c.name}'),
                    icon: chips.contains(c)
                        ? Icons.check_rounded
                        : _chipLook(l, c).$2,
                    label: _chipLook(l, c).$1,
                    onPick: () => onToggle(c),
                  ),
              ]),
            ],
          );
        },
      ),
    );
  }
}

/// A row of pills under the title that runs on past the edge of the page.
class _PillRow extends StatelessWidget {
  const _PillRow({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: d.isTv ? 16 : 22),
      child: FocusTraversalGroup(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          padding: musicPagePadding(d),
          child: child,
        ),
      ),
    );
  }
}

/// Tracks in [columns] columns (Frequently played).
class _TrackColumns extends StatelessWidget {
  const _TrackColumns({required this.tracks, required this.columns});

  final List<MusicTrack> tracks;
  final int columns;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final rows = (tracks.length / columns).ceil();
    Widget cell(int i) => i < tracks.length
        ? musicTrackRow(
            context,
            tracks,
            i,
            showArt: true,
            subtitle: [
              ?tracks[i].artist,
              l.musicPlayCount(tracks[i].playCount),
            ].join(' · '),
          )
        : const SizedBox.shrink();
    // DSN-030: the most played tracks sit on a matte panel.
    return KPanel(
      borderRadius: BorderRadius.circular(KDensity.of(context).panelRadius),
      padding: const EdgeInsets.all(6),
      child: Column(
        children: [
          for (var r = 0; r < rows; r++)
            Row(
              children: [
                for (var c = 0; c < columns; c++) ...[
                  if (c > 0) const SizedBox(width: 12),
                  Expanded(child: cell(c * rows + r)),
                ],
              ],
            ),
        ],
      ),
    );
  }
}

/// A focusable list row: icon, title, count.
class _ListRow extends StatelessWidget {
  const _ListRow({
    super.key,
    required this.icon,
    required this.title,
    required this.onTap,
    required this.seed,
    this.url,
    this.subtitle,
  });

  /// The cover of the first track, dimmed under the sign of the group.
  final String? url;
  final String seed;
  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return KFocusable(
      onActivate: onTap,
      focusScale: 1.0,
      light: false,
      semanticLabel: title,
      builder: (context, focused) => AnimatedContainer(
        duration: KMotion.focus,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: BoxDecoration(
          color: focused ? KColors.hover : Colors.transparent,
          borderRadius: BorderRadius.circular(
            KDensity.of(context).controlRadius,
          ),
        ),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox.square(
                dimension: 44,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Artwork(url: url, seed: seed, style: ArtStyle.album),
                    ColoredBox(color: KColors.sunken.withValues(alpha: .5)),
                    Icon(icon, size: 20, color: KColors.onArt),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ExcludeSemantics(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                  if (subtitle != null)
                    Text(subtitle!, style: theme.textTheme.labelSmall),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

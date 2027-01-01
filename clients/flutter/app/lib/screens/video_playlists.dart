// SPDX-License-Identifier: MPL-2.0
//
// Video playlists (UI-083): the row on Home and the page of one playlist.
// A playlist plays in its own order: at the end of a video Up Next offers
// the next one of the playlist, not the next episode of the show. The
// user's own playlists are renamed, deleted and ordered here; those of a
// media server (Plex, NET-013) are edited on the server.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../start/first_frame.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/artwork.dart';
import '../widgets/cards.dart';
import '../widgets/focusable.dart';
import '../widgets/format.dart';
import '../widgets/local_pictures.dart';
import '../widgets/undo_snack.dart';
import 'detail_actions.dart'
    show DetailMenuEntry, DetailMenuSection, DetailMoreButton;
import 'library_item_menu.dart';
import 'music/music_widgets.dart';
import 'music/playlist_io.dart' show askPlaylistName;
import 'playback.dart';

/// Opens the page of [playlist] in the current (section) navigator.
void openVideoPlaylist(BuildContext context, VideoPlaylist playlist) =>
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => VideoPlaylistScreen(playlist: playlist),
        ),
      ),
    );

/// Plays [items] in order from [index], from the saved position.
Future<void> playPlaylist(
  BuildContext context,
  List<LibraryItem> items,
  int index,
) async {
  final library = Services.read(context).library;
  final item = items[index];
  final start = resumePositionMs(await library.progress(item.id));
  if (!context.mounted) return;
  await playVideo(
    context,
    item,
    startPositionMs: start,
    then: items.sublist(index + 1),
  );
}

/// Runs [load] now and, a moment after they stop, after changes of the
/// playlists: a scan reports many in a row.
mixin _PlaylistReload<T extends StatefulWidget> on State<T> {
  StreamSubscription<void>? _changes;
  Timer? _soon;
  LibraryLists? _lists;

  void load(LibraryLists lists);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final lists = switch (Services.of(context).library) {
      final LibraryLists l => l,
      _ => null,
    };
    if (identical(lists, _lists)) return;
    _lists = lists;
    unawaited(_changes?.cancel());
    _changes = lists?.playlistChanges.listen((_) {
      _soon?.cancel();
      _soon = Timer(const Duration(milliseconds: 150), () {
        if (mounted && identical(lists, _lists)) load(lists);
      });
    });
    if (lists != null) load(lists);
  }

  @override
  void dispose() {
    _soon?.cancel();
    unawaited(_changes?.cancel());
    super.dispose();
  }
}

/// «Плейлисты» on Home, most recently changed first; nothing without any.
class VideoPlaylistsRow extends StatefulWidget {
  const VideoPlaylistsRow({super.key});

  /// How many playlists the row shows.
  static const limit = 20;

  @override
  State<VideoPlaylistsRow> createState() => _VideoPlaylistsRowState();
}

class _VideoPlaylistsRowState extends State<VideoPlaylistsRow>
    with _PlaylistReload, FirstFramePart {
  /// With the video whose still the card shows.
  List<(VideoPlaylist, LibraryItem?)> _playlists = const [];
  int _load = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_lists == null) partRead();
  }

  @override
  Future<void> load(LibraryLists lists) async {
    final load = ++_load;
    try {
      final all = await lists.playlists();
      final found = [
        for (final p in all.take(VideoPlaylistsRow.limit))
          (p, (await lists.playlistItems(p.id)).firstOrNull),
      ];
      if (mounted && load == _load) setState(() => _playlists = found);
    } catch (_) {
      // The library closed meanwhile: keep what is shown.
    }
    partRead();
  }

  @override
  Widget build(BuildContext context) {
    if (_playlists.isEmpty) return const SizedBox.shrink();
    final d = KDensity.of(context);
    final l = context.l10n;
    return Padding(
      padding: EdgeInsets.only(bottom: d.rowGap),
      child: MediaRow(
        key: const ValueKey('home-row-playlists'),
        title: l.homePlaylists,
        itemCount: _playlists.length,
        height:
            d.landscapeWidth * 9 / 16 +
            cardCaptionHeight(d, MediaQuery.textScalerOf(context)) +
            (d.isTv ? 12 : 6),
        itemBuilder: (context, i) {
          final (p, first) = _playlists[i];
          return LandscapeCard(
            key: ValueKey('video-playlist-${p.id}'),
            width: d.landscapeWidth,
            seed: first?.id ?? 'playlist:${p.id}',
            imageUrl: first?.backdropUrl ?? posterOf(context, first),
            title: p.name,
            subtitle: [
              l.libraryPlaylistCount(p.itemCount),
              ?p.server,
            ].join(' · '),
            onTap: () => openVideoPlaylist(context, p),
          );
        },
      ),
    );
  }
}

/// One video of the page with what its row says.
typedef _Entry = ({LibraryItem item, LibraryItem? show, Progress? progress});

/// A playlist: its videos in order.
class VideoPlaylistScreen extends StatefulWidget {
  const VideoPlaylistScreen({super.key, required this.playlist});

  final VideoPlaylist playlist;

  @override
  State<VideoPlaylistScreen> createState() => _VideoPlaylistScreenState();
}

class _VideoPlaylistScreenState extends State<VideoPlaylistScreen>
    with _PlaylistReload {
  late VideoPlaylist _playlist = widget.playlist;

  /// Null until loaded.
  List<_Entry>? _entries;
  int _load = 0;

  /// The focus of every row, by its video: a row that changes its place is
  /// built anew and would lose it (BUG-688).
  final _rows = <String, FocusNode>{};

  FocusNode _rowOf(String id) =>
      _rows.putIfAbsent(id, () => FocusNode(debugLabel: 'playlist row $id'));

  @override
  void dispose() {
    for (final node in _rows.values) {
      node.dispose();
    }
    super.dispose();
  }

  /// Gives the focus to the row of [id] once the list stands, and brings the
  /// row into view: it may have moved past the edge of the page.
  void _focusRow(String id) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final node = mounted ? _rows[id] : null;
        final row = node?.context;
        if (node == null || row == null) return;
        node.requestFocus();
        for (final edge in const [
          ScrollPositionAlignmentPolicy.keepVisibleAtStart,
          ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        ]) {
          unawaited(Scrollable.ensureVisible(row, alignmentPolicy: edge));
        }
        wholeOnTv(node);
      });

  @override
  Future<void> load(LibraryLists lists) async {
    final load = ++_load;
    final library = Services.read(context).library;
    try {
      final now = (await lists.playlists())
          .where((p) => p.id == _playlist.id)
          .firstOrNull;
      // Deleted: the page is closing with its last look.
      if (now == null) return;
      final shows = <String, LibraryItem?>{};
      final entries = <_Entry>[];
      for (final item in await lists.playlistItems(now.id)) {
        final showId = item.kind == ItemKind.episode ? item.showId : null;
        if (showId != null && !shows.containsKey(showId)) {
          shows[showId] = await library.item(showId);
        }
        entries.add((
          item: item,
          show: shows[showId],
          progress: await library.progress(item.id),
        ));
      }
      if (!mounted || load != _load) return;
      setState(() {
        _playlist = now;
        _entries = entries;
      });
    } catch (_) {
      // The library closed meanwhile: keep what is shown.
    }
  }

  List<LibraryItem> get _items => [
    for (final e in _entries ?? const <_Entry>[]) e.item,
  ];

  /// Where «Смотреть» starts: the first video not watched yet, else the
  /// first one.
  int get _next {
    final i = _entries!.indexWhere((e) => !(e.progress?.watched ?? false));
    return i < 0 ? 0 : i;
  }

  Future<void> _play(int index) async {
    await playPlaylist(context, _items, index);
    if (_lists case final lists? when mounted) await load(lists);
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
    await _lists?.renamePlaylist(_playlist.id, name);
  }

  /// At once, with «Отменить» (QA-015): the list comes back with its videos.
  Future<void> _delete() async {
    final lists = _lists;
    if (lists == null) return;
    final l = context.l10n;
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final name = _playlist.name;
    final ids = [for (final i in await lists.playlistItems(_playlist.id)) i.id];
    await lists.deletePlaylist(_playlist.id);
    unawaited(nav.maybePop());
    final undone = await showUndoSnack(
      messenger,
      message: l.musicPlaylistDeleted(name),
      undoLabel: l.commonUndo,
    );
    if (!undone) return;
    final back = await lists.createPlaylist(name);
    for (final id in ids) {
      await lists.addToPlaylist(back.id, id);
    }
  }

  Future<void> _remove(LibraryItem item, {bool focused = false}) async {
    final lists = _lists;
    if (lists == null) return;
    final l = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final id = _playlist.id;
    final before = [for (final i in _items) i.id];
    if (await lists.removeFromPlaylist(id, item.id) == 0) return;
    if (!mounted) return;
    // The row that takes its place, or the one before the end.
    final at = before.indexOf(item.id);
    final rest = [...before]..remove(item.id);
    if (focused && at >= 0 && rest.isNotEmpty) {
      final next = rest[at.clamp(0, rest.length - 1)];
      setState(
        () => _entries = [
          for (final e in _entries!)
            if (e.item.id != item.id) e,
        ],
      );
      _focusRow(next);
    }
    final undone = await showUndoSnack(
      messenger,
      message: l.musicPlaylistTrackRemoved(item.title),
      undoLabel: l.commonUndo,
    );
    if (!undone) return;
    await lists.addToPlaylist(id, item.id);
    await lists.reorderPlaylist(id, before);
  }

  /// Shows the new order at once, then saves it.
  void _move(int from, int to, {bool focused = false}) {
    final entries = [..._entries!];
    entries.insert(to, entries.removeAt(from));
    // A load that is still running has the old order.
    _load++;
    setState(() => _entries = entries);
    if (focused) _focusRow(entries[to].item.id);
    unawaited(
      _lists?.reorderPlaylist(_playlist.id, [for (final i in _items) i.id]),
    );
  }

  Future<void> _menu(int i, Offset at) {
    final item = _entries![i].item;
    // Opened from the row with a remote or the keyboard: it stays there.
    final focused = _rowOf(item.id).hasFocus;
    return showLibraryItemMenu(
      context,
      item,
      show: _entries![i].show,
      position: at,
      playlist: _playlist.fromServer
          ? null
          : PlaylistPlace(
              onRemove: () => unawaited(_remove(item, focused: focused)),
              onUp: i == 0 ? null : () => _move(i, i - 1, focused: focused),
              onDown: i == _entries!.length - 1
                  ? null
                  : () => _move(i, i + 1, focused: focused),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final entries = _entries;
    final own = !_playlist.fromServer;
    final none = entries == null || entries.isEmpty;
    final first = none ? null : entries.first.item;
    final total = [
      for (final e in entries ?? const <_Entry>[]) e.item.durationMs ?? 0,
    ].fold(0, (a, b) => a + b);
    final started =
        !none && resumePositionMs(entries[_next].progress) > 0 || _nextIsLater;
    final artUrl = posterOf(context, first) ?? first?.backdropUrl;
    final artSeed = first?.id ?? 'playlist:${_playlist.id}';
    return MusicPage(
      key: const ValueKey('video-playlist-page'),
      slivers: [
        SliverToBoxAdapter(
          child: CoverPageHeader(
            art: Artwork(url: artUrl, seed: artSeed, style: ArtStyle.album),
            artUrl: artUrl,
            artSeed: artSeed,
            overline: switch (_playlist.server) {
              final server? => l.musicServerPlaylistLabel(server),
              null => l.musicPlaylistLabel,
            },
            title: _playlist.name,
            facts: [
              l.libraryPlaylistCount(entries?.length ?? _playlist.itemCount),
              formatRuntime(l, total),
            ].where((s) => s.isNotEmpty).join('  ·  '),
            primary: KButton(
              key: const ValueKey('video-playlist-play'),
              label: started ? l.libraryMenuResume : l.commonPlay,
              icon: Icons.play_arrow_rounded,
              primary: true,
              lens: true,
              expand: CoverHero.stacked(context),
              autofocus: !d.isPhone,
              onPressed: none ? null : () => _play(_next),
            ),
            round: [
              if (own)
                DetailMoreButton(
                  title: _playlist.name,
                  sections: () => [
                    DetailMenuSection([
                      DetailMenuEntry(
                        key: const ValueKey('video-playlist-rename'),
                        icon: Icons.edit_outlined,
                        label: l.filesRename,
                        onPick: () => unawaited(_rename()),
                      ),
                    ]),
                    DetailMenuSection([
                      DetailMenuEntry(
                        key: const ValueKey('video-playlist-delete'),
                        icon: Icons.delete_outline_rounded,
                        label: l.musicSmartDelete,
                        destructive: true,
                        onPick: () => unawaited(_delete()),
                      ),
                    ]),
                  ],
                ),
            ],
          ),
        ),
        if (entries != null && entries.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: 24),
              child: EmptyState(
                icon: Icons.playlist_play_rounded,
                title: own
                    ? l.libraryPlaylistNoVideosHint
                    : l.libraryPlaylistNoVideos,
              ),
            ),
          ),
        if (!none)
          SliverPadding(
            padding: musicPagePadding(d),
            sliver: SliverReorderableList(
              itemCount: entries.length,
              onReorderItem: _move,
              itemBuilder: (context, i) => _PlaylistTile(
                key: ValueKey('video-playlist-item-${entries[i].item.id}'),
                entry: entries[i],
                focusNode: _rowOf(entries[i].item.id),
                // A remote cannot drag: the menu moves the row there.
                dragIndex: own && !d.isTv ? i : null,
                onTap: () => _play(i),
                onContextMenu: (at) => _menu(i, at),
              ),
            ),
          ),
      ],
    );
  }

  /// «Смотреть» starts past the first video: the playlist goes on.
  bool get _nextIsLater => (_entries?.isNotEmpty ?? false) && _next > 0;
}

/// A video of the playlist: still, title, what it is, how far it is
/// watched, and the handle that drags it.
class _PlaylistTile extends StatelessWidget {
  const _PlaylistTile({
    super.key,
    required this.entry,
    required this.focusNode,
    required this.onTap,
    required this.onContextMenu,
    this.dragIndex,
  });

  final _Entry entry;
  final FocusNode focusNode;
  final VoidCallback onTap;
  final ValueChanged<Offset> onContextMenu;

  /// Its place for the drag handle; null without one.
  final int? dragIndex;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final theme = Theme.of(context);
    final (:item, :show, :progress) = entry;
    final watched = progress?.watched ?? false;
    final duration = progress?.durationMs ?? 0;
    final fraction = watched || duration <= 0
        ? 0.0
        : (progress!.positionMs / duration).clamp(0.0, 1.0);
    final subtitle = [
      if (item.kind == ItemKind.episode) ...[
        ?show?.title,
        if (item.season != null && item.episode != null) episodeCode(l, item),
      ] else if (item.year case final y?)
        '$y',
      formatRuntime(l, item.durationMs),
      if (watched) l.watchedDone,
    ].where((s) => s.isNotEmpty).join(' · ');
    final art = Artwork(
      url:
          item.backdropUrl ??
          show?.backdropUrl ??
          posterOf(context, item) ??
          posterOf(context, show),
      seed: item.id,
      style: ArtStyle.backdrop,
    );
    final width = d.isPhone ? 112.0 : 144.0;
    return Row(
      children: [
        Expanded(
          child: KFocusable(
            focusNode: focusNode,
            onActivate: onTap,
            onContextMenu: onContextMenu,
            focusScale: 1,
            light: false,
            shadow: false,
            semanticLabel: '${item.title}, $subtitle',
            builder: (context, focused) => ExcludeSemantics(
              child: AnimatedContainer(
                duration: KMotion.focus,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: focused ? KColors.hover : Colors.transparent,
                  borderRadius: BorderRadius.circular(d.controlRadius),
                ),
                child: Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: SizedBox(
                        width: width,
                        height: width * 9 / 16,
                        child: fraction > 0
                            ? ProgressStill(fraction: fraction, child: art)
                            : Opacity(opacity: watched ? .55 : 1, child: art),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.title,
                            maxLines: d.isPhone ? 2 : 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelMedium,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (dragIndex case final i?)
          ReorderableDragStartListener(
            key: ValueKey('video-playlist-drag-${item.id}'),
            index: i,
            child: Tooltip(
              message: l.libraryPlaylistDrag,
              child: MouseRegion(
                cursor: SystemMouseCursors.grab,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Icon(
                    Icons.drag_handle_rounded,
                    color: KColors.textSecondary,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

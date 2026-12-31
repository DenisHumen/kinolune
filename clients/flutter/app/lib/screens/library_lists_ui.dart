// SPDX-License-Identifier: MPL-2.0
//
// LIB-010 in the app: favorites, "Add to playlist" and the version picker
// shown on play when a movie has several files (4K, 1080p, Director's Cut).
// Available when the library implements [LibraryLists] (the Rust core and
// the demo library); the v0 fallback has none.

import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../platform/local_path.dart';
import '../services/app_services.dart';
import '../sources/source_text.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/k_overlays.dart';
import 'video_playlists.dart' show openVideoPlaylist;

/// The lists of the app's library, or null if it has none.
LibraryLists? libraryListsOf(BuildContext context) =>
    switch (Services.read(context).library) {
      final LibraryLists l => l,
      _ => null,
    };

/// Adds [item] to the favorites or removes it, with a confirmation unless
/// the screen shows it itself ([confirm] false).
Future<void> setFavorite(
  BuildContext context,
  LibraryLists lists,
  LibraryItem item,
  bool favorite, {
  bool confirm = true,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final l = context.l10n;
  final services = Services.read(context);
  await lists.setFavorite(item.id, favorite);
  // NET-014: a Jellyfin item's favorite is the server's too.
  await services.tellServers(() async {
    try {
      await services.jellyfin?.setFavorite(item.id, favorite);
    } catch (e) {
      debugPrint('Jellyfin favorite of ${item.id} not sent: $e');
    }
  });
  if (!confirm) return;
  messenger
    ?..removeCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(
          favorite ? l.libraryFavoriteAdded : l.libraryFavoriteRemoved,
        ),
      ),
    );
}

/// Picks a video playlist (or makes a new one) and adds [item] to it: a
/// movie, an episode or every episode of a show.
Future<void> showAddToPlaylistDialog(
  BuildContext context,
  LibraryLists lists,
  LibraryItem item,
) async {
  // NET-013: playlists mirrored from a Plex server are edited there.
  final playlists = [
    for (final p in await lists.playlists())
      if (!p.fromServer) p,
  ];
  if (!context.mounted) return;
  final chosen = await showKDialog<_PlaylistChoice>(
    context: context,
    builder: (_) => _PlaylistDialog(playlists: playlists),
  );
  if (chosen == null || !context.mounted) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final nav = Navigator.of(context);
  final l = context.l10n;
  final playlist = switch (chosen) {
    _Existing(:final playlist) => playlist,
    _New(:final name) => await lists.createPlaylist(name),
  };
  final added = await lists.addToPlaylist(playlist.id, item.id);
  messenger
    ?..removeCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(
          added > 0
              ? l.libraryPlaylistAdded(playlist.name)
              : l.libraryPlaylistAlready(playlist.name),
        ),
        // UI-083: with an action Flutter keeps it until it is pressed.
        persist: false,
        action: SnackBarAction(
          key: const ValueKey('playlist-open'),
          label: l.noticeOpen,
          onPressed: () {
            if (nav.mounted) openVideoPlaylist(nav.context, playlist);
          },
        ),
      ),
    );
}

sealed class _PlaylistChoice {
  const _PlaylistChoice();
}

class _Existing extends _PlaylistChoice {
  const _Existing(this.playlist);
  final VideoPlaylist playlist;
}

class _New extends _PlaylistChoice {
  const _New(this.name);
  final String name;
}

class _PlaylistDialog extends StatefulWidget {
  const _PlaylistDialog({required this.playlists});

  final List<VideoPlaylist> playlists;

  @override
  State<_PlaylistDialog> createState() => _PlaylistDialogState();
}

class _PlaylistDialogState extends State<_PlaylistDialog> {
  final _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _create() {
    final name = _name.text.trim();
    if (name.isNotEmpty) Navigator.pop<_PlaylistChoice>(context, _New(name));
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(l.libraryMenuPlaylist),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.playlists.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(
                    l.libraryPlaylistEmpty,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: KColors.textSecondary,
                    ),
                  ),
                ),
              for (final p in widget.playlists)
                ListTile(
                  key: ValueKey('playlist-${p.id}'),
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.playlist_play_rounded),
                  title: Text(p.name, overflow: TextOverflow.ellipsis),
                  subtitle: Text(l.libraryPlaylistCount(p.itemCount)),
                  onTap: () =>
                      Navigator.pop<_PlaylistChoice>(context, _Existing(p)),
                ),
              const SizedBox(height: 8),
              TextField(
                textCapitalization: TextCapitalization.sentences,
                key: const ValueKey('playlist-new-name'),
                controller: _name,
                autofocus: widget.playlists.isEmpty,
                decoration: InputDecoration(
                  labelText: l.libraryPlaylistNew,
                  hintText: l.libraryPlaylistName,
                ),
                onSubmitted: (_) => _create(),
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
          key: const ValueKey('playlist-create'),
          onPressed: _create,
          child: Text(l.libraryPlaylistCreate),
        ),
      ],
    );
  }
}

/// The item to play: [item] itself, or — when it has several versions —
/// the version the user picks, as an item playing that file. Null if the
/// picker was dismissed.
Future<LibraryItem?> chooseVersion(
  BuildContext context,
  LibraryItem item,
) async {
  final lists = libraryListsOf(context);
  if (item.versionCount < 2 || lists == null) return item;
  final List<MediaVersion> versions;
  try {
    versions = await lists.versions(item.id);
  } catch (_) {
    return item;
  }
  if (versions.length < 2 || !context.mounted) return item;
  final picked = await showKDialog<MediaVersion>(
    context: context,
    builder: (_) =>
        _VersionDialog(item: item, lists: lists, versions: versions),
  );
  if (picked == null) return null;
  return item.withFile(
    picked.filePath,
    streamUri: picked.streamUri,
    durationMs: picked.durationMs,
    unplayable: picked.unplayable,
  );
}

class _VersionDialog extends StatefulWidget {
  const _VersionDialog({
    required this.item,
    required this.lists,
    required this.versions,
  });

  final LibraryItem item;
  final LibraryLists lists;
  final List<MediaVersion> versions;

  @override
  State<_VersionDialog> createState() => _VersionDialogState();
}

class _VersionDialogState extends State<_VersionDialog> {
  late List<MediaVersion> _versions = widget.versions;

  Future<void> _makeDefault(MediaVersion v) async {
    await widget.lists.setDefaultVersion(widget.item.id, v.id);
    final fresh = await widget.lists.versions(widget.item.id);
    if (mounted) setState(() => _versions = fresh);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final sources = Services.read(context).managedSources;
    // BUG-217: two versions called the same are told apart by their files,
    // files called the same by where they lie (BUG-472).
    String? file(MediaVersion v) {
      final same = _versions.where((o) => o.label == v.label).toList();
      if (same.length < 2) return null;
      String name(MediaVersion v) => v.filePath.split(RegExp(r'[/\\]')).last;
      String place(MediaVersion v) =>
          sourceOfFile(sources, v.filePath)?.name ?? '';
      final twins = same.where((o) => name(o) == name(v)).toList();
      if (twins.length < 2) return name(v);
      final where = place(v);
      return where.isNotEmpty &&
              twins.where((o) => place(o) == where).length == 1
          ? '$where · ${name(v)}'
          : displayLocalPath(v.filePath);
    }

    return SimpleDialog(
      title: Text(l.libraryVersionsTitle),
      children: [
        for (final v in _versions)
          ListTile(
            key: ValueKey('version-${v.id}'),
            autofocus: v.isDefault,
            leading: Icon(
              v.isDefault ? Icons.play_circle_fill_rounded : Icons.play_circle,
            ),
            title: Text(v.label, overflow: TextOverflow.ellipsis),
            subtitle: v.isDefault || file(v) != null
                ? Text(
                    [
                      ?file(v),
                      if (v.isDefault) l.libraryVersionDefault,
                    ].join(' · '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: KColors.textSecondary,
                    ),
                  )
                : null,
            trailing: v.isDefault
                ? null
                : IconButton(
                    key: ValueKey('version-default-${v.id}'),
                    tooltip: l.libraryVersionMakeDefault,
                    icon: const Icon(Icons.push_pin_outlined),
                    onPressed: () => _makeDefault(v),
                  ),
            onTap: () => Navigator.pop<MediaVersion>(context, v),
          ),
      ],
    );
  }
}

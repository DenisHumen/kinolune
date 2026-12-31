// SPDX-License-Identifier: MPL-2.0
//
// Context menu of a playlist card (BUG-454, like the album's in
// album_menu.dart): a long press, a right click, the menu key or a held OK.
// A playlist of a server is changed on the server: it can only be played,
// queued and exported here. Renaming and deleting are shared with the page
// of the playlist.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../features/music/playlist_actions.dart';
import '../../features/music/smart_playlists.dart';
import '../../integration/library.dart';
import '../../l10n/l10n.dart';
import '../../services/app_services.dart';
import '../../widgets/long_press_menu.dart';
import '../../widgets/undo_snack.dart';
import 'music_play.dart';
import 'music_widgets.dart';
import 'playlist_io.dart';
import 'smart_playlist_pages.dart' show editSmartPlaylist;

/// Entries of the menu; keys `playlist-menu-<name>`.
enum PlaylistMenuAction {
  play,
  shuffle,
  playNext,
  addToQueue,
  rename,
  rules,
  export,
  delete,
}

/// The menu of [playlist]; its tracks are read when one of them is needed.
Future<void> showPlaylistMenu(
  BuildContext context,
  LibraryMusic music,
  MusicIndex index,
  MusicPlaylist playlist, {
  required List<CoverArt>? covers,
  required String subtitle,
  required Offset position,
}) => _showMenu(
  context,
  name: playlist.name,
  covers: covers,
  subtitle: subtitle,
  position: position,
  empty: playlist.trackCount == 0,
  tracks: () async {
    final byId = {for (final t in index.tracks) t.id: t};
    return [
      for (final i in await music.musicPlaylistItems(playlist.id))
        byId[i.id] ?? MusicTrack.fromItem(i),
    ];
  },
  rename: playlist.fromServer
      ? null
      : () => renamePlaylist(context, music, playlist),
  delete: playlist.fromServer
      ? null
      : () => deletePlaylist(context, music, playlist),
);

/// The menu of a smart playlist with its [tracks] of now.
Future<void> showSmartPlaylistMenu(
  BuildContext context,
  SmartPlaylist playlist,
  List<MusicTrack> tracks, {
  required List<CoverArt>? covers,
  required String subtitle,
  required Offset position,
}) => _showMenu(
  context,
  name: playlist.name,
  covers: covers,
  subtitle: subtitle,
  position: position,
  empty: tracks.isEmpty,
  tracks: () async => tracks,
  rules: () => editSmartPlaylist(context, initial: playlist),
  delete: () => deleteSmartPlaylist(context, playlist),
);

/// Asks for the new name of [playlist].
Future<void> renamePlaylist(
  BuildContext context,
  LibraryMusic music,
  MusicPlaylist playlist,
) async {
  final l = context.l10n;
  final name = await askPlaylistName(
    context,
    title: l.musicPlaylistRenameTitle,
    initial: playlist.name,
    action: l.commonSave,
  );
  if (name == null || name == playlist.name) return;
  await music.renameMusicPlaylist(playlist.id, name);
}

/// At once, with «Отменить» (QA-015): the list comes back with its tracks.
/// [close]: from its own page, which goes with it.
Future<void> deletePlaylist(
  BuildContext context,
  LibraryMusic music,
  MusicPlaylist playlist, {
  bool close = false,
}) async {
  final l = context.l10n;
  final nav = Navigator.of(context);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final ids = [
    for (final i in await music.musicPlaylistItems(playlist.id)) i.id,
  ];
  await music.deleteMusicPlaylist(playlist.id);
  if (close) unawaited(nav.maybePop());
  final undone = await showUndoSnack(
    messenger,
    message: l.musicPlaylistDeleted(playlist.name),
    undoLabel: l.commonUndo,
  );
  if (undone) await createPlaylistWith(music, playlist.name, ids);
}

/// [deletePlaylist] of a smart one: its rules come back.
Future<void> deleteSmartPlaylist(
  BuildContext context,
  SmartPlaylist playlist, {
  bool close = false,
}) async {
  final l = context.l10n;
  final store = Services.read(context).smartPlaylists;
  final nav = Navigator.of(context);
  final messenger = ScaffoldMessenger.maybeOf(context);
  await store.delete(playlist.id);
  if (close) unawaited(nav.maybePop());
  final undone = await showUndoSnack(
    messenger,
    message: l.musicSmartDeleted(playlist.name),
    undoLabel: l.commonUndo,
  );
  if (undone) await store.save(playlist);
}

Future<void> _showMenu(
  BuildContext context, {
  required String name,
  required List<CoverArt>? covers,
  required String subtitle,
  required Offset position,
  required bool empty,
  required Future<List<MusicTrack>> Function() tracks,
  Future<void> Function()? rename,
  Future<void> Function()? rules,
  Future<void> Function()? delete,
}) async {
  final l = context.l10n;
  LongPressMenuAction<PlaylistMenuAction> entry(
    PlaylistMenuAction a,
    IconData icon,
    String label, {
    bool enabled = true,
  }) => LongPressMenuAction(
    value: a,
    key: ValueKey('playlist-menu-${a.name}'),
    icon: icon,
    label: label,
    destructive: a == PlaylistMenuAction.delete,
    enabled: enabled,
  );
  final chosen = await showLongPressMenu<PlaylistMenuAction>(
    context,
    label: l.commonCardMenuLabel(name),
    origin: position,
    preview: LongPressMenuPreview(
      aspectRatio: 1,
      art: PlaylistArt(name: name, covers: covers),
      title: name,
      subtitle: subtitle,
    ),
    quick: [
      entry(
        PlaylistMenuAction.play,
        Icons.play_arrow_rounded,
        l.musicPlay,
        enabled: !empty,
      ),
      entry(
        PlaylistMenuAction.shuffle,
        Icons.shuffle,
        l.commonShuffle,
        enabled: !empty,
      ),
    ],
    sections: [
      [
        entry(
          PlaylistMenuAction.playNext,
          Icons.playlist_play_rounded,
          l.musicPlayNext,
          enabled: !empty,
        ),
        entry(
          PlaylistMenuAction.addToQueue,
          Icons.queue_music_rounded,
          l.musicAddToQueue,
          enabled: !empty,
        ),
      ],
      [
        if (rename != null)
          entry(PlaylistMenuAction.rename, Icons.edit_outlined, l.filesRename),
        if (rules != null)
          entry(PlaylistMenuAction.rules, Icons.tune_rounded, l.musicSmartEdit),
        entry(
          PlaylistMenuAction.export,
          Icons.file_upload_outlined,
          l.musicM3uExport,
          enabled: !empty,
        ),
      ],
      [
        if (delete != null)
          entry(
            PlaylistMenuAction.delete,
            Icons.delete_outline_rounded,
            l.musicSmartDelete,
          ),
      ],
    ],
  );
  if (chosen == null || !context.mounted) return;
  switch (chosen) {
    case PlaylistMenuAction.rename:
      return rename?.call();
    case PlaylistMenuAction.rules:
      return rules?.call();
    case PlaylistMenuAction.delete:
      return delete?.call();
    default:
  }
  final all = await tracks();
  if (!context.mounted || all.isEmpty) return;
  switch (chosen) {
    case PlaylistMenuAction.shuffle:
      playMusic(context, all, shuffle: true, source: name);
    case PlaylistMenuAction.playNext:
      await queueMusic(context, all, next: true);
    case PlaylistMenuAction.addToQueue:
      await queueMusic(context, all, next: false);
    case PlaylistMenuAction.export:
      await exportM3u(context, name, all);
    default:
      playMusic(context, all, source: name);
  }
}

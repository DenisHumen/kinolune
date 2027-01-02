// SPDX-License-Identifier: MPL-2.0
//
// Context menu of an album card (UI-063 style, LIB-029): a long press, a
// right click, the menu key or a held OK on an album in Home, the music
// Home, Search, the Library grid, «More by» and an artist page. The cover
// lifts into a preview (title, artist, year, track count) with a quick row
// (Play, Shuffle), the queue entries, «Go to artist» and, at the bottom in red,
// «Удалить»: every track of the album leaves its source (to the source's
// trash by default) after the confirmation that lists the files
// (media_delete_ui.dart). A kid profile gets no «Удалить»; an album with
// a track on a read-only source gets it greyed out with «только чтение».

import 'package:material_ui/material_ui.dart';

import '../../integration/library.dart';
import '../../l10n/l10n.dart';
import '../../services/app_services.dart';
import '../../widgets/artwork.dart';
import '../../widgets/local_pictures.dart';
import '../../widgets/long_press_menu.dart';
import '../media_delete_ui.dart';
import 'music_pages.dart' show openAlbum, openArtist;
import 'music_play.dart';
import 'music_widgets.dart';

/// Entries of [showAlbumMenu]; keys `album-menu-<name>`.
enum AlbumMenuAction { play, shuffle, playNext, addToQueue, artist, delete }

/// Key of the album page's «Удалить альбом» (tests, test-catalog).
const albumDeleteKey = ValueKey('music-album-delete');

/// How «Удалить» is offered for [album]: not on a kid profile; every
/// source its tracks lie on (an album may span a laptop folder and a NAS)
/// must be writable.
Future<MediaDeleteOffer> albumDeleteOffer(
  BuildContext context,
  MusicAlbum album,
) {
  final services = Services.read(context);
  if (album.tracks.isEmpty || services.profileControl.restricted) {
    return Future.value(MediaDeleteOffer.none);
  }
  return mediaDeleteOffer(services.library, [
    for (final t in album.tracks) t.item,
  ]);
}

/// Whether «Удалить» is offered for [album] (see [albumDeleteOffer]).
Future<bool> canDeleteAlbum(BuildContext context, MusicAlbum album) async =>
    await albumDeleteOffer(context, album) == MediaDeleteOffer.offered;

/// The confirmation and the delete of every track of [album]. True when
/// something was deleted.
Future<bool> confirmDeleteAlbum(BuildContext context, MusicAlbum album) {
  if (album.tracks.isEmpty) return Future.value(false);
  return confirmDeleteMedia(
    context,
    album.first.item,
    items: [for (final t in album.tracks) t.item],
    title: albumTitle(context.l10n, album),
  );
}

/// [showAlbumMenu] for a card made of plain [tracks] (Home): the album is
/// the one of the Music section.
Future<void> showAlbumMenuOf(
  BuildContext context,
  List<LibraryItem> tracks, {
  required Offset position,
}) async {
  final first = MusicTrack.fromItem(tracks.first);
  var index = MusicIndex.empty;
  try {
    final all = await libraryMusic(Services.read(context).library)
        .musicTracks()
        .first;
    index = MusicIndex([
      for (final t in all)
        if (!t.audiobook) t,
    ]);
  } catch (e) {
    debugPrint('Music of the album menu not read: $e');
  }
  if (!context.mounted) return;
  if (index.albumOf(first) == null) {
    index = MusicIndex([for (final t in tracks) MusicTrack.fromItem(t)]);
  }
  final album = index.albumOf(first);
  if (album == null) return;
  await showAlbumMenu(context, index, album, position: position);
}

/// Shows the menu of [album] (of [index]) opened at [position] (global) and
/// runs the chosen action.
Future<void> showAlbumMenu(
  BuildContext context,
  MusicIndex index,
  MusicAlbum album, {
  required Offset position,
}) async {
  final l = context.l10n;
  final delete = await albumDeleteOffer(context, album);
  if (!context.mounted) return;
  final artist = album.artist == null ? null : index.artistNamed(album.artist!);
  final title = albumTitle(l, album);
  final readOnly = delete == MediaDeleteOffer.readOnly;
  LongPressMenuAction<AlbumMenuAction> entry(
    AlbumMenuAction a,
    IconData icon,
    String label,
  ) => LongPressMenuAction(
    value: a,
    key: ValueKey('album-menu-${a.name}'),
    icon: icon,
    label: label,
    destructive: a == AlbumMenuAction.delete,
    enabled: !(a == AlbumMenuAction.delete && readOnly),
    note: a == AlbumMenuAction.delete && readOnly
        ? l.libraryDeleteReadOnlyNote
        : null,
  );
  final chosen = await showLongPressMenu<AlbumMenuAction>(
    context,
    label: l.commonCardMenuLabel(title),
    origin: position,
    onPreviewTap: () => openAlbum(context, index, album),
    preview: LongPressMenuPreview(
      aspectRatio: 1,
      art: Builder(
        builder: (context) => Artwork(
          url: coverOf(context, album.artItem, album.artUrl),
          seed: album.artSeed,
          style: ArtStyle.album,
        ),
      ),
      title: title,
      subtitle: [
        albumArtist(l, album),
        if (album.year != null) '${album.year}',
        l.musicTrackCount(album.tracks.length),
      ].join(' · '),
    ),
    quick: [
      entry(AlbumMenuAction.play, Icons.play_arrow_rounded, l.musicPlay),
      entry(AlbumMenuAction.shuffle, Icons.shuffle, l.commonShuffle),
    ],
    sections: [
      [
        entry(
          AlbumMenuAction.playNext,
          Icons.playlist_play_rounded,
          l.musicPlayNext,
        ),
        entry(
          AlbumMenuAction.addToQueue,
          Icons.queue_music_rounded,
          l.musicAddToQueue,
        ),
      ],
      [
        if (artist != null)
          entry(
            AlbumMenuAction.artist,
            Icons.person_outline,
            l.musicGoToArtist,
          ),
      ],
      [
        if (delete != MediaDeleteOffer.none)
          entry(
            AlbumMenuAction.delete,
            Icons.delete_forever_outlined,
            l.libraryDeleteAction,
          ),
      ],
    ],
  );
  if (chosen == null || !context.mounted) return;
  switch (chosen) {
    case AlbumMenuAction.play:
      playMusic(context, album.tracks, source: title);
    case AlbumMenuAction.shuffle:
      playMusic(context, album.tracks, shuffle: true, source: title);
    case AlbumMenuAction.playNext:
      await queueMusic(context, album.tracks, next: true);
    case AlbumMenuAction.addToQueue:
      await queueMusic(context, album.tracks, next: false);
    case AlbumMenuAction.artist:
      if (artist != null) openArtist(context, index, artist);
    case AlbumMenuAction.delete:
      await confirmDeleteAlbum(context, album);
  }
}

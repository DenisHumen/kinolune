// SPDX-License-Identifier: MPL-2.0
//
// UI-063 for the Twitch archive (TWI-019, TWI-026): the menu of a saved
// stream, download or import — a long press, a right click, the menu key or
// a held OK on its card in «Медиатека», a found part, a part of a
// playthrough, or a row of «Записи» / «Загрузки». The cover lifts into a
// preview (title, channel, date, length, progress) with a quick row (Play,
// Open on Twitch, Copy link) and «Export for TwitchDownloader» under it.
// «Удалить запись» deletes the files from disk (video, chat, thumbnail)
// after a confirmation, then the entry.

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_haptics/pa_haptics.dart';

import '../../errors/friendly_errors.dart';
import '../../integration/library.dart' show Progress;
import '../../l10n/l10n.dart';
import '../../services/app_services.dart';
import '../../services/external_links.dart';
import '../../twitch/twitch_archive.dart';
import '../../widgets/artwork.dart';
import '../../widgets/long_press_menu.dart';
import 'twitch_archive_screens.dart'
    show archiveDuration, exportForTwitchDownloader;

/// Entries of [showSavedFileMenu]; keys `twitch-saved-menu-<name>`.
enum TwitchSavedMenuAction { play, openOnTwitch, copyLink, export, delete }

/// The twitch.tv page of [file]: its VOD, else its channel; null when
/// neither is known (an import without ids).
Uri? twitchPageOf(TwitchSavedFile file) {
  if (file.videoId case final v? when v.isNotEmpty) {
    return Uri.https('www.twitch.tv', '/videos/$v'); // l10n-ignore
  }
  if (file.login case final login? when login.isNotEmpty) {
    return Uri.https('www.twitch.tv', '/$login'); // l10n-ignore
  }
  return null;
}

/// Opens the menu of [file] at [position] (global); [onPlay] plays it the
/// way its card does (a part plays on with the next one).
Future<void> showSavedFileMenu(
  BuildContext context,
  TwitchSavedFile file, {
  required Offset position,
  required VoidCallback onPlay,
  Progress? progress,
}) async {
  final l = context.l10n;
  final page = twitchPageOf(file);
  LongPressMenuAction<TwitchSavedMenuAction> entry(
    TwitchSavedMenuAction a,
    IconData icon,
    String label,
  ) => LongPressMenuAction(
    value: a,
    key: ValueKey('twitch-saved-menu-${a.name}'),
    icon: icon,
    label: label,
  );
  final p = progress;
  final fraction = p == null || p.watched || p.durationMs <= 0
      ? null
      : (p.positionMs / p.durationMs).clamp(0.0, 1.0);
  final chosen = await showLongPressMenu<TwitchSavedMenuAction>(
    context,
    label: l.commonCardMenuLabel(file.title),
    origin: position,
    onPreviewTap: onPlay,
    preview: LongPressMenuPreview(
      art: Artwork(
        url: file.thumbnailPath,
        seed: 'stream-${file.assetId}',
        style: ArtStyle.backdrop,
        title: file.title,
      ),
      title: file.title,
      subtitle: [
        file.channel,
        if (file.recordedAt case final t?)
          MaterialLocalizations.of(context).formatMediumDate(t.toLocal()),
        if (file.duration case final d?) archiveDuration(d),
      ].join(' · '),
      progress: fraction,
    ),
    quick: [
      entry(TwitchSavedMenuAction.play, Icons.play_arrow_rounded, l.commonPlay),
      if (page != null) ...[
        entry(
          TwitchSavedMenuAction.openOnTwitch,
          Icons.open_in_new_rounded,
          l.twitchOpenOnTwitch,
        ),
        entry(
          TwitchSavedMenuAction.copyLink,
          Icons.link_rounded,
          l.twitchCopyLink,
        ),
      ],
    ],
    sections: [
      [
        entry(
          TwitchSavedMenuAction.export,
          Icons.drive_file_move_outline,
          l.twitchArchiveExport,
        ),
      ],
      [
        LongPressMenuAction(
          value: TwitchSavedMenuAction.delete,
          key: const ValueKey('twitch-saved-menu-delete'),
          icon: Icons.delete_outline_rounded,
          label: l.twitchArchiveDelete,
          destructive: true,
        ),
      ],
    ],
  );
  if (chosen == null || !context.mounted) return;
  switch (chosen) {
    case TwitchSavedMenuAction.play:
      onPlay();
    case TwitchSavedMenuAction.openOnTwitch:
      if (page != null) await openExternalLink(page);
    case TwitchSavedMenuAction.copyLink:
      if (page == null) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      await Clipboard.setData(ClipboardData(text: page.toString()));
      Haptics.play(HapticEvent.success);
      messenger?.showSnackBar(SnackBar(content: Text(l.twitchLinkCopied)));
    case TwitchSavedMenuAction.export:
      await exportForTwitchDownloader(context, file);
    case TwitchSavedMenuAction.delete:
      // The row goes with the file: keep what outlives its context.
      final messenger = ScaffoldMessenger.maybeOf(context);
      final archive = Services.read(context).twitchArchive;
      final ok = await confirmDestructive(
        context,
        title: l.twitchArchiveDeleteTitle(file.title),
        message: l.twitchArchiveDeleteMessage,
        confirmLabel: l.twitchArchiveDelete,
      );
      if (!ok) return;
      try {
        await archive?.delete(file.assetId);
        messenger?.showSnackBar(
          SnackBar(content: Text(l.twitchArchiveDeleted)),
        );
      } catch (e) {
        messenger?.showSnackBar(
          SnackBar(
            content: Text(l.twitchArchiveDeleteError(errorTextOf(l, e))),
          ),
        );
      }
  }
}

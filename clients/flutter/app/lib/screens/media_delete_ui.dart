// SPDX-License-Identifier: MPL-2.0
//
// «Удалить» of a movie, an episode, a show, a season (its episodes) or an
// album (its tracks), LIB-029: the item menu (UI-063) and the detail
// pages ask the library for the plan (the media files, the files next to
// them and the folders they leave empty, and the space it frees), show
// it in a confirmation and delete to the trash of the source (30 days, the
// default) or for good.
// A source the app cannot write: the menus show «Удалить» greyed out
// with «только чтение», the detail pages leave the button out; when that
// is only found out on delete, a snackbar says so and nothing is deleted
// from any source. A plan over several sources names the source of each
// line. A file open on the server gets an explanation with «Повторить»
// (BUG-204). On TV the remote starts on «Отмена».

import 'package:material_ui/material_ui.dart';

import '../files/file_size.dart';
import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/k_overlays.dart';

/// Keys of the confirmation (tests, docs/qa/test-catalog.md).
const detailDeleteKey = ValueKey('detail-delete');
const showSeasonDeleteKey = ValueKey('show-delete-season');
const mediaDeleteDialogKey = ValueKey('media-delete-dialog');
const mediaDeleteCancelKey = ValueKey('media-delete-cancel');
const mediaDeleteTrashKey = ValueKey('media-delete-trash');
const mediaDeleteForgetKey = ValueKey('media-delete-forget');
const mediaDeletePermanentKey = ValueKey('media-delete-permanent');
const mediaDeleteInUseKey = ValueKey('media-delete-in-use');
const mediaDeleteRetryKey = ValueKey('media-delete-retry');
const mediaDeleteSizeKey = ValueKey('media-delete-size');

/// Entries of a group shown before «и ещё N».
const _shownPerGroup = 5;

/// How «Удалить» is offered for an item.
enum MediaDeleteOffer {
  /// The library deletes no media: no entry.
  none,

  /// A source of the item cannot be written: greyed out with a hint.
  readOnly,

  /// Offered.
  offered,
}

/// How «Удалить» is offered for [items] (an album: its tracks, which may
/// lie on several sources): [MediaDeleteOffer.readOnly] when any of their
/// sources cannot be written. The write probe is cached per source.
Future<MediaDeleteOffer> mediaDeleteOffer(
  Library library,
  List<LibraryItem> items,
) async {
  final delete = mediaDeleteOf(library);
  if (delete == null || items.isEmpty) return MediaDeleteOffer.none;
  try {
    final writable = await Future.wait([
      for (final i in items) delete.canDelete(i),
    ]);
    return writable.every((w) => w)
        ? MediaDeleteOffer.offered
        : MediaDeleteOffer.readOnly;
  } catch (e) {
    debugPrint('Delete of ${items.first.id} not checked: $e');
    return MediaDeleteOffer.none;
  }
}

/// What a page shows for «Удалить» before [mediaDeleteOffer] answered
/// (BUG-129): offered, since the source is asked over the network and a
/// delete of a read-only one fails with the reason anyway.
MediaDeleteOffer mediaDeleteGuess(Library library) =>
    mediaDeleteOf(library) == null
    ? MediaDeleteOffer.none
    : MediaDeleteOffer.offered;

/// Whether «Удалить» is offered for [item]: the library deletes media and
/// the source of [item] can be written.
Future<bool> canDeleteMedia(Library library, LibraryItem item) async =>
    await mediaDeleteOffer(library, [item]) == MediaDeleteOffer.offered;

/// The confirmation and the delete of [item] (or of [items] instead, for a
/// season or an album, named [title]). True when something was deleted.
Future<bool> confirmDeleteMedia(
  BuildContext context,
  LibraryItem item, {
  List<LibraryItem>? items,
  String? title,
}) async {
  final l = context.l10n;
  final library = Services.read(context).library;
  final delete = mediaDeleteOf(library);
  if (delete == null) return false;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final ids = [
    for (final i in items ?? [item]) i.id,
  ];
  List<DeleteEntry> plan;
  try {
    plan = await delete.deletePlan(ids);
  } catch (e) {
    debugPrint('Delete plan of $ids not read: $e');
    messenger?.showSnackBar(SnackBar(content: Text(_errorText(l, e))));
    return false;
  }
  // A plan over several sources (an album split between a laptop and a
  // NAS) names the source of each line.
  final sourceIds = {for (final e in plan) e.sourceId};
  var sourceNames = const <int, String>{};
  if (sourceIds.length > 1) {
    try {
      sourceNames = {
        for (final s in await library.sources()) ?int.tryParse(s.id): s.name,
      };
    } catch (e) {
      debugPrint('Source names not read: $e');
    }
  }
  if (!context.mounted) return false;
  final permanent = await showKDialog<bool>(
    context: context,
    builder: (context) => _DeleteDialog(
      title: title ?? item.title,
      plan: plan,
      sourceNames: sourceIds.length > 1 ? sourceNames : null,
    ),
  );
  if (permanent == null || !context.mounted) return false;
  while (true) {
    try {
      await delete.deleteMedia(ids, permanent: permanent);
      break;
    } catch (e) {
      debugPrint('Delete of $ids failed: $e');
      // BUG-204: a file open on the server. The fix is there, not in the
      // app, so the explanation waits for the person and offers a retry.
      if (e is MediaDeleteException &&
          e.error == MediaDeleteError.inUse &&
          context.mounted) {
        final again = await showKDialog<bool>(
          context: context,
          builder: (_) => const _InUseDialog(),
        );
        if (again == true) continue;
        return false;
      }
      messenger?.showSnackBar(SnackBar(content: Text(_errorText(l, e))));
      return false;
    }
  }
  messenger?.showSnackBar(
    SnackBar(
      content: Text(
        plan.isEmpty
            ? l.libraryDeleteForgotten
            : permanent
            ? l.libraryDeleteDone
            : l.libraryDeleteTrashed,
      ),
    ),
  );
  return true;
}

String _errorText(AppLocalizations l, Object e) => switch (e) {
  MediaDeleteException(error: MediaDeleteError.readOnly) =>
    l.libraryDeleteReadOnly,
  MediaDeleteException(error: MediaDeleteError.denied) => l.libraryDeleteDenied,
  MediaDeleteException(error: MediaDeleteError.inUse) => l.libraryDeleteInUse,
  _ => l.libraryDeleteFailed,
};

/// «Файл сейчас открыт»: what holds it and «Повторить» (BUG-204).
class _InUseDialog extends StatelessWidget {
  const _InUseDialog();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return AlertDialog(
      key: mediaDeleteInUseKey,
      title: Text(l.libraryDeleteInUseTitle),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Text(l.libraryDeleteInUse),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(l.commonCancel),
        ),
        FilledButton(
          key: mediaDeleteRetryKey,
          autofocus: true,
          onPressed: () => Navigator.pop(context, true),
          child: Text(l.errorFixRetry),
        ),
      ],
    );
  }
}

class _DeleteDialog extends StatelessWidget {
  const _DeleteDialog({
    required this.title,
    required this.plan,
    this.sourceNames,
  });

  final String title;
  final List<DeleteEntry> plan;

  /// Names of the sources by id when the plan spans several: each line
  /// then starts with its source.
  final Map<int, String>? sourceNames;

  String _line(DeleteEntry e) {
    final names = sourceNames;
    if (names == null) return e.relPath;
    return '${names[e.sourceId] ?? '#${e.sourceId}'} · ${e.relPath}';
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final tv = KDensity.of(context).isTv;
    // The bytes the whole delete frees (LIB-029: «Освободится 4,2 ГБ»).
    final size = plan.fold<int>(0, (sum, e) => sum + e.sizeBytes);
    List<DeleteEntry> of(DeleteReason r) => [
      for (final e in plan)
        if (e.reason == r) e,
    ];
    final groups = [
      (DeleteReason.media, l.libraryDeleteMedia, of(DeleteReason.media)),
      (
        DeleteReason.satellite,
        l.libraryDeleteSatellites,
        of(DeleteReason.satellite),
      ),
      (DeleteReason.folder, l.libraryDeleteFolders, of(DeleteReason.folder)),
    ];
    return AlertDialog(
      key: mediaDeleteDialogKey,
      title: Text(l.libraryDeleteTitle(title)),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 420),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (plan.isEmpty) Text(l.libraryDeleteNothing),
              for (final (reason, label, entries) in groups)
                if (entries.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 8, bottom: 4),
                    child: Text(
                      '$label · ${entries.length}',
                      key: ValueKey('media-delete-group-${reason.name}'),
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                  for (final e in entries.take(_shownPerGroup))
                    Text(
                      _line(e),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  if (entries.length > _shownPerGroup)
                    Text(
                      l.libraryDeleteMore(entries.length - _shownPerGroup),
                      style: theme.textTheme.bodySmall,
                    ),
                ],
              if (size > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    l.libraryDeleteSize(
                      fileSize(l, Localizations.localeOf(context), size),
                    ),
                    key: mediaDeleteSizeKey,
                    style: theme.textTheme.titleSmall,
                  ),
                ),
              if (plan.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(l.libraryDeleteTrashNote),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: mediaDeleteCancelKey,
          autofocus: tv,
          onPressed: () => Navigator.pop(context),
          child: Text(l.commonCancel),
        ),
        // BUG-135: another device deleted the files before us. Nothing goes
        // to the trash; the delete only makes the library forget them.
        if (plan.isEmpty)
          FilledButton(
            key: mediaDeleteForgetKey,
            onPressed: () => Navigator.pop(context, false),
            child: Text(l.libraryDeleteForget),
          )
        else ...[
          TextButton(
            key: mediaDeletePermanentKey,
            style: TextButton.styleFrom(
              foregroundColor: theme.colorScheme.error,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: Text(l.libraryDeletePermanent),
          ),
          FilledButton(
            key: mediaDeleteTrashKey,
            onPressed: () => Navigator.pop(context, false),
            child: Text(l.libraryDeleteToTrash),
          ),
        ],
      ],
    );
  }
}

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
// The user's own server deletes its films itself, for its owner only
// (SRV-030): a device that is not signed in as the owner asks for the
// password once and goes on. A server that keeps its files says why: its
// owner switched deleting off, or it may not write to the folder (BUG-904).

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../files/file_size.dart';
import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../sources/source_manager.dart' show ManagedSource, SourceType;
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/k_overlays.dart';
import '../widgets/k_window.dart';
import '../widgets/thing_row.dart' show rowDetailStyle;
import 'server_owner_session.dart';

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

/// Kinds of sources that are never written (`READ_ONLY_KINDS` of
/// `pa-catalog/src/delete.rs`).
const _readOnlyTypes = {
  SourceType.nfs,
  SourceType.jellyfin,
  SourceType.emby,
  SourceType.plex,
  SourceType.subsonic,
  SourceType.dlna,
  SourceType.playlist,
  SourceType.mega,
  SourceType.gdrive,
  SourceType.onedrive,
  SourceType.dropbox,
};

/// What a page shows for «Удалить» of [item] before [mediaDeleteOffer]
/// answered (BUG-129): offered, since the source is asked over the network
/// and a delete of a read-only one fails with the reason anyway. A source of
/// a kind that is never written needs no answer (BUG-415): read-only at once.
MediaDeleteOffer mediaDeleteGuess(AppServices services, LibraryItem item) {
  if (mediaDeleteOf(services.library) == null) return MediaDeleteOffer.none;
  final never = services.managedSources.any(
    (s) =>
        _readOnlyTypes.contains(s.type) &&
        item.filePath.startsWith(
          s.address.endsWith('/') ? s.address : '${s.address}/',
        ),
  );
  return never ? MediaDeleteOffer.readOnly : MediaDeleteOffer.offered;
}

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
  final server = _serverOf(Services.read(context), items ?? [item]);
  final family = Services.read(context).serverFamily;
  // BUG-486: a scan took the title out of the library meanwhile. That is
  // what was asked for, not a failure.
  bool gone(Object e) =>
      ids.length == 1 &&
      e is MediaDeleteException &&
      e.error == MediaDeleteError.gone;
  bool forgotten() {
    family?.deleted(items ?? [item]);
    messenger?.showSnackBar(SnackBar(content: Text(l.libraryDeleteForgotten)));
    return true;
  }

  List<DeleteEntry> plan;
  try {
    final p = await _asOwner(context, server, () => delete.deletePlan(ids));
    if (p == null) return false;
    plan = p;
  } catch (e) {
    debugPrint('Delete plan of $ids not read: $e');
    if (gone(e)) return forgotten();
    messenger?.showSnackBar(_errorBar(l, e));
    return false;
  }
  // A plan over several sources (an album split between a laptop and a
  // NAS) names the source of each line.
  final sourceIds = {for (final e in plan) e.sourceId};
  var sourceNames = const <int, String>{};
  if (sourceIds.length > 1) {
    try {
      sourceNames = {
        for (final s in await library.sources())
          ?int.tryParse(s.id): l.placeName(s.name),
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
      final done = await _asOwner(
        context,
        server,
        () => delete.deleteMedia(ids, permanent: permanent),
      );
      if (done == null) return false;
      family?.deleted(items ?? [item]);
      break;
    } catch (e) {
      debugPrint('Delete of $ids failed: $e');
      if (gone(e)) return forgotten();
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
      messenger?.showSnackBar(_errorBar(l, e));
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

/// The user's own server [items] are on; null when they are elsewhere.
ManagedSource? _serverOf(AppServices services, List<LibraryItem> items) {
  for (final s in services.managedSources) {
    if (s.type != SourceType.kinolune) continue;
    final root = s.address.endsWith('/') ? s.address : '${s.address}/';
    if (items.any((i) => i.filePath.startsWith(root))) return s;
  }
  return null;
}

/// [call], and when [server] lets only its owner do it, once more after the
/// owner signed in; the core then goes through that session. Null when the
/// person closed the sign-in.
Future<T?> _asOwner<T>(
  BuildContext context,
  ManagedSource? server,
  Future<T> Function() call,
) async {
  try {
    return await call();
  } on MediaDeleteException catch (e) {
    if (server == null ||
        e.error != MediaDeleteError.denied ||
        !context.mounted) {
      rethrow;
    }
    // A session kept from before did not help: it ended, or it goes to the
    // home address and we are away. Its sign-out may wait for that address
    // in vain, so nobody waits for it.
    unawaited(
      Services.read(context).serverSessions
          .forget(serverSessionAddress(server.address))
          .catchError(
            (Object e) => debugPrint('Old session of the server not ended: $e'),
          ),
    );
    final session = await ownerSession(
      context,
      server,
      lead: context.l10n.libraryDeleteOwnerPassword,
    );
    if (session == null) return null;
    try {
      return await call();
    } on MediaDeleteException catch (e) {
      if (e.error != MediaDeleteError.denied) rethrow;
      throw const _NotOwner();
    }
  }
}

/// Signed in, but not as the owner.
class _NotOwner implements Exception {
  const _NotOwner();
}

/// What has to be changed at the server takes longer to read.
SnackBar _errorBar(AppLocalizations l, Object e) {
  final atServer =
      e is MediaDeleteException &&
      (e.error == MediaDeleteError.off ||
          e.error == MediaDeleteError.signedOut ||
          e.folder != null);
  return SnackBar(
    content: Text(_errorText(l, e)),
    duration: Duration(seconds: atServer ? 10 : 4),
  );
}

String _errorText(AppLocalizations l, Object e) => switch (e) {
  _NotOwner() => l.libraryDeleteOwnerOnly,
  MediaDeleteException(error: MediaDeleteError.outdated) =>
    l.libraryDeleteOutdated,
  MediaDeleteException(error: MediaDeleteError.off) => l.libraryDeleteOff,
  MediaDeleteException(error: MediaDeleteError.signedOut) =>
    l.sourcesErrorSignedOut,
  MediaDeleteException(:final folder?) => l.libraryDeleteReadOnlyFolder(folder),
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
    return KWindow(
      key: mediaDeleteInUseKey,
      title: l.libraryDeleteInUseTitle,
      message: l.libraryDeleteInUse,
      maxWidth: 480,
      actions: [
        KButton(
          label: l.commonCancel,
          onPressed: () => Navigator.pop(context, false),
        ),
        KButton(
          key: mediaDeleteRetryKey,
          primary: true,
          autofocus: true,
          icon: Icons.refresh_rounded,
          label: l.errorFixRetry,
          onPressed: () => Navigator.pop(context, true),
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
    final quiet = rowDetailStyle(context);
    // What goes away for good is red, on a TV and on a phone alike; the way
    // out comes first, and the remote starts there.
    return KWindow(
      key: mediaDeleteDialogKey,
      title: l.libraryDeleteTitle(title),
      message: plan.isEmpty ? l.libraryDeleteNothing : l.libraryDeleteTrashNote,
      maxWidth: 560,
      actions: [
        KButton(
          key: mediaDeleteCancelKey,
          autofocus: tv,
          label: l.commonCancel,
          onPressed: () => Navigator.pop(context),
        ),
        // BUG-135: another device deleted the files before us. Nothing goes
        // to the trash; the delete only makes the library forget them.
        if (plan.isEmpty)
          KButton(
            key: mediaDeleteForgetKey,
            label: l.libraryDeleteForget,
            onPressed: () => Navigator.pop(context, false),
          )
        else ...[
          KButton(
            key: mediaDeletePermanentKey,
            destructive: true,
            label: l.libraryDeletePermanent,
            onPressed: () => Navigator.pop(context, true),
          ),
          KButton(
            key: mediaDeleteTrashKey,
            icon: Icons.delete_outline_rounded,
            label: l.libraryDeleteToTrash,
            onPressed: () => Navigator.pop(context, false),
          ),
        ],
      ],
      child: plan.isEmpty
          ? null
          : Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: KColors.overlay(.06),
                borderRadius: BorderRadius.circular(
                  KDensity.of(context).controlRadius,
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (i, (reason, label, entries))
                      in groups.where((g) => g.$3.isNotEmpty).indexed) ...[
                    if (i > 0) const SizedBox(height: 12),
                    Text(
                      '$label · ${entries.length}',
                      key: ValueKey('media-delete-group-${reason.name}'),
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 2),
                    for (final e in entries.take(_shownPerGroup))
                      Text(
                        _line(e),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: quiet,
                      ),
                    if (entries.length > _shownPerGroup)
                      Text(
                        l.libraryDeleteMore(entries.length - _shownPerGroup),
                        style: quiet,
                      ),
                  ],
                  if (size > 0) ...[
                    const SizedBox(height: 12),
                    Text(
                      l.libraryDeleteSize(
                        fileSize(l, Localizations.localeOf(context), size),
                      ),
                      key: mediaDeleteSizeKey,
                      style: theme.textTheme.titleSmall,
                    ),
                  ],
                ],
              ),
            ),
    );
  }
}

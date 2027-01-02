// SPDX-License-Identifier: MPL-2.0

// «Удалить» on a movie, an episode, a show or a track (LIB-029): the
// media files, their satellites (subtitles, `.nfo`, posters, `.part`,
// trickplay) and the folders they leave empty go to the trash of their
// source (30 days) or, on request, for good. The library forgets the
// items. A source that cannot be written fails with
// [MediaDeleteError.readOnly] before anything goes.

import 'package:pa_core/pa_core.dart' show LibraryError;

import 'library.dart';
import 'models.dart';
import 'rust_library.dart';

/// Why an entry is in a delete plan.
enum DeleteReason {
  /// The media file itself.
  media,

  /// A file that belongs to it: subtitles, `.nfo`, a poster, trickplay.
  satellite,

  /// A folder left empty (or holding only satellites).
  folder,
}

/// A file or folder that «Удалить» takes.
class DeleteEntry {
  const DeleteEntry({
    required this.sourceId,
    required this.relPath,
    required this.reason,
    this.isFolder = false,
    this.sizeBytes = 0,
  });

  final int sourceId;

  /// Relative to the source root.
  final String relPath;
  final bool isFolder;
  final DeleteReason reason;

  /// Bytes it frees: a file's size, everything a folder holds; 0 unknown.
  final int sizeBytes;

  /// The last part of [relPath].
  String get name {
    final parts = relPath.split('/').where((s) => s.isNotEmpty);
    return parts.isEmpty ? relPath : parts.last;
  }

  @override
  bool operator ==(Object other) =>
      other is DeleteEntry &&
      other.sourceId == sourceId &&
      other.relPath == relPath &&
      other.isFolder == isFolder &&
      other.reason == reason;

  @override
  int get hashCode => Object.hash(sourceId, relPath, isFolder, reason);

  @override
  String toString() => 'DeleteEntry(${reason.name} $sourceId:$relPath)';
}

/// What a delete did.
class DeleteReport {
  const DeleteReport({required this.entries, required this.removed});

  /// Files and folders deleted or moved to the trash.
  final int entries;

  /// Media items the library dropped.
  final int removed;
}

/// Why a delete failed.
enum MediaDeleteError {
  /// A source of the items cannot be written: nothing was deleted.
  readOnly,

  /// The owner of the server switched deleting off there (BUG-904).
  off,

  /// The session of the server ended: sign in to the source again (BUG-904).
  signedOut,

  /// The source cannot be reached now.
  unavailable,

  /// The source refused the sign-in or the access (a wrong or expired
  /// password, no rights): not the same as a read-only source.
  denied,

  /// The file stays open somewhere (another program on the server, another
  /// device), so the server refuses to delete it now (BUG-204).
  inUse,

  /// The source is too old to delete: it has to be updated (SRV-030).
  outdated,

  /// The library does not have it any more: a scan or another device was
  /// first.
  gone,
  other,
}

class MediaDeleteException implements Exception {
  const MediaDeleteException(this.error, [this.message = '']);

  final MediaDeleteError error;
  final String message;

  /// From the core's error code.
  factory MediaDeleteException.fromCode(String code, [String message = '']) =>
      MediaDeleteException(switch (code) {
        'read_only' => MediaDeleteError.readOnly,
        'delete_off' => MediaDeleteError.off,
        'signed_out' => MediaDeleteError.signedOut,
        'denied' => MediaDeleteError.denied,
        'file_in_use' => MediaDeleteError.inUse,
        'outdated' => MediaDeleteError.outdated,
        'not_found' => MediaDeleteError.gone,
        'unavailable' || 'unreachable' => MediaDeleteError.unavailable,
        _ => MediaDeleteError.other,
      }, message);

  /// What stands before the folder in the message of `read_only`
  /// (`read_only_message` in `pa-frb/src/api/files.rs`).
  static const _folderMark = 'read_only: folder=';

  /// The folder the server has no right to write to (BUG-904); null when it
  /// named none.
  String? get folder {
    if (error != MediaDeleteError.readOnly) return null;
    if (!message.startsWith(_folderMark)) return null;
    final path = message.substring(_folderMark.length);
    return path.isEmpty ? null : path;
  }

  @override
  String toString() => 'MediaDeleteException(${error.name}: $message)';
}

/// A library that can delete media with its files.
abstract interface class LibraryMediaDelete {
  /// Whether «Удалить» is offered for [item]: false when its source is
  /// read only. When writability is not known, true (a delete then fails
  /// with [MediaDeleteError.readOnly]).
  Future<bool> canDelete(LibraryItem item);

  /// What deleting [itemIds] takes; reads the sources, writes nothing.
  Future<List<DeleteEntry>> deletePlan(List<String> itemIds);

  /// Deletes what [deletePlan] shows: to the trash of each source, or for
  /// good with [permanent]. Throws [MediaDeleteException].
  Future<DeleteReport> deleteMedia(
    List<String> itemIds, {
    required bool permanent,
  });
}

/// The media delete of [library]: its own, the core's for [RustLibrary],
/// else null (the menu entry is then not shown).
LibraryMediaDelete? mediaDeleteOf(Library library) => switch (library) {
  final LibraryMediaDelete d => d,
  final RustLibrary r => _RustMediaDelete(r),
  _ => null,
};

class _RustMediaDelete implements LibraryMediaDelete {
  const _RustMediaDelete(this._library);

  final RustLibrary _library;

  /// How long [canDelete] waits for the write probe of a source before it
  /// offers the entry anyway (a delete of a read-only source still fails
  /// with [MediaDeleteError.readOnly] before anything goes).
  static const probeWait = Duration(milliseconds: 700);

  /// The write probe of each source, per library, for the session: the
  /// probe connects to the source and makes a folder on it, so a menu or
  /// a detail page must not repeat it (a sleeping NAS would wake up).
  static final _writable = Expando<Map<int, Future<bool>>>();

  static DeleteReason _reason(String r) => switch (r) {
    'satellite' => DeleteReason.satellite,
    'folder' => DeleteReason.folder,
    _ => DeleteReason.media,
  };

  @override
  Future<bool> canDelete(LibraryItem item) async {
    try {
      // Without a server that only shows a file another source deletes
      // (LIB-034).
      final sources = await _library.core.libraryDeleteSources(itemId: item.id);
      final writable = await Future.wait([
        for (final id in sources) _canWrite(id.toInt()),
      ]);
      return writable.every((w) => w);
    } catch (_) {
      // Not known now (the source is offline): offer it, the delete says.
      return true;
    }
  }

  Future<bool> _canWrite(int id) {
    final cache = _writable[_library] ??= {};
    final probe = cache[id] ??= _library.core.filesWritable(sourceId: id);
    // A probe that failed (the source is offline) is asked again later.
    probe.then<void>(
      (_) {},
      onError: (Object _) {
        if (identical(cache[id], probe)) cache.remove(id);
      },
    );
    return probe.timeout(probeWait, onTimeout: () => true);
  }

  @override
  Future<List<DeleteEntry>> deletePlan(List<String> itemIds) async {
    try {
      return [
        for (final e in await _library.core.libraryDeletePlan(itemIds: itemIds))
          DeleteEntry(
            sourceId: e.sourceId,
            relPath: e.relPath,
            isFolder: e.isFolder,
            reason: _reason(e.reason),
            sizeBytes: e.sizeBytes.toInt(),
          ),
      ];
    } on LibraryError catch (e) {
      throw MediaDeleteException.fromCode(e.code, e.message);
    }
  }

  @override
  Future<DeleteReport> deleteMedia(
    List<String> itemIds, {
    required bool permanent,
  }) async {
    try {
      final r = await _library.core.libraryDelete(
        itemIds: itemIds,
        permanent: permanent,
      );
      _library.notifyExternalChange();
      return DeleteReport(entries: r.entries, removed: r.removed);
    } on LibraryError catch (e) {
      throw MediaDeleteException.fromCode(e.code, e.message);
    }
  }
}

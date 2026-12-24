// SPDX-License-Identifier: MPL-2.0
//
// SYNC-022, SYNC-025: what the open event stream of the account backend says:
// how often the other devices wrote to the cloud, and which files.
import 'dart:convert';

/// One file another device wrote, as it is now.
typedef SyncChangedFile = ({String path, int size, int updatedMs});

/// The files the other devices wrote after the number [since]. Deleted files
/// are never in it.
class SyncChanged {
  const SyncChanged({required this.since, required this.files});

  final int since;
  final List<SyncChangedFile> files;

  /// This and what was written after it, each file as [next] knows it.
  SyncChanged followedBy(SyncChanged next) => SyncChanged(
    since: since,
    files: {
      for (final f in [...files, ...next.files]) f.path: f,
    }.values.toList(),
  );

  /// Null for anything that is not what the backend sends: the event then
  /// counts as one without names.
  static SyncChanged? parse(String json) {
    try {
      final o = jsonDecode(json) as Map<String, Object?>;
      final changed = SyncChanged(
        since: o['since']! as int,
        files: [
          for (final f in o['files']! as List<Object?>)
            if (f! as Map<String, Object?> case final f)
              (
                path: f['path']! as String,
                size: f['size']! as int,
                updatedMs: f['updated_ms']! as int,
              ),
        ],
      );
      final sane =
          changed.since >= 0 && changed.files.every((f) => f.size >= 0);
      return sane ? changed : null;
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }
}

/// One event: the number of the others' writes and, when the server is
/// certain of them, the files written since the number before.
class SyncSignal {
  const SyncSignal(this.writes, [this.changed]);

  final int writes;
  final SyncChanged? changed;
}

/// Reads the lines of the stream; one per connection.
class SyncEventLines {
  static const _data = 'data: ';
  static const _changed = 'changed: ';

  SyncChanged? _next;

  /// The event [line] completes, null for every other line.
  SyncSignal? take(String line) {
    if (line.startsWith(_changed)) {
      _next = SyncChanged.parse(line.substring(_changed.length));
      return null;
    }
    // An empty line ends an event: what it named is not the next one's.
    if (line.isEmpty) _next = null;
    if (!line.startsWith(_data)) return null;
    final n = int.tryParse(line.substring(_data.length));
    final changed = _next;
    _next = null;
    return n == null ? null : SyncSignal(n, changed);
  }
}

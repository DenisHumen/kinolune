// SPDX-License-Identifier: MPL-2.0
//
// SYNC-022, SYNC-025, SUB-039: what the open event stream of the account
// backend says: how often the other devices wrote to the cloud and which files,
// which of them listen, and the frames of the remote.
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

/// What the backend says on the event stream.
sealed class CloudEvent {
  const CloudEvent();
}

/// The family ids of the other devices that listen now (SUB-039).
final class CloudHere extends CloudEvent {
  const CloudHere(this.devices);
  final List<String> devices;
}

/// A sealed frame of the remote for this device, its JSON (SUB-039).
final class CloudRemoteFrame extends CloudEvent {
  const CloudRemoteFrame(this.json);
  final String json;
}

/// A frame of a new device that asks to be let in, or of the family it asks
/// (SUB-043), its JSON.
final class CloudJoinFrame extends CloudEvent {
  const CloudJoinFrame(this.json);
  final String json;
}

/// One event without a name: the number of the others' writes and, when the server is
/// certain of them, the files written since the number before.
final class SyncSignal extends CloudEvent {
  const SyncSignal(this.writes, [this.changed]);

  final int writes;
  final SyncChanged? changed;
}

/// Reads the lines of the stream; one per connection.
class SyncEventLines {
  static const _data = 'data: ';
  static const _changed = 'changed: ';
  static const _event = 'event: ';

  String _name = '';

  SyncChanged? _next;

  /// The event [line] completes, null for every other line.
  CloudEvent? take(String line) {
    if (line.startsWith(_changed)) {
      _next = SyncChanged.parse(line.substring(_changed.length));
      return null;
    }
    // An empty line ends an event: what it named is not the next one's.
    if (line.isEmpty) {
      _next = null;
      _name = '';
    }
    if (line.startsWith(_event)) _name = line.substring(_event.length);
    if (!line.startsWith(_data)) return null;
    final data = line.substring(_data.length);
    if (_name.isNotEmpty) return _named(_name, data);
    final n = int.tryParse(data);
    final changed = _next;
    _next = null;
    return n == null ? null : SyncSignal(n, changed);
  }

  /// Null: an event of a newer backend, or a broken one.
  static CloudEvent? _named(String name, String data) {
    switch (name) {
      case 'here':
        try {
          return CloudHere(List<String>.from(jsonDecode(data) as List));
        } on FormatException {
          return null;
        } on TypeError {
          return null;
        }
      case 'remote':
        return CloudRemoteFrame(data);
      case 'join':
        return CloudJoinFrame(data);
      default:
        return null;
    }
  }
}

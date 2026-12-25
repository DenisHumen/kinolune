// SPDX-License-Identifier: MPL-2.0

import 'dart:async';
import 'dart:io';

import 'package:audio_metadata_reader/audio_metadata_reader.dart' as amr;
import 'package:path/path.dart' as p;

import 'parser/filename_parser.dart' show genericFolderNames;

/// Track information from tags, falling back to the path.
class TrackInfo {
  final String title;
  final String? artist;
  final String? album;
  final int? trackNumber;
  final int? year;
  final int? durationMs;
  const TrackInfo({
    required this.title,
    this.artist,
    this.album,
    this.trackNumber,
    this.year,
    this.durationMs,
  });

  @override
  String toString() => 'TrackInfo($artist / $album / $trackNumber $title)';
}

/// Reads tags (ID3, Vorbis comments, MP4 atoms) with the pure-Dart
/// `audio_metadata_reader` (MIT). Returns null if the file cannot be parsed.
TrackInfo? readTags(String path) {
  try {
    final m = amr.readMetadata(File(path), getImage: false);
    final title = m.title?.trim();
    if (title == null || title.isEmpty) {
      if ((m.artist ?? '').isEmpty && (m.album ?? '').isEmpty) {
        return m.duration == null
            ? null
            : TrackInfo(title: '', durationMs: m.duration!.inMilliseconds);
      }
    }
    final artist = _clean(m.artist) ?? _clean(m.albumArtist);
    return TrackInfo(
      title: title ?? '',
      artist: artist,
      album: _clean(m.album),
      trackNumber: m.trackNumber,
      year: m.year?.year,
      durationMs: m.duration?.inMilliseconds,
    );
  } catch (_) {
    return null;
  }
}

String? _clean(String? s) {
  final t = s?.replaceAll('\u0000', '').trim();
  return (t == null || t.isEmpty) ? null : t;
}

final RegExp _trackPrefix = RegExp(
  r'^(?:(\d{1,2})[-.])?(\d{1,3})[\s._-]+(?:-\s*)?',
);

/// Track info from the path: `Artist/Album/NN - Title.ext`,
/// `Artist - Album/NN. Title.ext`, `Artist - Title.ext`.
TrackInfo trackInfoFromPath(String path, {String? root}) {
  var base = p.basenameWithoutExtension(path).replaceAll('_', ' ').trim();
  int? number;
  final m = _trackPrefix.firstMatch(base);
  if (m != null && base.length > m.end) {
    number = int.parse(m.group(2)!);
    base = base.substring(m.end).trim();
  }
  String? artist;
  String? title = base;
  final dash = base.indexOf(' - ');
  if (dash > 0) {
    artist = base.substring(0, dash).trim();
    title = base.substring(dash + 3).trim();
  }

  String? album;
  final dir = p.dirname(path);
  bool usable(String d) {
    if (root != null && (p.equals(d, root) || !p.isWithin(root, d))) {
      return false;
    }
    final n = p.basename(d).toLowerCase();
    return n.isNotEmpty &&
        !genericFolderNames.contains(n) &&
        !RegExp(r'^(cd|disc|disk)\s*\d+$').hasMatch(n);
  }

  var albumDir = dir;
  if (RegExp(
    r'^(cd|disc|disk)\s*\d+$',
    caseSensitive: false,
  ).hasMatch(p.basename(dir))) {
    albumDir = p.dirname(dir);
  }
  if (usable(albumDir)) {
    var a = p.basename(albumDir);
    // "Artist - Album (Year)" folder.
    a = a.replaceAll(RegExp(r'\s*[\[(](19|20)\d\d[\])]\s*'), ' ').trim();
    a = a.replaceAll(RegExp(r'^(19|20)\d\d\s*[-.]\s*'), '').trim();
    final d = a.indexOf(' - ');
    if (d > 0) {
      artist ??= a.substring(0, d).trim();
      album = a.substring(d + 3).trim();
    } else {
      album = a;
      final artistDir = p.dirname(albumDir);
      if (artist == null && usable(artistDir)) artist = p.basename(artistDir);
    }
  }
  return TrackInfo(
    title: title,
    artist: artist,
    album: album,
    trackNumber: number,
  );
}

/// Merges tag info with the path fallback.
TrackInfo trackInfo(String path, {String? root}) {
  final fromPath = trackInfoFromPath(path, root: root);
  final tags = readTags(path);
  if (tags == null) return fromPath;
  return TrackInfo(
    title: tags.title.isNotEmpty ? tags.title : fromPath.title,
    artist: tags.artist ?? fromPath.artist,
    album: tags.album ?? fromPath.album,
    trackNumber: tags.trackNumber ?? fromPath.trackNumber,
    year: tags.year,
    durationMs: tags.durationMs,
  );
}

const _coverNames = ['cover', 'folder', 'front', 'album', 'albumart', 'poster'];

/// Looks for a local cover / poster image next to [mediaPath].
/// For videos also `<name>-poster.jpg` / `<name>.jpg`.
/// Generic names (`poster.jpg`, `folder.jpg`) are only used for videos when
/// [allowGeneric] is true (the folder holds a single movie).
///
/// Lists the folder on every call and waits for it: for scans. A list on the
/// screen uses [LocalImageIndex].
String? findLocalImage(
  String mediaPath, {
  bool video = false,
  bool allowGeneric = true,
}) => _pickImage(
  _imagesIn(p.dirname(mediaPath)),
  mediaPath,
  video: video,
  allowGeneric: allowGeneric,
);

/// [findLocalImage] for lists on the screen: a folder is read in the
/// background, once (QA-006: a flat folder of N movies was listed N times),
/// and never while a picture is asked for (UI-076: a folder of a mapped
/// network drive may take a second).
class LocalImageIndex {
  /// [list] reads one folder, null if it cannot be read; [mounts] says where
  /// other drives are in the tree of a POSIX system.
  LocalImageIndex({
    Future<Map<String, String>?> Function(String dir)? list,
    List<String> Function() mounts = _systemMounts,
  }) : _list = list ?? _listImages,
       _readMounts = mounts;

  final Future<Map<String, String>?> Function(String dir) _list;
  final List<String> Function() _readMounts;

  /// The longest first; read again after [clear].
  List<String>? _mounts;

  /// Folders of one drive read at the same time. Counted for each drive:
  /// a network drive that does not answer keeps the others going.
  static const atOnce = 6;

  final _folders = <String, ({Map<String, String> images, int age})>{};

  /// By drive: asked for and not read yet. The last one asked for is read
  /// first: it is what the user scrolled to.
  final _queues = <String, Set<String>>{};
  final _busy = <String, int>{};
  final _reading = <String, Completer<void>>{};

  /// Asked for again while they were being read.
  final _again = <String>{};
  final _waiting = <String, Completer<void>>{};
  final _found = StreamController<String>.broadcast(sync: true);
  int _age = 0;
  bool _closed = false;

  /// A folder whose pictures turned out to be others than [find] said.
  Stream<String> get found => _found.stream;

  /// The picture as far as it is known now. An unknown folder, or one from
  /// before [clear], is read in the background, see [found].
  String? find(
    String mediaPath, {
    bool video = false,
    bool allowGeneric = true,
  }) {
    final dir = p.dirname(mediaPath);
    final known = _folders[dir];
    if (known == null || known.age != _age) _ask(dir);
    return known == null
        ? null
        : _pickImage(
            known.images,
            mediaPath,
            video: video,
            allowGeneric: allowGeneric,
          );
  }

  /// [find] once the folder has been read.
  Future<String?> findSoon(
    String mediaPath, {
    bool video = false,
    bool allowGeneric = true,
  }) async {
    final dir = p.dirname(mediaPath);
    // Twice: files may change during the first reading.
    for (var i = 0; i < 2 && _folders[dir]?.age != _age; i++) {
      _ask(dir);
      final reading = _reading[dir] ?? _waiting[dir];
      await reading?.future;
    }
    return find(mediaPath, video: video, allowGeneric: allowGeneric);
  }

  /// Files may have changed: every folder is read again when it is asked for
  /// the next time. Until then the old pictures stay on the screen.
  void clear() {
    _age++;
    _mounts = null;
  }

  void close() {
    _closed = true;
    _queues.clear();
    for (final c in _waiting.values) {
      c.complete();
    }
    _waiting.clear();
    unawaited(_found.close());
  }

  void _ask(String dir) {
    if (_closed) return;
    if (_reading.containsKey(dir)) {
      _again.add(dir);
      return;
    }
    final drive = _driveOf(dir);
    (_queues[drive] ??= {})
      ..remove(dir)
      ..add(dir);
    _waiting[dir] ??= Completer<void>();
    _next(drive);
  }

  /// The drive or the share on Windows, the mount point elsewhere.
  String _driveOf(String dir) {
    final root = p.rootPrefix(dir);
    if (root != '/') return root;
    final volume = _volume.stringMatch(dir);
    if (volume != null) return volume;
    final mounts = _mounts ??= [..._readMounts()]
      ..sort((a, b) => b.length - a.length);
    return mounts.firstWhere(
      (m) => dir == m || dir.startsWith('$m/'),
      orElse: () => root,
    );
  }

  /// Where a Mac puts every other drive.
  static final _volume = RegExp('^/Volumes/[^/]+');

  void _next(String drive) {
    final queue = _queues[drive];
    while (queue != null && queue.isNotEmpty && (_busy[drive] ?? 0) < atOnce) {
      final dir = queue.last;
      queue.remove(dir);
      final waiting = _waiting.remove(dir);
      // Read already from the queue of a drive found since.
      if (waiting == null) continue;
      _reading[dir] = waiting;
      _busy[drive] = (_busy[drive] ?? 0) + 1;
      unawaited(_read(dir, drive, _age));
    }
  }

  Future<void> _read(String dir, String drive, int age) async {
    Map<String, String>? images;
    try {
      images = await _list(dir);
    } catch (_) {
      // As a folder that cannot be read.
    }
    final before = _folders[dir]?.images ?? const <String, String>{};
    // A drive that went away takes no picture off the screen.
    final now = images ?? before;
    _folders[dir] = (images: now, age: age);
    _reading.remove(dir)!.complete();
    _busy[drive] = _busy[drive]! - 1;
    final again = _again.remove(dir);
    if (_closed) return;
    if (!_same(before, now)) _found.add(dir);
    // Files changed during the reading, and the card has asked since: it
    // would not ask once more.
    if (again && age != _age) _ask(dir);
    _next(drive);
  }

  static bool _same(Map<String, String> a, Map<String, String> b) =>
      a.length == b.length && a.entries.every((e) => b[e.key] == e.value);
}

/// The mount points of Linux and Android; the file is made by the kernel, no
/// drive is asked. Empty elsewhere and when it cannot be read.
List<String> _systemMounts() {
  if (!Platform.isLinux && !Platform.isAndroid) return [];
  try {
    return mountPointsIn(File('/proc/self/mounts').readAsStringSync());
  } on FileSystemException {
    return [];
  }
}

/// The mount points in [table] (`/proc/self/mounts`), without the root.
List<String> mountPointsIn(String table) => [
  for (final line in table.split('\n'))
    if (line.split(' ') case [_, final point, ...] when point != '/')
      // Spaces and the like are written as `\040`.
      point.replaceAllMapped(
        RegExp(r'\\([0-7]{3})'),
        (m) => String.fromCharCode(int.parse(m[1]!, radix: 8)),
      ),
];

/// [_imagesIn] without holding the isolate: the system is asked on a thread
/// of the runtime. Null: the folder cannot be read.
Future<Map<String, String>?> _listImages(String dir) async {
  final byName = <String, String>{};
  try {
    await for (final e in Directory(dir).list()) {
      _addImage(byName, e);
    }
  } on FileSystemException {
    return null;
  }
  return byName;
}

/// Image files of folder [dir] by lower-case name without extension.
Map<String, String> _imagesIn(String dir) {
  List<FileSystemEntity> entries;
  try {
    entries = Directory(dir).listSync(followLinks: true);
  } on FileSystemException {
    return const {};
  }
  final byName = <String, String>{};
  for (final e in entries) {
    _addImage(byName, e);
  }
  return byName;
}

void _addImage(Map<String, String> byName, FileSystemEntity e) {
  if (e is! File) return;
  final ext = p.extension(e.path).toLowerCase();
  if (ext != '.jpg' && ext != '.jpeg' && ext != '.png' && ext != '.webp') {
    return;
  }
  byName[p.basenameWithoutExtension(e.path).toLowerCase()] = e.path;
}

String? _pickImage(
  Map<String, String> byName,
  String mediaPath, {
  required bool video,
  required bool allowGeneric,
}) {
  if (byName.isEmpty) return null;
  final stem = p.basenameWithoutExtension(mediaPath).toLowerCase();
  final candidates = video
      ? [
          '$stem-poster',
          stem,
          if (allowGeneric) ...['poster', 'folder', 'cover'],
        ]
      : _coverNames;
  for (final c in candidates) {
    final f = byName[c];
    if (f != null) return Uri.file(f).toString();
  }
  return null;
}

// SPDX-License-Identifier: MPL-2.0
//
// UI-035 (ADR-0099, ADR-0104): files «как в Nextcloud» — the state behind
// the file view.
//
// * The upload queue: files from the phone (gallery, files, «Поделиться →
//   Kinolune») go up one after another with progress. The queue is saved,
//   so after the app restarts it goes on; the core resumes a broken file
//   from its `.part`.
// * After every write only the touched folders are re-listed
//   ([SourceFiles.refresh]); uploads into «Личное» land in a folder of the
//   personal library, so they show up there unrecognized.
// * «Личное хранилище» ([PersonalStorage]): the first writable source, else
//   a folder of the app on this device; Settings can pin another one.
// * The trash of every writable source is purged of items older than
//   30 days on start, at most once a day per source.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:pa_library/pa_library.dart'
    show
        FileOutcome,
        FilesError,
        FilesException,
        NameConflict,
        PersonalLibrary,
        PersonalLocked,
        PersonalMedia,
        SourceFiles;

import '../services/preferences.dart';
import '../sources/source_manager.dart';

/// Preference keys of the file view (kept here, not in the shared list).
abstract final class FilesPrefs {
  /// «Личное хранилище»: `auto`, `device` or `source:<id>`.
  static const storage = 'files_personal_storage';

  /// The id of the app's own folder on this device, once created.
  static const deviceSource = 'files_device_source';

  /// Unfinished uploads (JSON list).
  static const queue = 'files_upload_queue';

  /// Last trash purge per source (JSON map id → Unix ms).
  static const purged = 'files_trash_purged';

  /// LIB-027: the source files added to the library go to (its id), once
  /// the user picked one of several.
  static const librarySource = 'files_library_source';
}

/// Source kinds whose protocol can write (NET-023).
const writableTypes = {
  SourceType.local,
  SourceType.smb,
  SourceType.webdav,
  // NET-025: uploads in pieces that resume.
  SourceType.nextcloud,
  SourceType.sftp,
  SourceType.ftp,
};

/// Where uploads to «Личное» go: a folder of a source.
class StoragePlace {
  const StoragePlace(this.sourceId, this.base, {this.onDevice = false});

  final int sourceId;

  /// Folder under which each personal library gets its own, `''` = root.
  final String base;

  /// The app's own folder on this device (no writable source found).
  final bool onDevice;

  @override
  bool operator ==(Object other) =>
      other is StoragePlace &&
      other.sourceId == sourceId &&
      other.base == base &&
      other.onDevice == onDevice;

  @override
  int get hashCode => Object.hash(sourceId, base, onDevice);
}

/// The «Личное хранилище» setting.
sealed class StorageChoice {
  const StorageChoice();

  static StorageChoice parse(String? s) => switch (s) {
    'device' => const DeviceStorage(),
    final v? when v.startsWith('source:') => switch (int.tryParse(
      v.substring(7),
    )) {
      final id? => SourceStorage(id),
      null => const AutoStorage(),
    },
    _ => const AutoStorage(),
  };

  String get value;
}

/// Chosen by itself (the default).
class AutoStorage extends StorageChoice {
  const AutoStorage();
  @override
  String get value => 'auto';
  @override
  bool operator ==(Object other) => other is AutoStorage;
  @override
  int get hashCode => 0;
}

/// The app's folder on this device.
class DeviceStorage extends StorageChoice {
  const DeviceStorage();
  @override
  String get value => 'device';
  @override
  bool operator ==(Object other) => other is DeviceStorage;
  @override
  int get hashCode => 1;
}

/// A source the user picked.
class SourceStorage extends StorageChoice {
  const SourceStorage(this.sourceId);
  final int sourceId;
  @override
  String get value => 'source:$sourceId';
  @override
  bool operator ==(Object other) =>
      other is SourceStorage && other.sourceId == sourceId;
  @override
  int get hashCode => sourceId;
}

/// Folder of the uploads in a writable source.
const storageBase = 'Kinolune';

/// State of an upload.
enum UploadState { waiting, running, failed, done }

/// One file to upload.
class UploadJob {
  UploadJob({
    required this.id,
    required this.localPath,
    required this.sourceId,
    required this.dir,
    required this.name,
    this.conflict = NameConflict.keepBoth,
    this.ownedCopy = false,
    this.size = 0,
    this.started = false,
    this.toLibrary = false,
    this.target,
  });

  final String id;
  final String localPath;
  final int sourceId;

  /// Folder in the source, `''` = root.
  final String dir;
  final String name;
  final NameConflict conflict;

  /// The name it gets in the source, chosen once before the first byte: a
  /// broken upload of «Film (2).mkv» goes on as «Film (2).mkv» (BUG-645).
  String? target;

  String get remoteName => target ?? name;

  /// [localPath] is a copy the app made (a share, a picked file on
  /// Android): deleted after the upload.
  final bool ownedCopy;
  int size;

  /// Bytes reached the source once (resume, not a new copy).
  bool started;

  /// LIB-027: a file added to the library (shown on «Загрузки», resumed
  /// by itself when the source comes back).
  final bool toLibrary;

  /// Automatic retries after the source could not be reached.
  int attempts = 0;

  /// When the next automatic retry starts (null: none planned).
  DateTime? retryAt;

  UploadState state = UploadState.waiting;
  int done = 0;
  FilesError? error;
  String? resultPath;

  double? get fraction => size <= 0 ? null : (done / size).clamp(0.0, 1.0);

  Map<String, Object?> toJson() => {
    'id': id,
    'path': localPath,
    'source': sourceId,
    'dir': dir,
    'name': name,
    'conflict': conflict.name,
    'owned': ownedCopy,
    'size': size,
    'started': started,
    if (toLibrary) 'lib': true,
    if (target != null) 'target': target,
  };

  static UploadJob? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = j['id'], path = j['path'], source = j['source'];
    final dir = j['dir'], name = j['name'];
    if (id is! String ||
        path is! String ||
        source is! int ||
        dir is! String ||
        name is! String) {
      return null;
    }
    return UploadJob(
      id: id,
      localPath: path,
      sourceId: source,
      dir: dir,
      name: name,
      conflict: NameConflict.values.firstWhere(
        (c) => c.name == j['conflict'],
        orElse: () => NameConflict.keepBoth,
      ),
      ownedCopy: j['owned'] == true,
      size: j['size'] is int ? j['size'] as int : 0,
      started: j['started'] == true,
      toLibrary: j['lib'] == true,
      target: j['target'] is String ? j['target'] as String : null,
    );
  }
}

/// A file to upload, before its conflict is decided.
class UploadRequest {
  const UploadRequest(this.localPath, {this.fileName, this.ownedCopy = false});

  final String localPath;

  /// The name to upload under; the local file's name when null.
  final String? fileName;
  final bool ownedCopy;

  String get name =>
      fileName ??
      localPath.split(RegExp(r'[/\\]')).lastWhere((p) => p.isNotEmpty);
}

/// The file view's state: the upload queue, refresh after writes, the
/// personal storage and the trash purge.
class FilesController extends ChangeNotifier {
  FilesController({
    required this.files,
    required this.preferences,
    required this.sources,
    this.personal,
    this.createDeviceSource,
    DateTime Function()? clock,
    Future<int> Function(String path)? fileSize,
    Future<void> Function(String path)? deleteLocal,
    this.retryDelays = defaultRetryDelays,
  }) : clock = clock ?? DateTime.now,
       _fileSize = fileSize ?? _realSize,
       _deleteLocal = deleteLocal ?? _realDelete;

  final SourceFiles files;
  final Preferences preferences;
  final PersonalMedia? personal;

  /// The sources, freshest first ([AppServices.managedSources]).
  final List<ManagedSource> Function() sources;

  /// Creates the app's own folder on this device as a local source;
  /// returns its id. Null where it cannot (tests).
  final Future<int> Function()? createDeviceSource;
  final DateTime Function() clock;

  /// LIB-027: waits before the automatic retries of a library upload whose
  /// source could not be reached; after the last one it waits for
  /// «Повторить» (or the next start).
  final List<Duration> retryDelays;

  static const defaultRetryDelays = [
    Duration(seconds: 10),
    Duration(seconds: 30),
    Duration(minutes: 2),
    Duration(minutes: 5),
    Duration(minutes: 10),
  ];

  final _retryTimers = <String, Timer>{};
  final Future<int> Function(String path) _fileSize;
  final Future<void> Function(String path) _deleteLocal;

  // Synchronous on purpose: a stat and an unlink of a cache file, and no
  // real I/O future that a widget test's fake clock would never finish.
  static Future<int> _realSize(String path) async {
    try {
      return File(path).lengthSync();
    } catch (_) {
      return 0;
    }
  }

  static Future<void> _realDelete(String path) async {
    try {
      File(path).deleteSync();
    } catch (_) {}
  }

  final _changes = StreamController<void>.broadcast();

  /// LIB-028: every progress callback and state change of an upload, not
  /// throttled (the live card on other devices paces itself in the core).
  void Function(UploadJob job)? onJobChanged;

  /// LIB-028: an upload was cancelled and left the queue.
  void Function(UploadJob job)? onJobCancelled;

  /// A write landed and the library was refreshed: lists re-read.
  Stream<void> get changes => _changes.stream;

  final List<UploadJob> _jobs = [];

  /// The upload queue, finished ones included until cleared.
  List<UploadJob> get uploads => List.unmodifiable(_jobs);

  /// Uploads still to do.
  int get pendingUploads => _jobs
      .where(
        (j) => j.state == UploadState.waiting || j.state == UploadState.running,
      )
      .length;

  bool _running = false;
  var _seq = 0;
  final _writable = <int, bool>{};
  StoragePlace? _place;

  String _newId() =>
      'up-${clock().microsecondsSinceEpoch.toRadixString(36)}-${_seq++}';

  void _emit() {
    if (!_changes.isClosed) _changes.add(null);
  }

  // --- start -------------------------------------------------------------

  /// Resumes the saved queue and purges old trash; called once at start.
  Future<void> start() async {
    await _restore();
    unawaited(purgeTrashes());
  }

  Future<void> _restore() async {
    final raw = await preferences.read(FilesPrefs.queue);
    if (raw == null || raw.isEmpty) return;
    try {
      final list = jsonDecode(raw);
      if (list is! List) return;
      for (final j in list) {
        final job = UploadJob.fromJson(j);
        if (job != null && !_jobs.any((x) => x.id == job.id)) _jobs.add(job);
      }
    } catch (_) {
      return;
    }
    notifyListeners();
    _pump();
  }

  Future<void> _save() async {
    final open = [
      for (final j in _jobs)
        if (j.state != UploadState.done) j.toJson(),
    ];
    await preferences.write(
      FilesPrefs.queue,
      open.isEmpty ? null : jsonEncode(open),
    );
  }

  // --- uploads -----------------------------------------------------------

  /// Puts [requests] into folder [dir] of [sourceId] in the queue.
  Future<List<UploadJob>> enqueue(
    List<UploadRequest> requests, {
    required int sourceId,
    required String dir,
    NameConflict conflict = NameConflict.keepBoth,
    bool toLibrary = false,
  }) async {
    final added = <UploadJob>[];
    for (final r in requests) {
      final job = UploadJob(
        id: _newId(),
        localPath: r.localPath,
        sourceId: sourceId,
        dir: dir,
        name: r.name,
        conflict: conflict,
        ownedCopy: r.ownedCopy,
        size: await _fileSize(r.localPath),
        toLibrary: toLibrary,
      );
      _jobs.add(job);
      added.add(job);
    }
    await _save();
    notifyListeners();
    _pump();
    return added;
  }

  /// Deletes the app's own copies of [picked] that no upload took: nowhere
  /// to put them, «Пропустить», an error. Nobody would delete a film left in
  /// the cache (BUG-465).
  Future<void> dropUnused(List<UploadRequest> picked) async {
    final used = {for (final j in _jobs) j.localPath};
    for (final r in picked) {
      if (r.ownedCopy && !used.contains(r.localPath)) {
        await _deleteLocal(r.localPath);
      }
    }
  }

  /// Stops [job] and forgets it (its partial file on the source goes too).
  Future<void> cancelUpload(UploadJob job) async {
    _retryTimers.remove(job.id)?.cancel();
    files.cancel(job.id);
    _jobs.remove(job);
    // At once: a source that is away answers much later.
    notifyListeners();
    if (job.started) {
      try {
        final part = await _partOf(job.sourceId, job.dir, job.remoteName);
        if (part != null) await files.deletePermanently(job.sourceId, part);
      } catch (_) {}
    }
    if (job.ownedCopy) await _deleteLocal(job.localPath);
    await _save();
    onJobCancelled?.call(job);
    notifyListeners();
  }

  /// Tries a failed upload again (it resumes).
  void retry(UploadJob job) {
    if (job.state != UploadState.failed) return;
    _retryTimers.remove(job.id)?.cancel();
    job
      ..state = UploadState.waiting
      ..retryAt = null
      ..error = null;
    onJobChanged?.call(job);
    notifyListeners();
    _pump();
  }

  /// Drops the finished ones of [shown] from the list. With none of them left
  /// it drops those that failed, together with what they left behind
  /// (BUG-454).
  Future<void> clearFinished(List<UploadJob> shown) async {
    final done = [
      for (final j in shown)
        if (j.state == UploadState.done) j,
    ];
    if (done.isNotEmpty) {
      _jobs.removeWhere(done.contains);
      notifyListeners();
      return;
    }
    await Future.wait([
      for (final j in shown)
        if (j.state == UploadState.failed) cancelUpload(j),
    ]);
  }

  void _pump() {
    if (_running) return;
    final next = _jobs.where((j) => j.state == UploadState.waiting).firstOrNull;
    if (next == null) return;
    _running = true;
    unawaited(
      _upload(next).whenComplete(() {
        _running = false;
        _pump();
      }),
    );
  }

  Future<void> _upload(UploadJob job) async {
    job
      ..state = UploadState.running
      ..error = null;
    onJobChanged?.call(job);
    notifyListeners();
    try {
      // A restart right after the file was finished: it is there already.
      if (job.started && await _alreadyThere(job)) {
        job
          ..state = UploadState.done
          ..done = job.size
          ..resultPath = _join(job.dir, job.remoteName);
      } else {
        // Somebody may have removed the folder on the NAS (BUG-646).
        if (job.dir.isNotEmpty) {
          await files.ensureFolder(job.sourceId, job.dir);
        }
        if (!job.started && job.conflict == NameConflict.keepBoth) {
          job.target = await _freeName(job);
        }
        job.started = true;
        await _save();
        var last = DateTime.fromMillisecondsSinceEpoch(0);
        final out = await files.upload(
          taskId: job.id,
          localPath: job.localPath,
          sourceId: job.sourceId,
          dir: job.dir,
          name: job.remoteName,
          conflict: job.conflict,
          onProgress: (done, total) {
            job
              ..done = done
              ..size = total;
            onJobChanged?.call(job);
            final now = clock();
            if (now.difference(last).inMilliseconds >= 200 || done == total) {
              last = now;
              notifyListeners();
            }
          },
        );
        job
          ..state = UploadState.done
          ..done = job.size
          ..attempts = 0
          ..resultPath = out.relPath;
        await _refresh(job.sourceId, out);
      }
      if (job.ownedCopy) await _deleteLocal(job.localPath);
    } on FilesException catch (e) {
      if (!_jobs.contains(job)) return; // cancelled and removed
      _failed(job, e.error);
    } catch (e) {
      if (!_jobs.contains(job)) return;
      _failed(job, FilesError.other);
    }
    await _save();
    onJobChanged?.call(job);
    notifyListeners();
  }

  void _failed(UploadJob job, FilesError error) {
    job
      ..state = UploadState.failed
      ..error = error;
    if (!job.toLibrary) return;
    switch (error) {
      // LIB-027: the network dropped — try again by itself; the core
      // resumes from the `.part` that is already on the source.
      case FilesError.unavailable || FilesError.other:
        _scheduleRetry(job);
      // No space on the source: the rest of the batch for it would fail
      // the same way, so it stops too and waits for «Повторить».
      case FilesError.full:
        for (final j in _jobs) {
          if (j.toLibrary &&
              j.sourceId == job.sourceId &&
              j.state == UploadState.waiting) {
            j
              ..state = UploadState.failed
              ..error = FilesError.full;
          }
        }
      default:
        break;
    }
  }

  void _scheduleRetry(UploadJob job) {
    if (job.attempts >= retryDelays.length) {
      job.retryAt = null;
      return;
    }
    final wait = retryDelays[job.attempts++];
    job.retryAt = clock().add(wait);
    _retryTimers.remove(job.id)?.cancel();
    _retryTimers[job.id] = Timer(wait, () {
      _retryTimers.remove(job.id);
      if (!_jobs.contains(job) || job.state != UploadState.failed) return;
      job
        ..state = UploadState.waiting
        ..retryAt = null
        ..error = null;
      onJobChanged?.call(job);
      notifyListeners();
      _pump();
    });
  }

  /// Library uploads (LIB-027), for «Загрузки».
  List<UploadJob> get libraryUploads => [
    for (final j in _jobs)
      if (j.toLibrary) j,
  ];

  /// The library upload that goes on now, or the next that will by itself.
  UploadJob? get sending {
    UploadJob? next;
    for (final j in libraryUploads) {
      if (j.state == UploadState.running) return j;
      if (j.state == UploadState.waiting || j.retryAt != null) next ??= j;
    }
    return next;
  }

  /// The unfinished file of [name] in [dir], if there is one: `name.part`,
  /// or `.name.part.ext` in a folder of an Android phone (BUG-643).
  Future<String?> _partOf(int sourceId, String dir, String name) async {
    final dot = name.lastIndexOf('.');
    final typed = dot > 0
        ? '.${name.substring(0, dot)}.part${name.substring(dot)}'
        : '.$name.part';
    for (final part in ['$name.part', typed]) {
      final path = _join(dir, part);
      if (await files.stat(sourceId, path) != null) return path;
    }
    return null;
  }

  /// The name of [job] in its folder: its own, or «name (2).ext», … when
  /// that is taken by a file or by another unfinished upload.
  Future<String> _freeName(UploadJob job) async {
    final name = job.name;
    if (await files.stat(job.sourceId, _join(job.dir, name)) == null) {
      return name;
    }
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    final ext = dot > 0 ? name.substring(dot) : '';
    for (var n = 2; ; n++) {
      final next = '$stem ($n)$ext';
      if (await files.stat(job.sourceId, _join(job.dir, next)) == null &&
          await _partOf(job.sourceId, job.dir, next) == null) {
        return next;
      }
    }
  }

  Future<bool> _alreadyThere(UploadJob job) async {
    try {
      final path = _join(job.dir, job.remoteName);
      if (await _partOf(job.sourceId, job.dir, job.remoteName) != null) {
        return false;
      }
      final f = await files.stat(job.sourceId, path);
      return f != null && !f.isFolder && f.sizeBytes == job.size;
    } catch (_) {
      return false;
    }
  }

  // --- after a write -----------------------------------------------------

  /// Re-lists what [out] touched (and its origin source [fromSource] for
  /// a move between sources), then tells the views.
  Future<void> afterWrite(
    int sourceId,
    FileOutcome out, {
    int? fromSource,
  }) async {
    await _refresh(sourceId, out, fromSource: fromSource);
  }

  Future<void> _refresh(
    int sourceId,
    FileOutcome out, {
    int? fromSource,
  }) async {
    try {
      await files.refresh(sourceId, out.touched);
      if (fromSource != null && out.touchedOrigin.isNotEmpty) {
        await files.refresh(fromSource, out.touchedOrigin);
      }
    } catch (e) {
      // The next scan picks it up.
      debugPrint('Library refresh after a write failed: $e');
    }
    _emit();
  }

  /// Tells the views that something changed (a write without a refresh).
  void changed() => _emit();

  // --- writable ----------------------------------------------------------

  /// Whether [sourceId] can be written (asked once per session, unless
  /// [fresh]); false when it cannot be reached, and then the next call asks
  /// again (BUG-175): a NAS that was asleep is not read-only.
  Future<bool> writable(int sourceId, {bool fresh = false}) async {
    if (!fresh && _writable.containsKey(sourceId)) return _writable[sourceId]!;
    try {
      return _writable[sourceId] = await files
          .writable(sourceId)
          .timeout(const Duration(seconds: 15));
    } catch (_) {
      _writable.remove(sourceId);
      return false;
    }
  }

  /// Ids of the sources whose protocol can write, in list order.
  List<int> candidateSources({bool includeDevice = false}) => [
    for (final s in sources())
      if (writableTypes.contains(s.type) && s.enabled)
        if (int.tryParse(s.id) case final id?)
          if (includeDevice || id != _deviceId) id,
  ];

  int? _deviceId;

  /// The writable sources (checked now), for Settings and «Переместить в…».
  Future<List<ManagedSource>> writableSources() async {
    final out = <ManagedSource>[];
    for (final s in sources()) {
      final id = int.tryParse(s.id);
      if (id == null || !writableTypes.contains(s.type) || !s.enabled) {
        continue;
      }
      // A «no» is asked again: the folder may have been opened for writing
      // since (BUG-465).
      if (await writable(id, fresh: _writable[id] != true)) out.add(s);
    }
    return out;
  }

  /// Whether [s] is an own server that takes films now (SRV-037). Asked
  /// every time: who is signed in there changes.
  Future<bool> receives(ManagedSource s) async {
    final id = int.tryParse(s.id);
    if (id == null || s.type != SourceType.kinolune || !s.enabled) return false;
    try {
      return await files.receives(id).timeout(const Duration(seconds: 15));
    } catch (_) {
      return false;
    }
  }

  // --- personal storage --------------------------------------------------

  Future<StorageChoice> storageChoice() async =>
      StorageChoice.parse(await preferences.read(FilesPrefs.storage));

  Future<void> setStorageChoice(StorageChoice c) async {
    await preferences.write(
      FilesPrefs.storage,
      c is AutoStorage ? null : c.value,
    );
    _place = null;
    notifyListeners();
  }

  Future<int?> _deviceSource({required bool create}) async {
    final saved = int.tryParse(
      await preferences.read(FilesPrefs.deviceSource) ?? '',
    );
    if (saved != null && sources().any((s) => s.id == '$saved')) {
      return _deviceId = saved;
    }
    final make = createDeviceSource;
    if (!create || make == null) return null;
    final id = await make();
    await preferences.write(FilesPrefs.deviceSource, '$id');
    return _deviceId = id;
  }

  /// The source of the app's own folder, if it was created.
  Future<int?> deviceSourceId() => _deviceSource(create: false);

  /// Where uploads to «Личное» go now ([create]: make the device folder if
  /// it is needed); null if there is nowhere.
  Future<StoragePlace?> storagePlace({bool create = true}) async {
    if (_place case final p?) return p;
    final device = await _deviceSource(create: false);
    final choice = await storageChoice();
    StoragePlace? place;
    if (choice case SourceStorage(:final sourceId)) {
      if (sourceId == device) {
        place = StoragePlace(sourceId, '', onDevice: true);
      } else if (await writable(sourceId)) {
        place = StoragePlace(sourceId, storageBase);
      }
    }
    if (place == null && choice is! DeviceStorage) {
      for (final id in candidateSources()) {
        if (await writable(id)) {
          place = StoragePlace(id, storageBase);
          break;
        }
      }
    }
    if (place == null) {
      final id = await _deviceSource(create: create);
      if (id != null) place = StoragePlace(id, '', onDevice: true);
    }
    return _place = place;
  }

  /// The folder of [library] in the personal storage: the library's
  /// folder in that source if it has one, else `Kinolune/<name>` is made
  /// and joins the library (so what lands there is never recognized).
  /// [library] must be open.
  Future<(int, String)?> uploadFolderOf(PersonalLibrary library) async {
    final p = personal;
    final place = await storagePlace();
    if (p == null || place == null) return null;
    for (final f in library.folders) {
      if (f.sourceId == place.sourceId) {
        return (f.sourceId, f.path.replaceAll(RegExp(r'^/+|/+$'), ''));
      }
    }
    final dir = await _joinNewFolder(library, place.sourceId, place.base);
    return (place.sourceId, dir);
  }

  /// BUG-096: [library]'s folder in the app's own folder on this device
  /// (`<device folder>/<name>`; on iOS the app's folder in «Files»), made
  /// now — also when nothing was uploaded yet — and joined to the library,
  /// so a file put there shows up in it. A folder the library already has
  /// on this device is made again if it was removed. Null when [library]
  /// is locked or there is no device folder. [owner] (the profile's name)
  /// tells the folder apart when another profile's library of the same
  /// name holds `<name>` already.
  Future<(int, String)?> linkDeviceFolder(
    PersonalLibrary library, {
    String? owner,
  }) async {
    final p = personal;
    if (p == null || library.locked) return null;
    final id = await _deviceSource(create: true);
    if (id == null) return null;
    for (final f in library.folders) {
      if (f.sourceId == id) {
        final dir = f.path.replaceAll(RegExp(r'^/+|/+$'), '');
        if (dir.isNotEmpty) await files.ensureFolder(id, dir);
        return (id, dir);
      }
    }
    final dir = await _joinNewFolder(library, id, '', owner: owner);
    return (id, dir);
  }

  /// Makes `<base>/<name>` in [sourceId] and joins it to [library]; the
  /// folder made (relative to the source root). The core keeps a folder in
  /// one personal library only, and the first library of every profile has
  /// the same name (BUG-096): a folder another library holds is passed
  /// over for `<name> (<owner>)`, then `<name> 2`, `<name> 3`…
  Future<String> _joinNewFolder(
    PersonalLibrary library,
    int sourceId,
    String base, {
    String? owner,
  }) async {
    final p = personal!;
    final name = _safeName(library.name);
    final who = owner == null ? '' : _safeName(owner, fallback: '');
    final names = [
      name,
      if (who.isNotEmpty) '$name ($who)',
      for (var i = 2; i <= 9; i++) '$name $i',
    ];
    Object? refused;
    for (final n in names) {
      final dir = base.isEmpty ? n : '$base/$n';
      try {
        await p.addFolder(library.id, sourceId, '/$dir');
      } on PersonalLocked {
        rethrow;
      } catch (e) {
        // Most likely the folder of another library: the next name.
        refused = e;
        continue;
      }
      await files.ensureFolder(sourceId, dir);
      return dir;
    }
    throw refused!;
  }

  /// The library uploads to «Личное» go to: the first open one; a new
  /// «Личное» without a lock when there is none. Null when every library
  /// is locked (the caller unlocks one first).
  Future<PersonalLibrary?> defaultLibrary(String newName) async {
    final p = personal;
    if (p == null) return null;
    final libs = await p.libraries();
    if (libs.isEmpty) return p.createLibrary(newName);
    return libs.where((l) => !l.locked).firstOrNull;
  }

  // --- trash -------------------------------------------------------------

  /// Purges trash items older than 30 days in every writable source, at
  /// most once a day per source.
  Future<int> purgeTrashes() async {
    final now = clock().millisecondsSinceEpoch;
    Map<String, dynamic> last;
    try {
      last = jsonDecode(
        await preferences.read(FilesPrefs.purged) ?? '{}',
      ) as Map<String, dynamic>;
    } catch (_) {
      last = {};
    }
    var n = 0;
    var touched = false;
    for (final id in candidateSources(includeDevice: true)) {
      final at = last['$id'];
      if (at is int && now - at < const Duration(days: 1).inMilliseconds) {
        continue;
      }
      try {
        n += await files.purgeTrash(id).timeout(const Duration(minutes: 2));
        last['$id'] = now;
        touched = true;
      } catch (_) {
        // Offline or read-only: next start.
      }
    }
    if (touched) await preferences.write(FilesPrefs.purged, jsonEncode(last));
    return n;
  }

  @override
  void dispose() {
    for (final t in _retryTimers.values) {
      t.cancel();
    }
    _retryTimers.clear();
    unawaited(_changes.close());
    super.dispose();
  }
}

String _join(String dir, String name) => dir.isEmpty ? name : '$dir/$name';

/// The folder of a library without a name.
const _unnamed = 'Личное'; // l10n-ignore: a folder on disk

/// A folder name from a library name: one component; [fallback] for an
/// empty one.
String _safeName(String name, {String fallback = _unnamed}) {
  final s = name
      .replaceAll(RegExp(r'[/\\:*?"<>|\x00-\x1f]'), ' ')
      .trim()
      .replaceAll(RegExp(r'^\.+'), '');
  return s.isEmpty ? fallback : s;
}

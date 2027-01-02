// SPDX-License-Identifier: MPL-2.0
//
// LIB-027 (ADR-0139): «Закинуть файл прямо через приложение». Files and
// folders dragged onto the window (desktop), shared to Kinolune or picked
// (phone) go into the library on the server or NAS: the app picks the
// writable source (asks once when there are several and remembers), puts
// every item into the folder of its kind — movies, shows, music; a Blu-ray
// or DVD folder (BDMV, VIDEO_TS) or an ISO with the movies — uploads it
// through the writes of NET-023 (resumed after a broken connection) and
// the refresh after each file recognizes only what is new. It never asks
// where a file came from. Photos and camera videos keep going to
// «Личное» (UI-035).
//
// The kind folder of a source is the one already there («Movies»,
// «Фильмы», «Кино», «TV Shows», «Сериалы», «Music», «Музыка» …), else a
// new «Movies» / «TV Shows» / «Music», the names Jellyfin, Plex and Kodi
// users know. A taken folder name keeps both (`name (2)`); a taken file
// name too (the core's keep-both).

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:desktop_drop/desktop_drop.dart' show DropTarget;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaGlass, PaGlassLevel, PaMoonRing, PaMotion;
import 'package:pa_library/pa_library.dart'
    show FilesError, NameConflict, PersonalMedia, SourceContent, SourceFiles;

import '../l10n/l10n.dart';
import '../library/live_upload_card.dart';
import '../library/live_uploads.dart';
import '../profiles/profile_flows.dart';
import '../screens/downloads_screen.dart';
import '../services/app_services.dart';
import '../sources/source_manager.dart';
import '../theme/kinolune_theme.dart';
import '../sources/source_text.dart' show SourceTypeIcon;
import 'file_list.dart' show boxOf;
import 'files_controller.dart';
import 'files_dialogs.dart';
import 'personal_files.dart';
import 'uploads_panel.dart' show UploadRow;
import '../widgets/undo_snack.dart' show kUndoSnackDuration;
import '../platform/folder_access.dart';
import '../widgets/form_window.dart';
import '../widgets/thing_row.dart';
import '../widgets/focusable.dart';
import '../widgets/long_press_menu.dart';

// --- what an item is ---------------------------------------------------------

/// What a dropped, shared or picked item is, and so where it goes.
enum DropKind {
  movie,
  series,
  music,

  /// A Blu-ray or DVD folder (BDMV, VIDEO_TS) or a disc image: with the
  /// movies, in a folder of its own.
  disc,

  /// Photos and camera videos: «Личное», never recognized.
  personal,

  /// Nothing the library plays (documents, archives …).
  unsupported,
}

const _videoExts = {
  'mkv', 'mp4', 'm4v', 'avi', 'mov', 'wmv', 'ts', 'm2ts', 'mts', //
  'webm', 'mpg', 'mpeg', 'vob', 'flv', 'ogv', '3gp', 'divx', 'rmvb',
};
const _audioExts = {
  'mp3', 'flac', 'm4a', 'm4b', 'ogg', 'oga', 'opus', 'wav', 'aac', //
  'alac', 'ape', 'wv', 'aiff', 'aif', 'dsf', 'dff', 'wma', 'mka',
};
const _imageExts = {
  'jpg',
  'jpeg',
  'png',
  'heic',
  'heif',
  'gif',
  'webp',
  'dng',
  'raw',
};
const _subtitleExts = {'srt', 'ass', 'ssa', 'sub', 'idx', 'vtt', 'sup'};
const _discImageExts = {'iso'};

/// Junk the system leaves in folders: not uploaded.
bool _junk(String name) {
  final n = name.toLowerCase();
  return n.startsWith('.') ||
      n == 'thumbs.db' ||
      n == 'desktop.ini' ||
      n == '__macosx';
}

/// `S01E02`, `1x02`, `Season 1`, `Сезон 1`, ` - 05 ` (anime).
final _episode = RegExp(
  r'(?:^|[^a-z0-9])s\d{1,2}[ ._-]?e\d{1,3}'
  r'|(?<![0-9])\d{1,2}x\d{2,3}(?![0-9])'
  r'|season[ ._-]?\d'
  r'|сезон[ ._-]?\d'
  r'|\s-\s\d{2,3}(?:v\d)?(?:\s|\[|\(|\.|$)',
  caseSensitive: false,
);

/// Names phones and cameras give: `IMG_`, `VID_`, `PXL_`, `DSC`, `GOPR`,
/// `20241005_181204`, `VID-20240101-WA0001` …
final _camera = RegExp(
  r'^(?:img|vid|pxl|dsc[nf]?|gopr|g[hx]\d\d|mvi|dji|mov|screen[_ -]?record'
  r'|screenrecorder|whatsapp video|signal)[-_ ]?\d'
  r'|^\d{8}[_-]\d{6}'
  r'|^vid-\d{8}-wa',
  caseSensitive: false,
);

String _ext(String name) {
  final i = name.lastIndexOf('.');
  return i <= 0 ? '' : name.substring(i + 1).toLowerCase();
}

String _stem(String name) {
  final i = name.lastIndexOf('.');
  return i <= 0 ? name : name.substring(0, i);
}

/// The last component of a local path.
String localName(String path) {
  final parts = path.split(RegExp(r'[/\\]')).where((p) => p.isNotEmpty);
  return parts.isEmpty ? path : parts.last;
}

String _localParentName(String path) {
  final parts = path
      .split(RegExp(r'[/\\]'))
      .where((p) => p.isNotEmpty)
      .toList();
  return parts.length < 2 ? '' : parts[parts.length - 2];
}

/// The kind of one file by its name.
DropKind kindOfFile(String name) {
  final ext = _ext(name);
  if (_discImageExts.contains(ext)) return DropKind.disc;
  if (_imageExts.contains(ext)) return DropKind.personal;
  if (_audioExts.contains(ext)) return DropKind.music;
  if (_videoExts.contains(ext)) {
    if (_camera.hasMatch(name)) return DropKind.personal;
    if (_episode.hasMatch(_stem(name))) return DropKind.series;
    return DropKind.movie;
  }
  return DropKind.unsupported;
}

/// The show of an episode file: what comes before `S01E02` (or the
/// episode number), dots and underscores read as spaces. Empty when the
/// name starts with the episode.
String showNameOf(String fileName) {
  final stem = _stem(fileName);
  final m = _episode.firstMatch(stem);
  if (m == null) return '';
  var name = stem.substring(0, m.start);
  // A release group in brackets first: `[Group] Show - 05`.
  name = name.replaceAll(RegExp(r'^\s*\[[^\]]*\]\s*'), '');
  name = name.replaceAll(RegExp(r'[._]+'), ' ');
  name = name.replaceAll(RegExp(r'[\s\-–—(\[]+$'), '').trim();
  return safeFolderName(name);
}

/// One folder name: no separators or characters Windows shares refuse.
String safeFolderName(String name) => name
    .replaceAll(RegExp(r'[/\\:*?"<>|\x00-\x1f]'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim()
    .replaceAll(RegExp(r'^\.+'), '');

// --- the local file system ---------------------------------------------------

/// The local files the app reads to sort a drop (tests use a fake).
abstract interface class LocalFs {
  bool isDirectory(String path);

  /// The files below folder [dir], recursively, relative to it with `/`.
  List<String> filesUnder(String dir);

  /// [rel] (with `/`) inside [dir].
  String join(String dir, String rel);
}

/// [LocalFs] on `dart:io`. Synchronous on purpose: a few stats and one
/// listing, and no I/O future a widget test's fake clock would never end.
class IoLocalFs implements LocalFs {
  const IoLocalFs();

  @override
  bool isDirectory(String path) =>
      FileSystemEntity.typeSync(path) == FileSystemEntityType.directory;

  @override
  List<String> filesUnder(String dir) {
    final root = Directory(dir);
    final base = root.path.endsWith(Platform.pathSeparator)
        ? root.path
        : '${root.path}${Platform.pathSeparator}';
    try {
      return [
        for (final e in root.listSync(recursive: true, followLinks: false))
          if (e is File && e.path.startsWith(base))
            e.path.substring(base.length).replaceAll(r'\', '/'),
      ];
    } on FileSystemException {
      return const [];
    }
  }

  @override
  String join(String dir, String rel) {
    final sep = Platform.pathSeparator;
    final base = dir.endsWith(sep) ? dir : '$dir$sep';
    return '$base${rel.replaceAll('/', sep)}';
  }
}

/// The file system [addToLibrary] reads (tests replace it).
LocalFs libraryLocalFs = const IoLocalFs();

// --- sorting a drop ----------------------------------------------------------

/// A dropped, shared or picked item, sorted.
class SortedDrop {
  const SortedDrop({
    required this.request,
    required this.kind,
    this.isFolder = false,
    this.files = const [],
    this.folderName = '',
  });

  final UploadRequest request;
  final DropKind kind;
  final bool isFolder;

  /// A folder: its files, relative to the folder the upload creates
  /// ([folderName]); a disc folder named `BDMV` itself keeps that name in
  /// front (`BDMV/index.bdmv`).
  final List<String> files;

  /// The folder made in the kind folder for a folder item.
  final String folderName;

  String get name => request.name;
}

/// Sorts [request] (a file or a folder).
SortedDrop sortDropped(LocalFs fs, UploadRequest request) {
  final path = request.localPath;
  if (!fs.isDirectory(path)) {
    return SortedDrop(request: request, kind: kindOfFile(request.name));
  }
  final name = request.name;
  final all = [
    for (final f in fs.filesUnder(path))
      if (!f.split('/').any(_junk)) f,
  ];
  final upper = name.toUpperCase();
  // The disc structure itself: it goes into a folder named after the one
  // holding it.
  if (upper == 'BDMV' || upper == 'VIDEO_TS') {
    final holder = safeFolderName(_localParentName(path));
    return SortedDrop(
      request: request,
      kind: DropKind.disc,
      isFolder: true,
      files: [for (final f in all) '$upper/$f'],
      folderName: holder.isEmpty ? upper : holder,
    );
  }
  final folder = safeFolderName(name);
  SortedDrop item(DropKind kind) => SortedDrop(
    request: request,
    kind: kind,
    isFolder: true,
    files: all,
    folderName: folder.isEmpty ? 'Kinolune' : folder, // l10n-ignore: a folder
  );
  final top = {for (final f in all) f.split('/').first.toUpperCase()};
  final hasDisc = all.any((f) {
    final parts = f.toUpperCase().split('/');
    return parts.length > 1 &&
        parts.length <= 4 &&
        parts.any((p) => p == 'BDMV' || p == 'VIDEO_TS');
  });
  if (top.contains('BDMV') || top.contains('VIDEO_TS') || hasDisc) {
    return item(DropKind.disc);
  }
  final kinds = [for (final f in all) kindOfFile(localName(f))];
  final videos = kinds.where(
    (k) => k == DropKind.movie || k == DropKind.series,
  );
  if (videos.isNotEmpty) {
    final series = _episode.hasMatch(name) || kinds.contains(DropKind.series);
    return item(series ? DropKind.series : DropKind.movie);
  }
  if (kinds.contains(DropKind.music)) return item(DropKind.music);
  if (kinds.contains(DropKind.disc)) return item(DropKind.disc);
  if (kinds.isNotEmpty && kinds.every((k) => k == DropKind.personal)) {
    return item(DropKind.personal);
  }
  return item(DropKind.unsupported);
}

// --- where it goes -----------------------------------------------------------

/// Names of the kind folders that are recognized in the root of a source,
/// lower case, without spaces, dashes and underscores.
const _kindFolders = {
  DropKind.movie: {
    'movies', 'movie', 'films', 'film', 'filme', 'фильмы', 'кино', //
    'фільми', 'кіно',
  },
  DropKind.series: {
    'tvshows', 'tvshow', 'tv', 'shows', 'series', 'tvseries', 'сериалы', //
    'серіали',
  },
  DropKind.music: {'music', 'musik', 'музыка', 'музика'},
};

/// The folder made for a kind when the source has none.
const _defaultKindFolder = {
  DropKind.movie: 'Movies', // l10n-ignore: a folder on the source
  DropKind.series: 'TV Shows', // l10n-ignore: a folder on the source
  DropKind.music: 'Music', // l10n-ignore: a folder on the source
};

String _norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[\s_\-.]'), '');

/// One file to upload: into [dir] of the source as [name].
class PlannedUpload {
  const PlannedUpload(this.request, this.dir);
  final UploadRequest request;
  final String dir;

  @override
  String toString() =>
      'PlannedUpload(${request.localPath} → $dir/${request.name})';
}

/// What [LibraryPlanner.plan] decided.
class LibraryPlan {
  const LibraryPlan({
    this.uploads = const [],
    this.personal = const [],
    this.skipped = const [],
    this.kinds = const {},
  });

  final List<PlannedUpload> uploads;

  /// Photos and camera videos, for «Личное».
  final List<UploadRequest> personal;

  /// Names of items the library cannot hold.
  final List<String> skipped;

  /// The kinds that go to the library.
  final Set<DropKind> kinds;

  /// The folders of the source to create first.
  Set<String> get folders => {for (final u in uploads) u.dir};
}

/// Decides where the items of a drop go in source [sourceId].
class LibraryPlanner {
  LibraryPlanner(
    this.files,
    this.sourceId, {
    LocalFs? fs,
    this.libraries = false,
  }) : fs = fs ?? libraryLocalFs;

  final SourceFiles files;
  final int sourceId;
  final LocalFs fs;

  /// SRV-037: the source is an own server. The folders at its root are its
  /// libraries: no new one can be made there.
  final bool libraries;

  List<String>? _rootFolders;
  final _taken = <String>{};

  Future<List<String>> _roots() async => _rootFolders ??= [
    for (final e in await files.list(sourceId, ''))
      if (e.isFolder) e.name,
  ];

  /// The kind folder of [kind] in the source: the one there, else a new
  /// one by its usual name.
  Future<String> kindFolder(DropKind kind) async {
    final k = kind == DropKind.disc ? DropKind.movie : kind;
    final names = _kindFolders[k]!;
    final roots = await _roots();
    for (final r in roots) {
      if (names.contains(_norm(r))) return r;
    }
    if (!libraries || roots.isEmpty) return _defaultKindFolder[k]!;
    // A library for everything, with folders inside.
    for (final r in roots) {
      for (final e in await files.list(sourceId, r)) {
        if (e.isFolder && names.contains(_norm(e.name))) return '$r/${e.name}';
      }
    }
    return '${roots.first}/${_defaultKindFolder[k]!}';
  }

  /// A free folder name for [name] in [dir]: `name`, `name (2)` …
  Future<String> _freeFolder(String dir, String name) async {
    for (var n = 1; ; n++) {
      final candidate = n == 1 ? name : '$name ($n)';
      final path = dir.isEmpty ? candidate : '$dir/$candidate';
      if (_taken.contains(path)) continue;
      if (await files.stat(sourceId, path) == null) {
        _taken.add(path);
        return candidate;
      }
    }
  }

  /// Sorts [requests] and decides where each file goes.
  Future<LibraryPlan> plan(List<UploadRequest> requests) async =>
      planItems([for (final r in requests) sortDropped(fs, r)]);

  /// [plan] for items sorted already.
  Future<LibraryPlan> planItems(List<SortedDrop> items) async {
    final uploads = <PlannedUpload>[];
    final personal = <UploadRequest>[];
    final skipped = <String>[];
    final kinds = <DropKind>{};
    final subtitles = <SortedDrop>[];
    for (final item in items) {
      switch (item.kind) {
        case DropKind.personal:
          if (item.isFolder) {
            for (final f in item.files) {
              personal.add(
                UploadRequest(
                  fs.join(item.request.localPath, f),
                  ownedCopy: item.request.ownedCopy,
                ),
              );
            }
          } else {
            personal.add(item.request);
          }
        case DropKind.unsupported:
          if (!item.isFolder && _subtitleExts.contains(_ext(item.name))) {
            subtitles.add(item);
          } else {
            skipped.add(item.name);
          }
        case DropKind.movie ||
            DropKind.series ||
            DropKind.music ||
            DropKind.disc:
          kinds.add(item.kind);
          final root = await kindFolder(item.kind);
          if (item.isFolder) {
            final folder = await _freeFolder(root, item.folderName);
            final base = '$root/$folder';
            // A disc folder named BDMV keeps that name in front of its
            // files, but they are read from the folder itself.
            final upper = item.name.toUpperCase();
            final inner = upper == 'BDMV' || upper == 'VIDEO_TS';
            for (final f in item.files) {
              final i = f.lastIndexOf('/');
              final sub = i < 0 ? '' : f.substring(0, i);
              final local = inner ? f.substring(upper.length + 1) : f;
              uploads.add(
                PlannedUpload(
                  UploadRequest(
                    fs.join(item.request.localPath, local),
                    fileName: localName(f),
                    ownedCopy: item.request.ownedCopy,
                  ),
                  sub.isEmpty ? base : '$base/$sub',
                ),
              );
            }
          } else {
            var dir = root;
            if (item.kind == DropKind.series) {
              final show = showNameOf(item.name);
              if (show.isNotEmpty) dir = '$root/$show';
            }
            uploads.add(PlannedUpload(item.request, dir));
          }
      }
    }
    // Subtitles go next to the video they belong to, else they are skipped.
    for (final s in subtitles) {
      final stem = _stem(s.name).toLowerCase();
      final video = uploads
          .where(
            (u) =>
                _videoExts.contains(_ext(u.request.name)) &&
                stem.startsWith(_stem(u.request.name).toLowerCase()),
          )
          .firstOrNull;
      if (video == null) {
        skipped.add(s.name);
      } else {
        uploads.add(PlannedUpload(s.request, video.dir));
      }
    }
    return LibraryPlan(
      uploads: uploads,
      personal: personal,
      skipped: skipped,
      kinds: kinds,
    );
  }
}

/// Puts [plan] into the upload queue of [files]: its folders are made
/// first, then every file goes with keep-both on a taken name. Returns the
/// jobs.
Future<List<UploadJob>> enqueuePlan(
  FilesController files,
  int sourceId,
  LibraryPlan plan,
) async {
  final byDir = <String, List<UploadRequest>>{};
  for (final u in plan.uploads) {
    byDir.putIfAbsent(u.dir, () => []).add(u.request);
  }
  for (final dir in byDir.keys) {
    await files.files.ensureFolder(sourceId, dir);
  }
  return [
    for (final e in byDir.entries)
      ...await files.enqueue(
        e.value,
        sourceId: sourceId,
        dir: e.key,
        conflict: NameConflict.keepBoth,
        toLibrary: true,
      ),
  ];
}

// --- which source ------------------------------------------------------------

/// The sources the library can be uploaded to: writable or an own server
/// that takes films (SRV-037), not the app's own folder on this device and not a source of personal media.
Future<List<ManagedSource>> librarySources(
  FilesController files, {
  PersonalMedia? personal,
}) async {
  final device = await files.deviceSourceId();
  final out = <ManagedSource>[];
  final writable = {for (final s in await files.writableSources()) s.id};
  for (final s in files.sources()) {
    if (s.id == '$device') continue;
    if (!writable.contains(s.id) && !await files.receives(s)) continue;
    // BUG-186: a source kept out of the library would swallow the files.
    if (!s.scanIntoLibrary) continue;
    final id = int.tryParse(s.id);
    if (personal != null && id != null) {
      try {
        if (await personal.sourceContent(id) == SourceContent.personal) {
          continue;
        }
      } catch (_) {}
    }
    out.add(s);
  }
  return out;
}

/// The source the library goes to: the one remembered, the only one, or
/// the one the user picks now (remembered). Null if there is none or the
/// user closed the question.
Future<ManagedSource?> chooseLibrarySource(
  BuildContext context,
  FilesController files, {
  PersonalMedia? personal,
}) async {
  final all = await librarySources(files, personal: personal);
  if (all.isEmpty) return null;
  final saved = await files.preferences.read(FilesPrefs.librarySource);
  final remembered = all.where((s) => s.id == saved).firstOrNull;
  if (remembered != null) return remembered;
  if (all.length == 1) return all.single;
  if (!context.mounted) return null;
  final chosen = await showKForm<ManagedSource>(
    context: context,
    builder: (context) => _SourceDialog(sources: all),
  );
  if (chosen != null) {
    await files.preferences.write(FilesPrefs.librarySource, chosen.id);
  }
  return chosen;
}

class _SourceDialog extends StatelessWidget {
  const _SourceDialog({required this.sources});

  final List<ManagedSource> sources;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return FormWindow(
      key: const ValueKey('library-upload-source-dialog'),
      title: l.libUploadWhereTitle,
      lead: l.libUploadWhereHint,
      padded: false,
      children: [
        for (final (i, s) in sources.indexed)
          ThingRow(
            key: ValueKey('library-upload-source-${s.id}'),
            autofocus: i == 0,
            picture: ThingPicture(sign: SourceTypeIcon(s.type)),
            title: l.placeName(s.name),
            detail: s.address,
            detailLines: 1,
            trailing: const RowChevron(),
            onTap: () => Navigator.of(context).pop(s),
          ),
      ],
    );
  }
}

// --- adding --------------------------------------------------------------------

void _snack(BuildContext context, String text, {SnackBarAction? action}) =>
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(text),
          // BUG-178: with an action Flutter keeps it until it is pressed.
          persist: false,
          duration: action == null
              ? const Duration(seconds: 4)
              : kUndoSnackDuration,
          action: action,
        ),
      );

/// Opens «Загрузки» over the current page.
void openDownloadsScreen(BuildContext context) =>
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const DownloadsScreen()));

/// Adds [picked] (files and folders) to the library: sorts them, uploads
/// the library's part to the chosen source and photos and camera videos to
/// «Личное». Returns the library jobs. The snack bar's «Загрузки» runs
/// [onOpenDownloads] (else pushes the screen over the current page).
Future<List<UploadJob>> addToLibrary(
  BuildContext context,
  List<UploadRequest> picked, {
  VoidCallback? onOpenDownloads,
}) async {
  final files = Services.read(context).filesControl;
  try {
    return await _addToLibrary(
      context,
      picked,
      onOpenDownloads: onOpenDownloads,
    );
  } finally {
    await files?.dropUnused(picked);
  }
}

Future<List<UploadJob>> _addToLibrary(
  BuildContext context,
  List<UploadRequest> picked, {
  VoidCallback? onOpenDownloads,
}) async {
  if (picked.isEmpty) return const [];
  final s = Services.read(context);
  final files = s.filesControl;
  final l = context.l10n;
  if (files == null) {
    _snack(context, l.libUploadUnavailable);
    return const [];
  }
  // BUG-337: «Add to the library» is hidden in a restricted profile, a file
  // dropped or shared is the same.
  if (!await ensureSourcesAllowed(context, why: l.libUploadParentPin) ||
      !context.mounted) {
    return const [];
  }
  final items = [for (final r in picked) sortDropped(libraryLocalFs, r)];
  final toLibrary = items.where(
    (i) => i.kind != DropKind.personal && i.kind != DropKind.unsupported,
  );
  var jobs = <UploadJob>[];
  var plan = const LibraryPlan();
  ManagedSource? source;
  if (toLibrary.isNotEmpty) {
    source = await chooseLibrarySource(context, files, personal: s.personal);
    if (!context.mounted) return const [];
    if (source == null) {
      _snack(context, l.libUploadNowhere);
      return const [];
    }
    final id = int.parse(source.id);
    try {
      plan = await LibraryPlanner(
        files.files,
        id,
        libraries: source.type == SourceType.kinolune,
      ).planItems(items);
      jobs = await enqueuePlan(files, id, plan);
    } catch (e) {
      if (context.mounted) _snack(context, filesErrorText(l, e));
      return const [];
    }
  } else {
    // Only photos, camera videos or nothing the library holds: no source
    // is needed.
    plan = await LibraryPlanner(files.files, -1).planItems(items);
  }
  // LIB-028: a grey card per item, on every device, recognized before a
  // byte is copied.
  final cards = jobs.isEmpty
      ? const <LiveUpload>[]
      : await liveCardsFor(s.liveUploads, items, jobs);
  if (!context.mounted) return jobs;
  if (plan.personal.isNotEmpty) {
    await uploadToPersonal(context, plan.personal);
    if (!context.mounted) return jobs;
  }
  if (jobs.isNotEmpty) {
    final skipped = plan.skipped.length;
    final text = [
      l.libUploadStarted(jobs.length, source!.name),
      if (skipped > 0) l.libUploadSkipped(skipped),
    ].join(' ');
    // One item with a guess: «Это „…“?» — nothing to press when it is
    // right (BUG-009), «Не то» to pick by hand.
    if (cards.length == 1 && !cards.single.info.value.guess.isEmpty) {
      showLiveUploadGuess(context, cards.single, text);
      return jobs;
    }
    _snack(
      context,
      text,
      action: SnackBarAction(
        label: l.libUploadOpenDownloads,
        onPressed: () {
          if (onOpenDownloads != null) {
            onOpenDownloads();
          } else if (context.mounted) {
            openDownloadsScreen(context);
          }
        },
      ),
    );
  } else if (plan.personal.isEmpty) {
    _snack(context, l.libUploadNothing);
  }
  return jobs;
}

/// The kind of a live card for a sorted item.
LiveUploadKind liveKindOf(DropKind kind) => switch (kind) {
  DropKind.series => LiveUploadKind.series,
  DropKind.music => LiveUploadKind.music,
  DropKind.disc => LiveUploadKind.disc,
  _ => LiveUploadKind.movie,
};

/// LIB-028: a live card for every library item of a drop, with the jobs
/// LIB-027 queued for it: a file is one job, a folder (disc, season,
/// album) many. The card's guess is made on where the item goes — the
/// path the scan will read.
Future<List<LiveUpload>> liveCardsFor(
  LiveUploads live,
  List<SortedDrop> items,
  List<UploadJob> jobs,
) async {
  final out = <LiveUpload>[];
  for (final item in items) {
    if (item.kind == DropKind.personal || item.kind == DropKind.unsupported) {
      continue;
    }
    final root = item.request.localPath;
    final mine = [
      for (final j in jobs)
        if (j.localPath == root ||
            j.localPath.startsWith('$root/') ||
            j.localPath.startsWith('$root\\'))
          j,
    ];
    if (mine.isEmpty) continue;
    final first = mine.first;
    String dest;
    if (item.isFolder) {
      // `<kind folder>/<item folder>/…`: the item is its first two parts.
      final parts = first.dir.split('/');
      dest = '${parts.take(2).join('/')}/';
    } else {
      dest = first.dir.isEmpty ? first.name : '${first.dir}/${first.name}';
    }
    try {
      out.add(
        await live.began(
          jobs: mine,
          name: item.isFolder ? item.folderName : item.name,
          kind: liveKindOf(item.kind),
          dest: dest,
        ),
      );
    } catch (e) {
      debugPrint('Live card not made: $e');
    }
  }
  return out;
}

/// Picks files or a folder to add to the library. Tests replace it.
typedef PickLibrary = Future<List<UploadRequest>> Function({
  required bool folder,
  String? title,
});

/// The system pickers. On Android and iOS picked files are copies in the
/// app's cache, deleted after the upload.
Future<List<UploadRequest>> systemPickLibrary({
  required bool folder,
  String? title,
}) async {
  if (folder) {
    final dir = await FolderAccess.instance.pick(title: title);
    return dir == null ? const [] : [UploadRequest(dir)];
  }
  final picked = await FilePicker.pickFiles(
    type: FileType.any,
    dialogTitle: title,
  );
  final copies = Platform.isAndroid || Platform.isIOS;
  return [
    for (final f in picked)
      if (f.path case final p?)
        UploadRequest(p, fileName: f.name, ownedCopy: copies),
  ];
}

/// The picker «Добавить в медиатеку» uses.
PickLibrary pickLibrary = systemPickLibrary;

/// «Добавить в медиатеку» → files or a folder → [addToLibrary].
Future<void> pickAndAddToLibrary(
  BuildContext context, {
  required bool folder,
}) async {
  final picked = await pickLibrary(
    folder: folder,
    title: context.l10n.libUploadAdd,
  );
  if (picked.isEmpty || !context.mounted) return;
  await addToLibrary(context, picked);
}

/// Asks «files or a folder» at [context] and adds what is picked.
Future<void> chooseForLibrary(BuildContext context) async {
  final l = context.l10n;
  final folder = await showLongPressMenu<bool>(
    context,
    label: l.libUploadAdd,
    anchor: boxOf(context),
    sections: [
      [
        LongPressMenuAction(
          key: const ValueKey('library-upload-files'),
          value: false,
          icon: Icons.insert_drive_file_outlined,
          label: l.libUploadPickFiles,
        ),
        LongPressMenuAction(
          key: const ValueKey('library-upload-folder'),
          value: true,
          icon: Icons.folder_open_rounded,
          label: l.libUploadPickFolder,
        ),
      ],
    ],
  );
  if (folder == null || !context.mounted) return;
  await pickAndAddToLibrary(context, folder: folder);
}

/// Whether a picked film has somewhere to go (SRV-037): an own server that
/// takes it or a folder that can be written. Asked once; `false`
/// until then, and on a TV, which has no file pickers.
class WhereFilmsGo extends StatefulWidget {
  const WhereFilmsGo({super.key, required this.builder});

  final Widget Function(BuildContext context, bool somewhere) builder;

  @override
  State<WhereFilmsGo> createState() => _WhereFilmsGoState();
}

class _WhereFilmsGoState extends State<WhereFilmsGo> {
  var _asked = false;
  var _somewhere = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_asked || KDensity.of(context).isTv) return;
    _asked = true;
    unawaited(_ask(Services.read(context)));
  }

  Future<void> _ask(AppServices services) async {
    final files = services.filesControl;
    if (files == null) return;
    final all = await librarySources(files, personal: services.personal);
    if (mounted && all.isNotEmpty) setState(() => _somewhere = true);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _somewhere);
}

/// The «Добавить в медиатеку» button: files or a folder.
class AddToLibraryButton extends StatelessWidget {
  const AddToLibraryButton({super.key});

  @override
  Widget build(BuildContext context) {
    const key = ValueKey('library-upload-add');
    final label = context.l10n.libUploadAdd;
    void press() => unawaited(chooseForLibrary(context));
    // The words do not fit beside the way back of a phone.
    return KDensity.of(context).isCompact(context)
        ? RowButton(
            key: key,
            icon: Icons.add_rounded,
            label: label,
            filled: true,
            onPressed: press,
          )
        : KButton(
            key: key,
            icon: Icons.add_rounded,
            label: label,
            onPressed: press,
          );
  }
}

// --- drag and drop on the desktop -------------------------------------------

/// Whether the system drag and drop is attached: desktops, outside
/// `flutter test` (the plugin has no test binding; tests call
/// [LibraryDropZoneState.drop]).
bool get systemDropAvailable =>
    !kIsWeb &&
    (Platform.isLinux || Platform.isWindows || Platform.isMacOS) &&
    !Platform.environment.containsKey('FLUTTER_TEST');

/// The whole window takes files and folders dragged from the system: a
/// hint while they hover, then [addToLibrary].
class LibraryDropZone extends StatefulWidget {
  const LibraryDropZone({
    super.key,
    required this.child,
    this.onOpenDownloads,
    this.enabled,
  });

  final Widget child;

  /// Opens «Загрузки» from the snack bar after a drop.
  final VoidCallback? onOpenDownloads;

  /// Whether the system drag and drop is attached ([systemDropAvailable]
  /// when null).
  final bool? enabled;

  @override
  State<LibraryDropZone> createState() => LibraryDropZoneState();
}

class LibraryDropZoneState extends State<LibraryDropZone> {
  var _hover = false;

  /// Where the pointer holds the files; null: not known, the middle.
  final _at = ValueNotifier<Offset?>(null);

  /// Files are dragged over the window.
  bool get hovering => _hover;

  /// Shows or hides the hint.
  void hover(bool on, [Offset? at]) {
    if (!mounted) return;
    _at.value = at;
    if (on != _hover) setState(() => _hover = on);
  }

  /// Only the shell itself takes files: not under the player, a dialog or
  /// App Lock. The system's target does not know what lies over it (BUG-733).
  static bool _open(BuildContext context) =>
      (ModalRoute.of(context)?.isCurrent ?? true) &&
      !Services.read(context).profileControl.locked;

  /// Files or folders at [paths] were dropped.
  Future<List<UploadJob>> drop(List<String> paths) async {
    hover(false);
    if (paths.isEmpty || !mounted || !_open(context)) return const [];
    return addToLibrary(context, [
      for (final p in paths) UploadRequest(p),
    ], onOpenDownloads: widget.onOpenDownloads);
  }

  @override
  void dispose() {
    _at.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Services.of(context).profileControl,
    builder: (context, _) => _zone(context),
  );

  Widget _zone(BuildContext context) {
    final open = _open(context);
    // A target that is switched off does not tell that the files left.
    if (!open) _hover = false;
    final motion = PaMotion.of(context);
    final stack = Stack(
      children: [
        widget.child,
        Positioned.fill(
          child: IgnorePointer(
            child: AnimatedOpacity(
              opacity: _hover ? 1 : 0,
              duration: motion.normal,
              child: _hover ? _DropHint(at: _at) : const SizedBox.shrink(),
            ),
          ),
        ),
      ],
    );
    if (!(widget.enabled ?? systemDropAvailable)) return stack;
    return DropTarget(
      enable: open,
      onDragEntered: (d) => hover(true, d.localPosition),
      onDragUpdated: (d) => _at.value = d.localPosition,
      onDragExited: (_) => hover(false),
      // Files and folders dragged from the system have their local paths.
      onDragDone: (details) => unawaited(
        drop([
          for (final f in details.files)
            if (f.path.isNotEmpty) f.path,
        ]),
      ),
      child: stack,
    );
  }
}

/// The room goes dark and a piece of glass gathers where the files are held:
/// let go, and they are in the library.
class _DropHint extends StatelessWidget {
  const _DropHint({required this.at});

  final ValueListenable<Offset?> at;

  static const _size = Size(420, 236);

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final motion = PaMotion.of(context);
    final glass = PaGlass(
      level: PaGlassLevel.thick,
      borderRadius: BorderRadius.circular(d.panelRadius * 1.3),
      child: Material(
        type: MaterialType.transparency,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 20),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: SizedBox(
                width: _size.width - 56,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox.square(
                      dimension: 72,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: KColors.lens,
                        ),
                        child: PaMoonRing(
                          greet: true,
                          active: true,
                          inset: 4.5,
                          scale: 1.5,
                          child: Center(
                            child: Icon(
                              Icons.arrow_downward_rounded,
                              size: 32,
                              color: KColors.onArt,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      l.libUploadDropHint,
                      style: theme.titleLarge,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      l.libUploadDropKinds,
                      style: theme.bodyMedium?.copyWith(
                        color: KColors.textSecondary,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return ColoredBox(
      key: const ValueKey('library-drop-hint'),
      color: KColors.bgBase.withValues(alpha: .7),
      child: LayoutBuilder(
        builder: (context, box) {
          final size = Size(
            math.min(_size.width, box.maxWidth - 32),
            math.min(_size.height, box.maxHeight - 32),
          );
          final middle = box.biggest.center(Offset.zero);
          return ValueListenableBuilder<Offset?>(
            valueListenable: at,
            builder: (context, p, _) {
              // Leans towards the pointer, half of the way, and stays whole.
              final to = Offset.lerp(middle, p ?? middle, .5)!;
              final left = (to.dx - size.width / 2)
                  .clamp(16.0, math.max(16.0, box.maxWidth - size.width - 16))
                  .toDouble();
              final top = (to.dy - size.height / 2)
                  .clamp(16.0, math.max(16.0, box.maxHeight - size.height - 16))
                  .toDouble();
              return Stack(
                children: [
                  AnimatedPositioned(
                    duration: motion.normal,
                    curve: motion.standard,
                    left: motion.reduceMotion
                        ? middle.dx - size.width / 2
                        : left,
                    top: motion.reduceMotion
                        ? middle.dy - size.height / 2
                        : top,
                    width: size.width,
                    height: size.height,
                    child: glass,
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

// --- progress on «Загрузки» ----------------------------------------------------

/// The files going to the library, on «Загрузки» (UI-018): each with its
/// progress, «Отменить», «Повторить»; a lost connection says it goes on by
/// itself; no space says so.
class LibraryUploadsSection extends StatelessWidget {
  const LibraryUploadsSection({super.key, required this.files});

  final FilesController files;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: files,
    builder: (context, _) {
      final jobs = files.libraryUploads;
      if (jobs.isEmpty) return const SizedBox.shrink();
      final l = context.l10n;
      final left = jobs
          .where(
            (j) =>
                j.state == UploadState.waiting ||
                j.state == UploadState.running,
          )
          .length;
      final failed = jobs.where((j) => j.state == UploadState.failed).length;
      return Column(
        key: const ValueKey('library-uploads'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RowsHeading(
            l.libUploadSectionTitle,
            count: left > 0
                ? l.filesUploadsLeft(left)
                : failed > 0
                ? l.filesUploadsFailed(failed)
                : l.filesUploadsDone,
            trailing: left < jobs.length
                ? KButton(
                    key: const ValueKey('library-uploads-clear'),
                    icon: Icons.done_all_rounded,
                    onPressed: () => unawaited(files.clearFinished(jobs)),
                    label: l.filesClearDone,
                  )
                : null,
          ),
          for (final j in jobs)
            UploadRow(
              job: j,
              rowKey: ValueKey('library-upload-${j.name}'),
              stateKey: ValueKey('library-upload-${j.name}-state'),
              retryKey: ValueKey('library-upload-retry-${j.name}'),
              cancelKey: ValueKey('library-upload-cancel-${j.name}'),
              doneText: l.libUploadDone(j.dir),
              failedText: switch (j.error) {
                FilesError.unavailable || FilesError.other
                    when j.retryAt != null =>
                  l.libUploadWillResume,
                FilesError.full => l.libUploadNoSpace,
                _ => null,
              },
              onRetry: () => files.retry(j),
              onCancel: () => unawaited(files.cancelUpload(j)),
            ),
        ],
      );
    },
  );
}

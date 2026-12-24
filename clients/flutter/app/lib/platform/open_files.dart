// SPDX-License-Identifier: MPL-2.0
//
// Files opened from outside the app (UI-079): a double click or «Open With»
// in the file manager, a drop on the Dock icon, «File → Open…», «Files» on
// iPhone and iPad, the arguments on Windows and Linux.
//
// * A file of the library plays as its title, with its progress; any other
//   one plays as it is and does not enter the library.
// * Several files play one after another, by name. Subtitles opened together
//   with a film are shown over it; subtitles alone open the film beside them.
//   Those that lie beside a film the player finds itself.
// * With App Lock the files wait for the PIN.

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../integration/library.dart';
import '../integration/player.dart';
import '../l10n/l10n.dart';
import '../profiles/profile_controller.dart';
import '../screens/playback.dart';
import '../screens/video_opening.dart';
import '../services/app_services.dart';
import '../shell/app_shell.dart';
import '../sources/source_browser.dart';
import '../sources/source_manager.dart';
import 'app_links.dart';
import 'open_recent.dart';

const _subtitleExtensions = {'.srt', '.ass', '.ssa', '.vtt', '.sub', '.sup'};

bool _isSubtitle(String path) =>
    _subtitleExtensions.contains(p.extension(path).toLowerCase());

/// Files opened so far: those that wait give way to newer ones.
int _turn = 0;

/// Films opened here and not closed yet. [PlayerScreen.anyOpen] leaves out a
/// player that is being prepared or still comes in.
int _films = 0;

/// Plays the files of [link] in [shell]; [home] shows Home and gives the
/// context to play from.
Future<void> openFiles(
  AppShellState shell,
  FileLink link, {
  required BuildContext? Function() home,
}) async {
  final turn = ++_turn;
  final services = Services.read(shell.context);
  await _unlocked(services.profileControl);
  if (turn != _turn) return;
  if (!shell.mounted) {
    // Another profile was chosen: its shell opens them.
    AppLinkQueue.instance.add(link);
    return;
  }
  final paths = [...link.paths];
  if (paths.length > 1) {
    paths.sort(
      (a, b) => naturalKey(p.basename(a)).compareTo(naturalKey(p.basename(b))),
    );
  }
  final subtitles = paths.where(_isSubtitle).toList();
  final media = paths.where((f) => !_isSubtitle(f)).toList();
  if (media.isEmpty) {
    final film = _filmBeside(subtitles.first);
    if (film == null) {
      showOpenProblem(shell, shell.context.l10n.openFilesNoVideo);
      return;
    }
    media.add(film);
  }

  // UI-076: before anything is waited for: a film that waits for the
  // services gives way to what is opened now.
  VideoOpening.drop(forVideo: true);
  final known = await _LibraryFiles.read(services);
  final files = await Future.wait(media.map(known.find));
  if (turn != _turn || !shell.mounted) return;
  // A file the library sees but has no title for may lie in a locked
  // personal library: it is not remembered.
  unawaited(
    OpenRecent.instance.note([
      for (final f in files)
        if (f.item != null || !f.inSource) f.path,
    ]),
  );
  await _closePlayer(shell.context);
  if (turn != _turn || !shell.mounted) return;
  final context = home();
  if (context == null || !context.mounted) return;

  if (media.every((f) => FileLink(f).audio)) {
    await services.music.play([
      for (final f in files)
        if (f.item case final track? when track.kind == ItemKind.track)
          trackRequest(track)
        else
          PlayRequest(uri: f.path, title: p.basename(f.path)),
    ]);
    return;
  }
  _films++;
  try {
    await playOpenedFiles(context, [
      for (final f in files)
        OpenedFile(
          f.path,
          item: f.item,
          subtitles: [
            for (final s in subtitles)
              if (files.length == 1 || _belongs(s, f.path))
                ExternalSubtitle(uri: s, title: p.basename(s)),
          ],
        ),
    ], wanted: () => turn == _turn);
  } finally {
    _films--;
  }
}

/// Tells in one line why nothing opened.
void showOpenProblem(AppShellState shell, String text) {
  ScaffoldMessenger.maybeOf(shell.context)
      ?.showSnackBar(SnackBar(content: Text(text)));
}

/// Until App Lock is open.
Future<void> _unlocked(ProfileController control) {
  if (!control.locked) return Future.value();
  final open = Completer<void>();
  void check() {
    if (control.locked) return;
    control.removeListener(check);
    open.complete();
  }

  control.addListener(check);
  return open.future;
}

/// The film that plays now gives way: its position is saved as it closes.
Future<void> _closePlayer(BuildContext context) async {
  final playing = PlayerScreen.anyOpen;
  if (!playing.value && _films == 0) return;
  final closed = Completer<void>();
  void check() {
    if (!playing.value && !closed.isCompleted) closed.complete();
  }

  playing.addListener(check);
  Navigator.of(context, rootNavigator: true).popUntil((r) => r.isFirst);
  if (playing.value) {
    await closed.future.timeout(const Duration(seconds: 2), onTimeout: () {});
  }
  playing.removeListener(check);
}

/// [subtitle] is named after [film]: `Film.srt`, `Film.en.srt`.
bool _belongs(String subtitle, String film) {
  final name = p.basename(subtitle).toLowerCase();
  final stem = p.basenameWithoutExtension(film).toLowerCase();
  return name.startsWith('$stem.');
}

/// The film [subtitle] is named after, in its folder.
String? _filmBeside(String subtitle) {
  try {
    final films = [
      for (final f in Directory(p.dirname(subtitle)).listSync())
        if (f is File &&
            mediaTypeOf(f.path) == MediaType.video &&
            _belongs(subtitle, f.path))
          f.path,
    ]..sort((a, b) => b.length.compareTo(a.length));
    return films.firstOrNull;
  } on FileSystemException {
    // The sandbox shows only the file the user opened.
    return null;
  }
}

/// An opened file and what the library knows about it. [inSource]: it lies in
/// a source, with or without a title.
typedef _Found = ({String path, LibraryItem? item, bool inSource});

/// Finds opened files in the library, by their place in its sources.
class _LibraryFiles {
  _LibraryFiles(this._library, this._browser, this._sources);

  final Library _library;
  final SourceBrowser _browser;

  /// Null when they could not be read: any file may lie in one of them.
  final List<ManagedSource>? _sources;

  static Future<_LibraryFiles> read(AppServices services) async {
    List<ManagedSource>? sources;
    try {
      // Right after the start they are still being connected (UI-076): the
      // file does not wait for a keychain that is silent.
      sources = await services.sourceManager.list().timeout(
        const Duration(seconds: 5),
      );
    } on Object catch (e) {
      debugPrint('Sources not read: $e');
    }
    return _LibraryFiles(
      services.library,
      SourceBrowser.of(services.library, services.sourceManager),
      sources,
    );
  }

  Future<_Found> find(String path) async {
    var inSource = _sources == null;
    try {
      final places = await OpenRecent.instance.places(path);
      final found = [
        ..._local({path, ?places.path, ?_resolved(path)}),
        if (places.share case final share?) ..._onServer(share),
      ];
      for (final (source, relPath) in found) {
        inSource = true;
        final entry = await _browser.fileEntry(source, relPath);
        final id = entry?.itemId;
        if (id == null) continue;
        // Another server may have the same share and names.
        if (source.type != SourceType.local && !_sameSize(entry!, path)) {
          continue;
        }
        final item = await _library.item(id);
        if (item == null) continue;
        return (
          path: path,
          item: await _playing(item, relPath, path),
          inSource: true,
        );
      }
    } on Object catch (e) {
      debugPrint('Opened file not looked up: $e');
    }
    return (path: path, item: null, inSource: inSource);
  }

  /// The local sources that hold one of [paths], the innermost first.
  List<(ManagedSource, String)> _local(Set<String> paths) {
    final roots = [
      for (final s in _sources ?? const <ManagedSource>[])
        if (localRootOf(s) case final root?) (s, root),
    ]..sort((a, b) => b.$2.length.compareTo(a.$2.length));
    return [
      for (final (source, root) in roots)
        for (final path in paths)
          if (p.isWithin(root, path))
            (source, p.split(p.relative(path, from: root)).join('/')),
    ];
  }

  /// The SMB sources that hold `/share/folder/film.mkv`.
  List<(ManagedSource, String)> _onServer(String share) {
    final file = share.split('/').where((n) => n.isNotEmpty).toList();
    return [
      for (final s in _sources ?? const <ManagedSource>[])
        if (s.type == SourceType.smb)
          if (_below(s.address, file) case final relPath?) (s, relPath),
    ];
  }

  static String? _below(String address, List<String> file) {
    final root = [
      for (final n in Uri.tryParse(address)?.pathSegments ?? const <String>[])
        if (n.isNotEmpty) n,
    ];
    if (root.isEmpty || root.length >= file.length) return null;
    for (final (i, name) in root.indexed) {
      // SMB does not tell upper and lower case apart.
      if (name.toLowerCase() != file[i].toLowerCase()) return null;
    }
    return file.sublist(root.length).join('/');
  }

  /// [path] without symbolic links, if it has any.
  static String? _resolved(String path) {
    try {
      return File(path).resolveSymbolicLinksSync();
    } on FileSystemException {
      return null;
    }
  }

  static bool _sameSize(BrowseEntry entry, String path) {
    try {
      return entry.sizeBytes == File(path).lengthSync();
    } on FileSystemException {
      return false;
    }
  }

  /// [item] playing the file the user chose, not its default version.
  Future<LibraryItem> _playing(
    LibraryItem item,
    String relPath,
    String path,
  ) async {
    if (item.versionCount < 2) return item;
    if (_library case final LibraryLists lists) {
      for (final v in await lists.versions(item.id)) {
        if (!v.filePath.replaceAll(r'\', '/').endsWith('/$relPath')) continue;
        return item.withFile(
          v.filePath,
          streamUri: v.streamUri,
          durationMs: v.durationMs,
          unplayable: v.unplayable,
          versionCount: 1,
        );
      }
    }
    return item.withFile(path, versionCount: 1);
  }
}

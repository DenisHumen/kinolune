// SPDX-License-Identifier: MPL-2.0
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Playlist files picked on a phone (BUG-511). The system hands the app a
/// copy in its cache, which it may clear at any time: the source would then
/// lose its list. The copy moves to a folder of the app that stays.
class PickedPlaylists {
  PickedPlaylists({Future<Directory> Function()? home, bool? copies})
    : _home = home ?? getApplicationSupportDirectory,
      copies = copies ?? (Platform.isAndroid || Platform.isIOS);

  static PickedPlaylists instance = PickedPlaylists();

  static const _folder = 'playlists';

  /// Whether a picked file is a copy: on a computer it is the file itself.
  final bool copies;
  final Future<Directory> Function() _home;

  /// The copy at [path], kept for good. A name of its own folder, so that two
  /// files of the same name do not take each other's place.
  Future<String> keep(String path) async {
    if (!copies || isKept(path)) return path;
    final home = Directory(p.join((await _home()).path, _folder));
    await home.create(recursive: true);
    final own = await home.createTemp('list-');
    return (await File(path).copy(p.join(own.path, p.basename(path)))).path;
  }

  /// Whether [path] is one [keep] made.
  bool isKept(String path) {
    if (!copies) return false;
    final own = p.dirname(path);
    return p.basename(own).startsWith('list-') &&
        p.basename(p.dirname(own)) == _folder;
  }

  /// What to show for [path]: the name says it, the app's folder does not.
  String shown(String path) => isKept(path) ? p.basename(path) : path;

  /// The source of [path] is gone.
  Future<void> forget(String path) async {
    if (!isKept(path)) return;
    try {
      await Directory(p.dirname(path)).delete(recursive: true);
    } on FileSystemException {
      // Gone already.
    }
  }
}

// SPDX-License-Identifier: MPL-2.0
//
// The AppImage this copy runs from (BUG-286).

import 'dart:io';

/// The AppImage file this copy was started from, or null.
///
/// `$APPIMAGE` alone proves nothing: every program started from another
/// AppImage (a terminal in an editor, a launcher) inherits that program's
/// variable, and the updater would write Kinolune over its file. Ours is
/// the one whose mounted folder (`$APPDIR`) holds our executable.
String? ownAppImage({Map<String, String>? environment, String? executable}) {
  final env = environment ?? Platform.environment;
  final image = env['APPIMAGE'] ?? '';
  final dir = env['APPDIR'] ?? '';
  if (image.isEmpty || dir.isEmpty) return null;
  final exe = _resolved(executable ?? Platform.resolvedExecutable);
  final root = _resolved(dir).replaceFirst(RegExp(r'/+$'), '');
  return root.isNotEmpty && exe.startsWith('$root/') ? image : null;
}

/// [path] without symbolic links (`/tmp` may be one).
String _resolved(String path) {
  try {
    return File(path).resolveSymbolicLinksSync();
  } on FileSystemException {
    return path;
  }
}

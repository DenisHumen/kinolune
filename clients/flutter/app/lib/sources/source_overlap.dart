// SPDX-License-Identifier: MPL-2.0
import 'source_manager.dart';

/// How a new source lies to one that is there already.
enum SourceOverlap {
  /// The same place, or a folder of it: all of it would be there twice.
  within,

  /// It holds the folder of the other one.
  around,
}

/// Sources whose address is a folder in a tree of folders.
const _trees = {
  SourceType.smb,
  SourceType.webdav,
  SourceType.nextcloud,
  SourceType.nfs,
  SourceType.sftp,
  SourceType.ftp,
};

/// Whether the same person at [address] of a server or a share finds what
/// [known] has in the library already (BUG-510). Null: two places, or not to
/// be told apart, as two cloud accounts without a name are. Folders of this
/// device are compared by their paths elsewhere.
SourceOverlap? networkOverlap(
  ManagedSource known, {
  required SourceType type,
  required String address,
  String? username,
  String? lanName,
  List<String> altAddresses = const [],
}) {
  if (type != known.type || type == SourceType.local) return null;
  final user = _user(type, username), knownUser = _user(type, known.username);
  if (user != knownUser) return null;
  if (const {
        SourceType.mega,
        SourceType.gdrive,
        SourceType.onedrive,
        SourceType.dropbox,
      }.contains(type) &&
      user.isEmpty) {
    return null;
  }
  final sameName =
      lanName != null &&
      lanName.isNotEmpty &&
      lanName.toLowerCase() == known.lanName?.toLowerCase();
  for (final a in [address, ...altAddresses]) {
    for (final b in [known.address, ...known.altAddresses]) {
      final x = _Place.of(type, a), y = _Place.of(type, b);
      if (x == null || y == null) {
        if (a.trim() == b.trim()) return SourceOverlap.within;
        continue;
      }
      if (x.server != y.server || x.host != y.host && !sameName) continue;
      if (x.query != y.query) continue;
      if (x.path == y.path) return SourceOverlap.within;
      if (!_trees.contains(type)) continue;
      if (x.path.startsWith('${y.path}/')) return SourceOverlap.within;
      if (y.path.startsWith('${x.path}/')) return SourceOverlap.around;
    }
  }
  return null;
}

/// SMB does not tell `Anna` from `anna`, nor a guest from nobody.
String _user(SourceType type, String? name) {
  final n = name?.trim() ?? '';
  return type == SourceType.smb ? n.toLowerCase() : n;
}

/// An address taken apart, written one way only.
class _Place {
  const _Place(this.server, this.host, this.path, this.query);

  static _Place? of(SourceType type, String address) {
    final Uri uri;
    final String path;
    try {
      uri = Uri.parse(address.trim());
      if (uri.host.isEmpty) return null;
      path = uri.pathSegments.where((s) => s.isNotEmpty).join('/');
    } on FormatException {
      return null;
    }
    final port = uri.hasPort ? uri.port : _ports[uri.scheme];
    return _Place(
      '${uri.scheme}:$port',
      uri.host.toLowerCase(),
      // The root is the start of every path.
      '/${type == SourceType.smb ? path.toLowerCase() : path}'.replaceFirst(
        RegExp(r'^/$'),
        '',
      ),
      uri.query,
    );
  }

  static const _ports = {
    'smb': 445,
    'http': 80,
    'https': 443,
    'ftp': 21,
    'ftps': 990,
    'sftp': 22,
    'nfs': 2049,
  };

  final String server;
  final String host;
  final String path;
  final String query;
}

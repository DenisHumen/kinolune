// SPDX-License-Identifier: MPL-2.0

// UI-085: which films, shows and episodes cannot be played while some
// sources do not answer: those all of whose files are there.

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show Int64List;

import 'library.dart';
import 'rust_library.dart';

/// A library that knows where the files of its titles are.
abstract interface class LibraryReach {
  /// Ids of the films, shows and episodes that only the sources [down]
  /// (library source ids) have.
  Future<Set<String>> unreachable(Set<String> down);
}

/// The reach of [library]: its own, the core's for [RustLibrary], else null.
LibraryReach? libraryReachOf(Library library) => switch (library) {
  final LibraryReach r => r,
  final RustLibrary r => _RustReach(r),
  _ => null,
};

class _RustReach implements LibraryReach {
  const _RustReach(this._library);

  final RustLibrary _library;

  @override
  Future<Set<String>> unreachable(Set<String> down) async {
    final ids = Int64List.fromList([for (final id in down) ?int.tryParse(id)]);
    if (ids.isEmpty) return const {};
    return (await _library.core.libraryUnreachable(down: ids)).toSet();
  }
}

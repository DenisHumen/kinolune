// SPDX-License-Identifier: MPL-2.0

// UI-085: which films, shows and episodes cannot be played while some
// sources do not answer: those all of whose files are there. BUG-476: what
// each source holds.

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

/// What of the library lies in one source: how many media files, recognized
/// or not, and the ids of its films and shows, those with copies elsewhere
/// too.
typedef SourceContents = ({int files, Set<String> titles});

/// A library that knows what each of its sources holds (BUG-476).
abstract interface class LibraryHoldings {
  /// By library source id.
  Future<Map<String, SourceContents>> sourceHoldings();
}

/// The holdings of [library]: its own, the core's for [RustLibrary], else
/// null.
LibraryHoldings? libraryHoldingsOf(Library library) => switch (library) {
  final LibraryHoldings h => h,
  final RustLibrary r => _RustHoldings(r),
  _ => null,
};

class _RustHoldings implements LibraryHoldings {
  const _RustHoldings(this._library);

  final RustLibrary _library;

  @override
  Future<Map<String, SourceContents>> sourceHoldings() async => {
    for (final h in await _library.core.librarySourceHoldings())
      '${h.sourceId}': (files: h.files, titles: h.titles.toSet()),
  };
}

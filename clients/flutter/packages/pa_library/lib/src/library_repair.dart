// SPDX-License-Identifier: MPL-2.0
//
// LIB-030: the library database was damaged and mended itself; the app says
// so once.

/// What a repair of the library database means for the user.
class LibraryRepaired {
  const LibraryRepaired({this.restoredFrom, this.userDataLost = false});

  /// The library went back to the copy made at this moment: marks and
  /// progress newer than it may be gone. Null when the file was rebuilt.
  final DateTime? restoredFrom;

  /// Some marks or progress could not be read and there was no copy.
  final bool userDataLost;
}

/// A library that mends its damaged database by itself.
abstract interface class LibraryRepairs {
  /// A repair happened while the library is open: [takeRepair] has it.
  Stream<void> get repairs;

  /// The last repair (also the one on open) nobody was told of; once.
  LibraryRepaired? takeRepair();
}

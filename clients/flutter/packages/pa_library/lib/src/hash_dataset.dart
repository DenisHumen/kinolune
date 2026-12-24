// SPDX-License-Identifier: MPL-2.0

/// META-022: the open dataset «file hash → ID» on this device.
library;

import 'dart:typed_data';

/// The file with the votes of this library.
class HashVotes {
  const HashVotes({
    required this.text,
    required this.files,
    required this.votes,
    required this.open,
  });

  final String text;

  /// Files of the library in it; 0 — nothing to send.
  final int files;

  /// Pairs that go out as votes: neither hash nor id can be read there.
  final int votes;

  /// Pairs in the open: enough people have voted for them already.
  final int open;
}

/// A library that can use the dataset and make votes for it.
abstract interface class LibraryHashDataset {
  /// Pairs in the loaded dataset; 0 — none is loaded.
  Future<int> hashDatasetLength();

  /// Replaces the loaded dataset, all or nothing; throws if [bytes] are not
  /// a dataset. Returns its pairs and the files of the library it decided.
  Future<({int records, int matched})> importHashDataset(Uint8List bytes);

  /// Forgets the loaded dataset; what it recognised stays.
  Future<void> clearHashDataset();

  /// Votes for the matches the user confirmed. Nothing is sent.
  Future<HashVotes> exportHashVotes();
}

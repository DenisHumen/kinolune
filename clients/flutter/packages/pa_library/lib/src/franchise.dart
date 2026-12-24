// SPDX-License-Identifier: MPL-2.0
// Дальше по франшизе (META-044): an anime told under several titles.

import 'models.dart';

/// The next title of a franchise.
class FranchiseNext {
  const FranchiseNext({required this.title, required this.play});

  /// The movie or the show.
  final LibraryItem title;

  /// What to play: the movie itself or an episode of the show.
  final LibraryItem play;
}

/// A library that knows which anime belong together (the core).
abstract interface class LibraryFranchises {
  /// What to watch after [itemId], a movie or the last episode of a show:
  /// the next unfinished title of its franchise by release date. Null while
  /// the show itself goes on, and without a franchise.
  Future<FranchiseNext?> franchiseNext(String itemId);
}

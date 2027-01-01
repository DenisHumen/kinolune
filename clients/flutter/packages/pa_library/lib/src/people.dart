// SPDX-License-Identifier: MPL-2.0

// People of the library (UI-087): the actors and the crew of its titles. What
// a person plays in is a query with [LibraryFilter.people].

/// A person by the name the metadata writes.
class LibraryPerson {
  const LibraryPerson({
    required this.name,
    this.photoUrl,
    this.titles = 0,
    this.acts = 0,
  });

  final String name;
  final String? photoUrl;

  /// Titles of the library with the person, as an actor or in the crew.
  final int titles;

  /// In how many of them the person acts.
  final int acts;

  @override
  bool operator ==(Object other) =>
      other is LibraryPerson &&
      other.name == name &&
      other.photoUrl == photoUrl &&
      other.titles == titles &&
      other.acts == acts;

  @override
  int get hashCode => Object.hash(name, photoUrl, titles, acts);

  @override
  String toString() => 'LibraryPerson($name, $titles)';
}

/// A library that knows its people.
abstract interface class LibraryPeople {
  /// People whose name has every word of [text] at the beginning of a word,
  /// best first; only those with a title the active profile may see.
  Future<List<LibraryPerson>> people(String text, {int limit = 20});
}

// SPDX-License-Identifier: MPL-2.0
//
// Genres in the language of the app (DSN-054). The library keeps a genre as
// its metadata wrote it: «Comedy» in an English file, «комедия» from a
// Russian answer. The common ones are shown in the language of the app; any
// other stays as it is. Only what is shown changes, never what is asked of
// the library.

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';

/// The names in one order, whatever the language.
List<String> _names(AppLocalizations l) => [
  l.genreAction,
  l.genreActionAdventure,
  l.genreAdventure,
  l.genreAnimation,
  l.genreBiography,
  l.genreComedy,
  l.genreCrime,
  l.genreDocumentary,
  l.genreDrama,
  l.genreFamily,
  l.genreFantasy,
  l.genreHistory,
  l.genreHorror,
  l.genreKids,
  l.genreMusic,
  l.genreMystery,
  l.genreNews,
  l.genreReality,
  l.genreRomance,
  l.genreScienceFiction,
  l.genreScienceFictionFantasy,
  l.genreShort,
  l.genreSoap,
  l.genreSport,
  l.genreTalk,
  l.genreThriller,
  l.genreTvMovie,
  l.genreWar,
  l.genreWarPolitics,
  l.genreWestern,
];

/// Place of a genre in [_names] by its name in any language of the app.
final Map<String, int> _places = {
  for (final code in const ['uk', 'ru', 'en'])
    for (final (i, name) in _names(
      lookupAppLocalizations(Locale(code)),
    ).indexed)
      name.toLowerCase(): i,
};

/// Other spellings the metadata uses.
const _also = {
  'sci-fi': 'science fiction',
  'action and adventure': 'action & adventure',
  'biopic': 'biography',
  'short film': 'short',
  'sports': 'sport',
};

/// [genre] as the app says it, or as it is when it is not a common one.
String genreName(AppLocalizations l, String genre) {
  final said = genre.trim().toLowerCase();
  final other = _also[said];
  // English has the word already, in another spelling.
  if (other != null && l.localeName.startsWith('en')) return genre;
  final at = _places[other ?? said];
  return at == null ? genre : _names(l)[at];
}

/// Letters that Unicode keeps apart from the rest of their alphabet, each
/// with the one it comes after.
const _after = {
  'ґ': 'г\uffff',
  'є': 'е\uffff',
  'ё': 'е\uffff',
  'і': 'и\ufffe',
  'ї': 'и\uffff',
};

/// What the [name] of a genre is sorted by: the order of the alphabet,
/// «Історія» before «Комедія».
String genreOrder(String name) => name.toLowerCase().replaceAllMapped(
  RegExp('[ґєёії]'),
  (m) => _after[m[0]]!,
);

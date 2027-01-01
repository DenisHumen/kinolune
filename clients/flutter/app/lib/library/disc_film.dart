// SPDX-License-Identifier: MPL-2.0
//
// PLAY-020: which film is on a disc. A disc says only the name of its volume
// (`THE_QUIET_ORBIT_DISC_1`), so the metadata provider is asked for it, and
// its answer is taken only when there is no doubt: one film is called exactly
// so. Two of the same name, a home video, a name every disc has: the disc
// keeps the name of its volume.

import 'dart:convert';

import '../integration/library.dart';

/// The film found for a disc.
class DiscFilm {
  const DiscFilm({required this.title, this.year, this.posterUrl});

  final String title;
  final int? year;
  final String? posterUrl;

  String encode() =>
      jsonEncode({'title': title, 'year': ?year, 'poster': ?posterUrl});

  static DiscFilm? decode(String text) {
    try {
      final j = jsonDecode(text);
      if (j case {'title': final String title} when title.isNotEmpty) {
        return DiscFilm(
          title: title,
          year: j['year'] as int?,
          posterUrl: j['poster'] as String?,
        );
      }
    } on Object {
      // Written by another version: asked anew.
    }
    return null;
  }
}

/// Asks the provider for films called [title].
typedef DiscLookup = Future<List<DiscFilm>> Function(String title, int? year);

/// Shorter than this a film is a home video or a collection of clips.
const _filmMs = 45 * 60 * 1000;

/// Names that programs give to every disc they write.
final _nobodys = RegExp(
  r'^(dvd|bd|blu ?ray|cd|disc|disk|movie|film|video|new|untitled|my disc|'
  r'dvd ?video|dvd ?rom|dvd ?volume|bdmv|bdrom|video ts|'
  r'logical volume id|volume|title|no name)$',
);

/// What a name carries besides the film.
final _tail = RegExp(
  r'\s+(disc|disk|dvd|bd|d|cd)\s*\d{1,2}$|'
  r'\s+(uhd|bd|br|bluray|blu ray|dvd|ntsc|pal|ws|fs|16x9|4x3|4k|r\d|3d|2d|'
  r'special edition|extended edition|directors cut|remastered)$',
);

/// What to ask for the volume [volume]; null: its name says nothing.
({String title, int? year})? discQuestion(String volume) {
  var name = _plain(volume.replaceAll('_', ' '));
  for (var m = _tail.firstMatch(name); m != null; m = _tail.firstMatch(name)) {
    name = name.substring(0, m.start);
  }
  int? year;
  if (RegExp(r'^(.+) ((?:19|20)\d\d)$').firstMatch(name) case final m?) {
    name = m[1]!;
    year = int.parse(m[2]!);
  }
  if (name.length < 3 ||
      _nobodys.hasMatch(name) ||
      RegExp(r'^[\d ]+$').hasMatch(name)) {
    return null;
  }
  return (title: name, year: year);
}

/// The one of [found] that is called exactly as the volume says; null when
/// there is none or more than one.
DiscFilm? theFilm(({String title, int? year}) asked, List<DiscFilm> found) {
  final same = {
    for (final f in found)
      if (_plain(f.title) == asked.title &&
          (asked.year == null || f.year == asked.year))
        (f.title, f.year): f,
  };
  return same.length == 1 ? same.values.single : null;
}

/// Whether the film of [disc] is worth a question.
bool asksForFilm(DriveDisc disc) => (disc.film?.durationMs ?? 0) >= _filmMs;

/// Words only, in small letters: volumes have no apostrophes and colons.
String _plain(String s) => s
    .toLowerCase()
    .replaceAll('ё', 'е')
    .replaceAll(RegExp("['’`.]"), '')
    .replaceAll('&', ' and ')
    .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
    .trim();

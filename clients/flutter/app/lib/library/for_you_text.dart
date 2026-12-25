// SPDX-License-Identifier: MPL-2.0
//
// The words of a reason of «Для вас сейчас» (DSN-018,
// docs/design/recommendations.md §7). The core proves the reason and gives
// codes; a whole sentence is one translation. A code without words says
// nothing: better no reason than an odd one.

import '../integration/library.dart';
import '../l10n/l10n.dart';

/// Why a title is offered; null when there is nothing to say.
String? forYouReasonText(AppLocalizations l, ForYouReason? r) {
  if (r == null) return null;
  final genre = _genre(l, r.genre);
  final name = r.name?.trim() ?? '';
  switch (r.kind) {
    case ForYouReasonKind.time:
      final part = r.dayPart;
      return genre == null || part == null ? null : _time(l, part, r, genre);
    case ForYouReasonKind.genre:
      return genre == null ? null : l.forYouReasonGenre(genre);
    case ForYouReasonKind.director:
      if (name.isEmpty || r.titles < 1) return null;
      return r.series
          ? l.forYouReasonDirectorTitles(r.titles, name)
          : l.forYouReasonDirector(r.titles, name);
    case ForYouReasonKind.actor:
      if (name.isEmpty || r.titles < 1) return null;
      return r.series
          ? l.forYouReasonActorTitles(r.titles, name)
          : l.forYouReasonActor(r.titles, name);
    case ForYouReasonKind.becauseOf:
      return name.isEmpty ? null : l.forYouReasonBecauseOf(name);
    case ForYouReasonKind.holiday:
      return switch (r.holiday) {
        'halloween' => l.forYouReasonHalloween,
        'valentine' => l.forYouReasonValentine,
        // No genre in the library speaks of the others yet.
        _ => null,
      };
    case ForYouReasonKind.longAgo:
      return l.forYouReasonLongAgo;
  }
}

String _time(
  AppLocalizations l,
  ForYouDayPart part,
  ForYouReason r,
  String genre,
) => switch ((part, r.days)) {
  (ForYouDayPart.morning, null) => l.forYouReasonMorning(genre),
  (ForYouDayPart.morning, ForYouDays.weekdays) => l.forYouReasonMorningWeekdays(
    genre,
  ),
  (ForYouDayPart.morning, ForYouDays.weekends) => l.forYouReasonMorningWeekends(
    genre,
  ),
  (ForYouDayPart.day, null) => l.forYouReasonDay(genre),
  (ForYouDayPart.day, ForYouDays.weekdays) => l.forYouReasonDayWeekdays(genre),
  (ForYouDayPart.day, ForYouDays.weekends) => l.forYouReasonDayWeekends(genre),
  (ForYouDayPart.evening, null) => l.forYouReasonEvening(genre),
  (ForYouDayPart.evening, ForYouDays.weekdays) => l.forYouReasonEveningWeekdays(
    genre,
  ),
  (ForYouDayPart.evening, ForYouDays.weekends) => l.forYouReasonEveningWeekends(
    genre,
  ),
  (ForYouDayPart.night, null) => l.forYouReasonNight(genre),
  (ForYouDayPart.night, ForYouDays.weekdays) => l.forYouReasonNightWeekdays(
    genre,
  ),
  (ForYouDayPart.night, ForYouDays.weekends) => l.forYouReasonNightWeekends(
    genre,
  ),
};

/// The genre as the object of «watch»; null for one without a word.
String? _genre(AppLocalizations l, String? code) => switch (code) {
  'comedy' => l.forYouGenreComedy,
  'drama' => l.forYouGenreDrama,
  'action' => l.forYouGenreAction,
  'thriller' => l.forYouGenreThriller,
  'mystery' => l.forYouGenreMystery,
  'crime' => l.forYouGenreCrime,
  'science_fiction' => l.forYouGenreScienceFiction,
  'fantasy' => l.forYouGenreFantasy,
  'horror' => l.forYouGenreHorror,
  'romance' => l.forYouGenreRomance,
  'animation' => l.forYouGenreAnimation,
  'family' => l.forYouGenreFamily,
  'documentary' => l.forYouGenreDocumentary,
  'history' => l.forYouGenreHistory,
  'war' => l.forYouGenreWar,
  'western' => l.forYouGenreWestern,
  'adventure' => l.forYouGenreAdventure,
  'music' => l.forYouGenreMusic,
  _ => null,
};

// SPDX-License-Identifier: MPL-2.0
//
// DSN-018: the sentences of the reasons in the three languages, and that a
// code without words says nothing.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/library/for_you_text.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  String? say(String language, ForYouReason r) =>
      forYouReasonText(lookupAppLocalizations(Locale(language)), r);

  void check(ForYouReason r, String ru, String uk, String en) {
    expect(say('ru', r), ru);
    expect(say('uk', r), uk);
    expect(say('en', r), en);
  }

  test('the time of the day', () {
    check(
      const ForYouReason(
        ForYouReasonKind.time,
        genre: 'science_fiction',
        dayPart: ForYouDayPart.evening,
      ),
      'По вечерам вы часто смотрите фантастику',
      'Вечорами ви часто дивитеся фантастику',
      'You often watch science fiction in the evening',
    );
    check(
      const ForYouReason(
        ForYouReasonKind.time,
        genre: 'animation',
        dayPart: ForYouDayPart.morning,
        days: ForYouDays.weekends,
      ),
      'В выходные утром вы часто смотрите мультфильмы',
      'У вихідні вранці ви часто дивитеся мультфільми',
      'You often watch animation on weekend mornings',
    );
  });

  test('people are counted', () {
    check(
      const ForYouReason(
        ForYouReasonKind.director,
        name: 'Agnes Varda',
        titles: 5,
      ),
      'Вы досмотрели 5 фильмов, где режиссёр — Agnes Varda',
      'Ви додивилися 5 фільмів, де режисер — Agnes Varda',
      'You finished 5 films directed by Agnes Varda',
    );
    check(
      const ForYouReason(
        ForYouReasonKind.actor,
        name: 'Agnes Varda',
        titles: 2,
        series: true,
      ),
      'Вы досмотрели 2 названия, где играет Agnes Varda',
      'Ви додивилися 2 назви, де грає Agnes Varda',
      'You finished 2 titles with Agnes Varda',
    );
  });

  test('every part of the day, kind of days and genre has its words', () {
    const genres = [
      'comedy', 'drama', 'action', 'thriller', 'mystery', 'crime', //
      'science_fiction', 'fantasy', 'horror', 'romance', 'animation',
      'family', 'documentary', 'history', 'war', 'western', 'adventure',
      'music',
    ];
    for (final language in ['ru', 'uk', 'en']) {
      final said = <String>{};
      for (final part in ForYouDayPart.values) {
        for (final days in [null, ...ForYouDays.values]) {
          for (final genre in genres) {
            said.add(
              say(
                language,
                ForYouReason(
                  ForYouReasonKind.time,
                  genre: genre,
                  dayPart: part,
                  days: days,
                ),
              )!,
            );
          }
        }
      }
      expect(said, hasLength(4 * 3 * genres.length), reason: language);
    }
  });

  test('without words nothing is said', () {
    for (final r in const [
      ForYouReason(ForYouReasonKind.genre, genre: 'erotica'),
      ForYouReason(ForYouReasonKind.genre),
      ForYouReason(ForYouReasonKind.time, genre: 'comedy'),
      ForYouReason(ForYouReasonKind.holiday, holiday: 'thanksgiving'),
      ForYouReason(ForYouReasonKind.becauseOf, name: ' '),
      ForYouReason(ForYouReasonKind.director, titles: 3),
    ]) {
      expect(say('ru', r), isNull);
    }
  });
}

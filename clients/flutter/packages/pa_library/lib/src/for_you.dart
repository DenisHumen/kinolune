// SPDX-License-Identifier: MPL-2.0
//
// «Для вас сейчас» (DSN-018, docs/design/recommendations.md): what the
// active profile watches on this device, the row made from it and why.
// Everything stays on the device: the core keeps it in a file of its own.

import 'package:pa_core/pa_core.dart'
    show CoreForYouReason, CoreForYouReasonKind;

import 'models.dart';

/// What a reason says.
enum ForYouReasonKind {
  /// Often watches [ForYouReason.genre] in this part of the day.
  time,

  /// Often watches the genre.
  genre,

  /// Finished [ForYouReason.titles] titles directed by [ForYouReason.name].
  director,

  /// Finished titles with the actor.
  actor,

  /// Finished the title in [ForYouReason.name].
  becauseOf,

  /// The genre suits [ForYouReason.holiday].
  holiday,

  /// Began it long ago and did not finish.
  longAgo,
}

enum ForYouDayPart { morning, day, evening, night }

/// Which days a habit is about, when it is not all of them.
enum ForYouDays { weekdays, weekends }

/// A reason the journal of this device proves; the app has the words.
class ForYouReason {
  const ForYouReason(
    this.kind, {
    this.genre,
    this.dayPart,
    this.days,
    this.holiday,
    this.name,
    this.titles = 0,
    this.series = false,
    this.about = const [],
  });

  final ForYouReasonKind kind;

  /// `comedy`, `science_fiction`…: a key, not a word.
  final String? genre;
  final ForYouDayPart? dayPart;
  final ForYouDays? days;

  /// `halloween`, `valentine`…
  final String? holiday;

  /// A person or a title.
  final String? name;

  /// How many titles with the person were finished.
  final int titles;

  /// There is a show among them.
  final bool series;

  /// Items it speaks of. If one of them may no longer be seen (it became
  /// personal media), the reason must not be shown either.
  final List<String> about;

  /// Two reasons that say the same are the same, whatever is behind them.
  @override
  bool operator ==(Object other) =>
      other is ForYouReason &&
      other.kind == kind &&
      other.genre == genre &&
      other.dayPart == dayPart &&
      other.days == days &&
      other.holiday == holiday &&
      other.name == name &&
      other.titles == titles &&
      other.series == series;

  @override
  int get hashCode =>
      Object.hash(kind, genre, dayPart, days, holiday, name, titles, series);

  // Without the name: a log must not say what somebody watched.
  @override
  String toString() => 'ForYouReason(${kind.name})';
}

/// A card of the row.
class ForYouItem {
  const ForYouItem(this.item, [this.reason]);

  final LibraryItem item;

  /// Null when nothing is proven.
  final ForYouReason? reason;
}

/// The row; [items] empty: there is no row.
class ForYouRow {
  const ForYouRow({this.items = const [], this.reason});

  final List<ForYouItem> items;

  /// Holds for at least half of the cards: the line under the heading.
  final ForYouReason? reason;
}

/// What is remembered of the active profile.
class RecommendationsState {
  const RecommendationsState({this.viewings = 0, this.since, this.hidden = 0});

  final int viewings;
  final DateTime? since;

  /// Titles marked «Не интересно».
  final int hidden;
}

/// A library that studies what is watched here (the core).
abstract interface class LibraryForYou {
  /// «Учитывать мои просмотры» of the active profile. On start and after
  /// every change of the profile: until then nothing is written and
  /// [forYou] is empty.
  Future<void> setRecommendations({required bool enabled});

  /// [itemId] starts to play at [position]. The number for the calls below,
  /// null when it is not recorded (switched off, personal media, a file
  /// outside the library).
  Future<int?> watchBegin(String itemId, Duration position, {DateTime? at});

  /// Where a play is; as often as the player tells. False: it is not
  /// recorded (any more).
  Future<bool> watchReport(
    int id,
    Duration position,
    Duration duration, {
    DateTime? at,
  });

  /// The player was closed.
  Future<void> watchEnd(
    int id,
    Duration position,
    Duration duration, {
    DateTime? at,
  });

  /// A player outside the app (Media3) tells after a crash of the app how
  /// far [itemId] came. False: it was not being recorded.
  Future<bool> watchRecover(
    String itemId,
    Duration position,
    Duration duration, {
    DateTime? at,
  });

  /// The row for now, or for [at]; [language] (`ru`) has its holidays.
  Future<ForYouRow> forYou({
    required String language,
    int limit = 12,
    DateTime? at,
  });

  /// These cards were on the screen; counted once a day.
  Future<void> forYouShown(List<String> itemIds, {DateTime? at});

  /// «Не интересно»; with [similar] «Меньше похожего».
  Future<bool> notInterested(String itemId, {bool similar = false});

  /// «Отменить»: as if the mark had never been.
  Future<bool> interestedAgain(String itemId);

  /// «Вернуть все»: how many titles came back. A supervised profile needs a
  /// parent session (a right parent PIN) or its [parentToken]; without one
  /// [ProfileAccessDenied].
  Future<int> interestedAgainAll({String? parentToken});

  /// What is remembered, switched on or not.
  Future<RecommendationsState> recommendationsState();

  /// «Очистить историю подборок». Guarded like [interestedAgainAll].
  Future<void> clearRecommendations({String? parentToken});
}

/// A reason of the core.
ForYouReason? forYouReasonOf(CoreForYouReason? r) => r == null
    ? null
    : ForYouReason(
        switch (r.kind) {
          CoreForYouReasonKind.time => ForYouReasonKind.time,
          CoreForYouReasonKind.genre => ForYouReasonKind.genre,
          CoreForYouReasonKind.director => ForYouReasonKind.director,
          CoreForYouReasonKind.actor => ForYouReasonKind.actor,
          CoreForYouReasonKind.becauseOf => ForYouReasonKind.becauseOf,
          CoreForYouReasonKind.holiday => ForYouReasonKind.holiday,
          CoreForYouReasonKind.longAgo => ForYouReasonKind.longAgo,
        },
        genre: r.genre,
        dayPart: ForYouDayPart.values.asNameMap()[r.dayPart],
        days: ForYouDays.values.asNameMap()[r.days],
        holiday: r.holiday,
        name: r.name,
        titles: r.titles,
        series: r.series,
        about: r.about,
      );

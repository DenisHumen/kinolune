// SPDX-License-Identifier: MPL-2.0
//
// Marks of the wall of posters (DSN-066, docs/design/tv-mode.md 10.2): every
// order has its own, so «Go to…» and the rewind keys work in all of them.

import 'package:intl/intl.dart' show DateFormat, toBeginningOfSentenceCase;

import '../../integration/library.dart';
import '../../l10n/l10n.dart';
import '../../widgets/format.dart' show formatSpan;

/// Where a stretch of the wall begins.
class TvMark {
  const TvMark(this.label, this.offset);

  final String label;
  final int offset;
}

/// The marks of [items], which stand in the order of [field]. [values]: what
/// an item does not say itself, by its id — when it was watched, its stars.
/// Never watched and not rated are marks of their own at the end; a title
/// without another value has no mark. With the watched ones last a mark leads to its first title.
List<TvMark> tvMarks(
  AppLocalizations l,
  SortField field,
  List<LibraryItem> items,
  DateTime now, {
  Map<String, int> values = const {},
}) {
  final String? Function(LibraryItem) name = switch (field) {
    SortField.year => (i) => i.year?.toString(),
    SortField.added => (i) => _added(l, i.addedAt, now),
    SortField.duration => (i) => _length(l, i.durationMs),
    SortField.lastWatched => (i) => switch (values[i.id]) {
      final at? => _month(l, DateTime.fromMillisecondsSinceEpoch(at), now),
      null => l.tvJumpNeverWatched,
    },
    SortField.userRating => (i) => switch (values[i.id]) {
      final stars? => '$stars',
      null => l.personalUnrated,
    },
    // The letters come from the index of the library.
    SortField.title => (_) => null,
  };
  final seen = <String>{};
  return [
    for (final (n, i) in items.indexed)
      if (name(i) case final label? when seen.add(label)) TvMark(label, n),
  ];
}

/// The month; the last seven days are a week of their own.
String? _added(AppLocalizations l, DateTime? at, DateTime now) {
  if (at == null) return null;
  if (now.difference(at) < const Duration(days: 7)) return l.libraryThisWeek;
  return _month(l, at, now);
}

String _month(AppLocalizations l, DateTime at, DateTime now) {
  final day = at.toLocal();
  final month = day.year == now.year
      ? DateFormat('LLLL', l.localeName)
      : DateFormat('LLLL yyyy', l.localeName);
  return toBeginningOfSentenceCase(month.format(day));
}

/// Half an hour each.
String? _length(AppLocalizations l, int? ms) {
  if (ms == null || ms <= 0) return null;
  const half = 30 * 60 * 1000;
  final n = ms ~/ half;
  return n == 0
      ? '< ${formatSpan(l, half)}'
      : '${formatSpan(l, n * half)} – ${formatSpan(l, (n + 1) * half)}';
}

/// The stretch the title at [index] stands in.
TvMark? tvMarkAt(List<TvMark> marks, int index) {
  TvMark? at;
  for (final m in marks) {
    if (m.offset <= index && (at == null || m.offset > at.offset)) at = m;
  }
  return at;
}

/// The mark [step] stretches away from the title at [index]: back goes to
/// the beginning of its own stretch first.
TvMark? tvMarkFrom(List<TvMark> marks, int index, int step) {
  final sorted = [...marks]..sort((a, b) => a.offset.compareTo(b.offset));
  return step > 0
      ? sorted.where((m) => m.offset > index).firstOrNull
      : sorted.where((m) => m.offset < index).lastOrNull;
}

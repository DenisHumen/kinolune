// SPDX-License-Identifier: MPL-2.0
//
// The demo library with the journal of «Для вас сейчас» (DSN-018): it keeps
// the calls of the app and offers its own films with the reasons a test
// gives. The rules of the core are tested in core/crates/pa-catalog.

import 'dart:async';

import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';

const eveningComedies = ForYouReason(
  ForYouReasonKind.time,
  genre: 'comedy',
  dayPart: ForYouDayPart.evening,
);

class ForYouLibrary extends FakeLibrary implements LibraryForYou {
  ForYouLibrary() : super.demo(scanStepDelay: Duration.zero);

  /// Every call that writes or switches, in order.
  final calls = <String>[];
  bool on = false;

  /// Titles on offer, best first; null: the movies without progress.
  List<LibraryItem>? offered;

  /// By place: the reason of a card.
  Map<int, ForYouReason> reasons = {
    0: const ForYouReason(
      ForYouReasonKind.director,
      name: 'Agnes Varda',
      titles: 3,
    ),
    2: const ForYouReason(ForYouReasonKind.becauseOf, name: 'Tin Moon'),
  };
  ForYouReason? common = eveningComedies;

  /// What the row waits for: a large library.
  Completer<void>? slow;
  int counted = 0;

  /// What the switch waits for: a core that is busy.
  Completer<void>? switching;
  bool fail = false;

  final hidden = <String>{};
  int viewings = 42;
  int _plays = 0;

  @override
  Future<void> setRecommendations({required bool enabled}) async {
    await switching?.future;
    calls.add('on $enabled');
    on = enabled;
  }

  @override
  Future<int?> watchBegin(String itemId, Duration position, {DateTime? at}) =>
      _begin(itemId, position);

  Future<int?> _begin(String itemId, Duration position) async {
    if (!on) return null;
    calls.add('begin $itemId ${position.inSeconds}');
    return ++_plays;
  }

  @override
  Future<bool> watchReport(
    int id,
    Duration position,
    Duration duration, {
    DateTime? at,
  }) async {
    calls.add('report $id ${position.inSeconds}');
    return on;
  }

  @override
  Future<void> watchEnd(
    int id,
    Duration position,
    Duration duration, {
    DateTime? at,
  }) async => calls.add('end $id ${position.inSeconds}');

  @override
  Future<bool> watchRecover(
    String itemId,
    Duration position,
    Duration duration, {
    DateTime? at,
  }) async {
    calls.add('recover $itemId ${position.inSeconds}');
    return on;
  }

  @override
  Future<ForYouRow> forYou({
    required String language,
    int limit = 12,
    DateTime? at,
  }) async {
    counted++;
    await slow?.future;
    if (fail) throw StateError('no row');
    if (!on) return const ForYouRow();
    final all =
        offered ??
        [
          for (final m in await movies().first)
            if (await progress(m.id) == null) m,
        ];
    final items = [
      for (final (i, m) in all.indexed)
        if (!hidden.contains(m.id)) ForYouItem(m, reasons[i]),
    ];
    return ForYouRow(items: items.take(limit).toList(), reason: common);
  }

  @override
  Future<void> forYouShown(List<String> itemIds, {DateTime? at}) async =>
      calls.add('shown ${itemIds.length}');

  @override
  Future<bool> notInterested(String itemId, {bool similar = false}) async {
    if (!on) return false;
    calls.add('${similar ? 'less like' : 'hide'} $itemId');
    return hidden.add(itemId);
  }

  @override
  Future<bool> interestedAgain(String itemId) async {
    calls.add('back $itemId');
    return hidden.remove(itemId);
  }

  @override
  Future<int> interestedAgainAll({String? parentToken}) async {
    calls.add('back all');
    final n = hidden.length;
    hidden.clear();
    return n;
  }

  @override
  Future<RecommendationsState> recommendationsState() async =>
      RecommendationsState(
        viewings: viewings,
        since: viewings == 0 ? null : DateTime(2026, 10, 3),
        hidden: hidden.length,
      );

  @override
  Future<void> clearRecommendations({String? parentToken}) async {
    if (fail) throw StateError('not cleared');
    calls.add('clear');
    hidden.clear();
    viewings = 0;
    offered = const [];
  }
}

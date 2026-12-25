// SPDX-License-Identifier: MPL-2.0
//
// DSN-018: the switch of each profile, when the row of Home may change and
// what «Не интересно» does to it.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/library/for_you.dart';
import 'package:kinolune/services/preferences.dart';

import 'support/fake_for_you.dart';

void main() {
  late ForYouLibrary library;
  late MemoryPreferences prefs;
  late ForYouController forYou;
  var profile = 'default';
  var now = DateTime(2026, 12, 25, 20);

  setUp(() {
    library = ForYouLibrary();
    prefs = MemoryPreferences();
    profile = 'default';
    now = DateTime(2026, 12, 25, 20);
    forYou = ForYouController(
      library,
      preferences: prefs,
      profile: () => profile,
      language: () => 'ru',
      clock: () => now,
    );
  });

  List<String> ids() => [for (final i in forYou.row.items) i.item.id];

  test('on by default; each profile has its own switch', () async {
    await forYou.load();
    expect(library.on, isTrue);
    await pumpEventQueue();
    expect(ids(), isNotEmpty);

    await forYou.setEnabled(false);
    expect(library.on, isFalse);
    expect(ids(), isEmpty);
    expect(prefs.values['recommendations_enabled_default'], 'false');

    profile = 'other';
    await forYou.load();
    expect(forYou.enabled.value, isTrue);
    expect(library.on, isTrue);
    profile = 'default';
    await forYou.load();
    expect(library.on, isFalse);
    await pumpEventQueue();
    expect(ids(), isEmpty);
  });

  test('the old common switch is where a profile starts from', () async {
    prefs.values[Preferences.recommendationsEnabled] = 'false';
    await forYou.load();
    expect(library.on, isFalse);
    await forYou.setEnabled(true);
    await forYou.load();
    expect(library.on, isTrue);
  });

  test('the row of the old profile never meets the new one', () async {
    await forYou.load();
    await pumpEventQueue();
    // Asked for by the old profile, answered after the change.
    final slow = library.slow = Completer();
    unawaited(forYou.refresh());
    await pumpEventQueue();
    forYou.leave();
    expect(ids(), isEmpty);
    library.on = false; // the core stops with the old profile
    slow.complete();
    await pumpEventQueue();
    expect(ids(), isEmpty);
  });

  test('a new row waits until nobody looks', () async {
    await forYou.load();
    await pumpEventQueue();
    final before = ids();
    var free = false;
    forYou.mayChange = ({required bool sameHeight}) => free;

    now = now.add(const Duration(hours: 3)); // the night
    library.offered = (await library.movies().first).reversed.toList();
    forYou.opened();
    await pumpEventQueue();
    expect(ids(), before);
    free = true;
    forYou.closed();
    expect(ids(), isNot(before));
  });

  test('opened again in the same evening it is the same row', () async {
    await forYou.load();
    await pumpEventQueue();
    final counted = library.counted;
    forYou.opened();
    await pumpEventQueue();
    expect(library.counted, counted);
    forYou
      ..changed()
      ..opened();
    await pumpEventQueue();
    expect(library.counted, counted + 1);
  });

  test('the card goes, the next one comes to the end, undo restores', () async {
    library.offered = (await library.movies().first).take(14).toList();
    await forYou.load();
    await pumpEventQueue();
    final before = ids();
    expect(before, hasLength(ForYouController.cards));

    final gone = await forYou.dismiss(forYou.row.items[2].item);
    await pumpEventQueue();
    expect(gone!.index, 2);
    expect(ids().take(11), [...before]..removeAt(2));
    expect(ids().last, library.offered![12].id);

    await forYou.undo(gone);
    expect(ids(), before);
    expect(library.hidden, isEmpty);
  });

  test('«Меньше похожего» is another mark', () async {
    await forYou.load();
    await pumpEventQueue();
    final id = ids().first;
    await forYou.dismiss(forYou.row.items.first.item, similar: true);
    expect(library.calls, contains('less like $id'));
  });

  test('a card is counted as seen once a day', () async {
    await forYou.load();
    library.calls.clear();
    await forYou.seen(['a', 'b']);
    await forYou.seen(['b', 'c']);
    now = now.add(const Duration(hours: 8)); // 04:00 is the same evening
    await forYou.seen(['a']);
    now = now.add(const Duration(hours: 2));
    await forYou.seen(['a']);
    expect(library.calls, ['shown 2', 'shown 1', 'shown 1']);
  });

  test('an error leaves Home without a row, not without Home', () async {
    library.fail = true;
    await forYou.load();
    await pumpEventQueue();
    expect(ids(), isEmpty);
    library.fail = false;
    forYou.opened();
    await pumpEventQueue();
    expect(ids(), isNotEmpty);
  });
}

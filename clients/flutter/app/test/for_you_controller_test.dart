// SPDX-License-Identifier: MPL-2.0
//
// DSN-018: the switch of each profile, when the row of Home may change and
// what «Не интересно» does to it.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/features/music/scrobbling.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/library/for_you.dart';
import 'package:kinolune/profiles/profile_controller.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';

import 'support/fake_for_you.dart';
import 'support/test_app.dart';

/// A full disk, a damaged file.
class _Preferences extends MemoryPreferences {
  bool full = false, locked = false;

  @override
  Future<String?> read(String key) =>
      locked ? Future.error(StateError('gone')) : super.read(key);

  @override
  Future<void> write(String key, String? value) =>
      full ? Future.error(StateError('full')) : super.write(key, value);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ForYouLibrary library;
  late _Preferences prefs;
  late ForYouController forYou;
  var profile = 'default';
  var now = DateTime(2026, 12, 25, 20);

  setUp(() {
    library = ForYouLibrary();
    prefs = _Preferences();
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
    // The core still answers for the old profile.
    slow.complete();
    await pumpEventQueue();
    expect(ids(), isEmpty);
    unawaited(forYou.refresh());
    await pumpEventQueue();
    expect(ids(), isEmpty);
    await forYou.load();
    await pumpEventQueue();
    expect(ids(), isNotEmpty);
  });

  test(
    'a film on the TV does not go into the journal of the next one',
    () async {
      await forYou.load();
      await forYou.setEnabled(false);
      final cast = forYou.recorder()..report('secret', 1000, 90000);
      forYou.leave();
      profile = 'other';
      await forYou.load();
      library.calls.clear();
      cast
        ..report('secret', 2000, 90000)
        ..report('next', 1000, 90000);
      await cast.close();
      expect(library.calls, isEmpty);
      // What the new one watches is recorded.
      final own = forYou.recorder()..report('own', 1000, 90000);
      await own.close();
      expect(library.calls.first, 'begin own 1');
    },
  );

  test('switched on in the middle of a film: not that one', () async {
    await forYou.load();
    await forYou.setEnabled(false);
    final r = forYou.recorder()..report('a', 1000, 90000);
    await forYou.setEnabled(true);
    library.calls.clear();
    r.report('a', 2000, 90000);
    expect(library.calls, isEmpty);
    r.report('b', 1000, 90000);
    await r.close();
    expect(library.calls.first, 'begin b 1');
  });

  test('a choice that cannot be kept holds all the same', () async {
    await forYou.load();
    prefs.full = true;
    await expectLater(forYou.setEnabled(false), throwsStateError);
    expect(forYou.enabled.value, isFalse);
    expect(library.on, isFalse);
  });

  test('a choice that cannot be read: nothing is recorded', () async {
    prefs.locked = true;
    await forYou.load();
    expect(library.on, isFalse);
    expect(forYou.enabled.value, isFalse);
  });

  test('what became personal is not named, even in a row in sight', () async {
    library
      ..common = const ForYouReason(
        ForYouReasonKind.director,
        name: 'Somebody',
        titles: 2,
        about: ['private', 'b'],
      )
      ..reasons = const {
        1: ForYouReason(
          ForYouReasonKind.becauseOf,
          name: 'Tin Moon',
          about: ['private'],
        ),
        2: ForYouReason(
          ForYouReasonKind.becauseOf,
          name: 'Another',
          about: ['b'],
        ),
      };
    await forYou.load();
    await pumpEventQueue();
    final before = ids();
    forYou.mayChange = ({required bool sameHeight}) => false;
    await forYou.prune(
      (_, _) async => false,
      hidden: (id) async => id == 'private',
    );
    expect(ids(), before, reason: 'no card moves');
    expect(forYou.row.reason, isNull);
    expect(forYou.row.items[1].reason, isNull);
    expect(forYou.row.items[2].reason?.name, 'Another');
  });

  test('a slow start counts the row once', () async {
    final slow = library.slow = Completer();
    await forYou.load();
    forYou.opened();
    await pumpEventQueue();
    slow.complete();
    await pumpEventQueue();
    expect(library.counted, 1);
    expect(ids(), isNotEmpty);
  });

  test('a film that ended while the row was counted is counted', () async {
    final slow = library.slow = Completer();
    await forYou.load();
    await pumpEventQueue();
    final r = forYou.recorder()..report('a', 1000, 90000);
    await r.close();
    slow.complete();
    await pumpEventQueue();
    expect(library.counted, 2);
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

  test('nothing of the next profile waits for a busy core', () async {
    final keys = MemorySecureStore()
      ..values[scrobbleAccountsKey('default')] = '{"lastfmSession":"alex"}';
    final s = await demoServices(
      library: library,
      profiles: FakeProfiles.demo(),
      secureStore: keys,
      scrobbleBackend: _Scrobbles(),
    );
    await s.scrobbling.load();
    expect(s.scrobbling.accounts.lastfmSession, 'alex');
    // What the player tells while the core does not answer goes to nobody.
    final busy = library.switching = Completer();
    final mia = s.profileControl.all.firstWhere((p) => p.isKid);
    expect(await s.profileControl.switchTo(mia), PinCheck.ok);
    expect(s.scrobbling.accounts.lastfmSession, isNull);
    busy.complete();
    await pumpEventQueue();
    expect(library.on, isTrue);
    s.dispose();
  });
}

class _Scrobbles extends Fake implements ScrobbleBackend {
  @override
  bool get hasProjectLastfmKey => true;

  @override
  Future<ScrobbleStatus> configure({
    String? lastfmSessionKey,
    String? lastfmApiKey,
    String? lastfmSecret,
    String? listenbrainzToken,
  }) async => const ScrobbleStatus();

  @override
  Future<void> stopped() async {}
}

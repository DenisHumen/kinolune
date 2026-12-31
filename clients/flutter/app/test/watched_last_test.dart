// SPDX-License-Identifier: MPL-2.0
//
// «Просмотренное в конце списка» (UI-069): the switch in Settings →
// Interface → «Оформление» on a phone, a computer and a TV (off by default,
// kept, goes to new devices of the profile), and the section grid listing
// fully watched titles last under any sort. The order itself comes from the
// core (`core/crates/pa-catalog/tests/queries.rs`); here the in-memory
// queries answer the same way.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/library/library_queries.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sync/new_device_setup.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

final _now = DateTime(2026, 12, 9, 12);

LibraryItem _movie(String id, String title, int year) => LibraryItem(
  id: id,
  kind: ItemKind.movie,
  title: title,
  year: year,
  filePath: '/media/Movies/$title.mkv',
  durationMs: 100 * 60000,
  addedAt: _now.subtract(const Duration(days: 90)),
);

final _items = [
  _movie('m-alpha', 'Alpha Station', 1995),
  _movie('m-bravo', 'Bravo Run', 2005),
  _movie('m-charlie', 'Charlie Game', 2012),
  _movie('m-delta', 'Delta Blues', 2021),
];

Progress _seen(String id) => Progress(
  itemId: id,
  positionMs: 100 * 60000,
  durationMs: 100 * 60000,
  updatedAt: _now,
  watched: true,
);

/// Alpha and Charlie watched, Bravo started, Delta not started.
final _progress = [
  _seen('m-alpha'),
  _seen('m-charlie'),
  Progress(
    itemId: 'm-bravo',
    positionMs: 40 * 60000,
    durationMs: 100 * 60000,
    updatedAt: _now,
  ),
];

Future<AppServices> _services({Preferences? preferences}) async {
  final lib = FakeLibrary.items(_items, progress: _progress);
  final s = AppServices(
    library: lib,
    secureStore: MemorySecureStore(),
    preferences: preferences,
    playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    queries: MemoryLibraryQueries(
      lib,
      supportsFilters: true,
      badgeSource: lib.badges,
    ),
    clock: () => _now,
  );
  await s.init();
  await s.setLocale(const Locale('ru'));
  return s;
}

/// The caption of an item in the grid, not the title in its artwork.
Finder _title(String s) => find.byWidgetPredicate(
  (w) =>
      w is Text &&
      w.data == s &&
      (w.maxLines == 1 || w.maxLines == 2) &&
      w.key != const ValueKey('title-banner-name'),
  description: 'title "$s"',
);

/// Titles on screen in reading order.
List<String> _order(WidgetTester t) {
  final shown =
      [
        for (final i in _items)
          if (_title(i.title).evaluate().isNotEmpty)
            (i.title, t.getTopLeft(_title(i.title).first)),
      ]..sort((a, b) {
        final dy = a.$2.dy.compareTo(b.$2.dy);
        return dy != 0 ? dy : a.$2.dx.compareTo(b.$2.dx);
      });
  return [for (final (title, _) in shown) title];
}

void main() {
  test('titles sort as in the core (BUG-621)', () {
    // l10n-ignore-start
    const order = [
      '12 Monkeys',
      'The Birds',
      'Charade',
      'Part 2',
      'Part 10',
      'Білий',
      'Бор',
      'Гурт',
      'Ґанок',
      'Ёлки',
      'Ємність',
      'Жага',
      'Ирій',
      'Ігри',
      'Їжак',
      'Йод',
      'Яблуко',
    ];
    // l10n-ignore-end
    final sorted = [...order.reversed]
      ..sort((a, b) => titleSortKey(a).compareTo(titleSortKey(b)));
    expect(sorted, order);
    expect(order.map(indexLetter).join(), '#BCPPББГҐЕЄЖИІЇЙЯ'); // l10n-ignore
    expect(titleSortKey('A'), 'a');
  });

  test('files and folders keep their articles (BUG-622)', () {
    // l10n-ignore-start
    const order = ['Episode 2', 'Episode 10', 'The Birds', 'Кіно', 'океан'];
    // l10n-ignore-end
    expect([...order.reversed]..sort(compareNames), order);
  });

  test('in memory: watched last under every sort, groups keep the order', () {
    final badges = {
      'm-alpha': const ItemBadge(WatchState.watched),
      'm-charlie': const ItemBadge(WatchState.watched),
      'm-bravo': const ItemBadge(WatchState.inProgress),
    };
    final watched = {'m-alpha', 'm-charlie'};
    for (final field in SortField.values) {
      for (final descending in [false, true]) {
        final q = LibraryQuery(
          ItemKind.movie,
          sort: LibrarySort(field: field, descending: descending),
        );
        final plain = applyQuery(q, _items, badges);
        final last = applyQuery(q.withWatchedLast(true), _items, badges);
        expect(last, [
          ...plain.where((i) => !watched.contains(i.id)),
          ...plain.where((i) => watched.contains(i.id)),
        ], reason: '$field descending=$descending');
      }
    }
    // A letter jumps to its first title in the grouped list.
    final byTitle = applyQuery(
      const LibraryQuery(ItemKind.movie),
      _items,
      badges,
    );
    final grouped = applyQuery(
      const LibraryQuery(ItemKind.movie, watchedLast: true),
      _items,
      badges,
    );
    expect(
      [
        for (final e in regroupedAlphabet(alphabetOf(byTitle), grouped))
          (e.letter, e.offset),
      ],
      [('A', 2), ('B', 0), ('C', 3), ('D', 1)],
    );
  });

  for (final (name, ff, size) in [
    ('phone', FormFactor.phone, const Size(390, 844)),
    ('desktop', FormFactor.desktop, const Size(1440, 900)),
    ('tv', FormFactor.tv, const Size(1920, 1080)),
  ]) {
    testWidgets('$name: the switch is off, turns on, is kept and synced', (
      t,
    ) async {
      final prefs = MemoryPreferences();
      final s = await _services(preferences: prefs);
      expect(s.watchedLast.value, isFalse, reason: 'off by default');
      setSurface(t, size, dpr: ff == FormFactor.phone ? 2 : 1);
      await t.pumpWidget(testApp(s, formFactor: ff, section: Section.settings));
      await settle(t, 8);
      await openSettingsGroup(t, 'interface');
      const tile = ValueKey('settings-watched-last');
      await t.scrollUntilVisible(
        find.byKey(tile),
        200,
        scrollable: settingsContent(),
        maxScrolls: 60,
      );
      await settle(t, 2);
      expect(find.text('Просмотренное в конце списка'), findsWidgets);
      bool on() => t
          .widget<Switch>(
            find.descendant(
              of: find.byKey(tile),
              matching: find.byType(Switch),
            ),
          )
          .value;
      expect(on(), isFalse);
      await t.tap(find.byKey(tile));
      await settle(t, 3);
      expect(on(), isTrue);
      expect(s.watchedLast.value, isTrue);
      expect(prefs.values[Preferences.watchedLast], 'true');
      final again = await _services(preferences: prefs);
      expect(again.watchedLast.value, isTrue, reason: 'kept');
      // Goes to the profile's new devices with the other settings.
      expect(setupSettingKeys, contains(Preferences.watchedLast));
      expect(
        await collectSetupSettings(prefs),
        containsPair(Preferences.watchedLast, 'true'),
      );
      await t.tap(find.byKey(tile));
      await settle(t, 3);
      expect(s.watchedLast.value, isFalse);
      expect(prefs.values[Preferences.watchedLast], isNull);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }

  for (final (name, ff, size) in [
    ('phone', FormFactor.phone, const Size(390, 844)),
    ('desktop', FormFactor.desktop, const Size(1280, 800)),
    ('tv', FormFactor.tv, const Size(1920, 1080)),
  ]) {
    testWidgets('$name: the section grid lists watched titles last', (t) async {
      final s = await _services();
      setSurface(t, size, dpr: ff == FormFactor.phone ? 2 : 1);
      await t.pumpWidget(testApp(s, formFactor: ff, section: Section.movies));
      await settle(t, 8);
      expect(_order(t), [
        'Alpha Station',
        'Bravo Run',
        'Charlie Game',
        'Delta Blues',
      ]);
      // The open grid re-sorts at once.
      await s.setWatchedLast(true);
      await settle(t, 8);
      expect(_order(t), [
        'Bravo Run',
        'Delta Blues',
        'Alpha Station',
        'Charlie Game',
      ]);
      await s.setWatchedLast(false);
      await settle(t, 8);
      expect(_order(t).first, 'Alpha Station');
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }
}

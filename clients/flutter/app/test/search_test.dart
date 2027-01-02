// SPDX-License-Identifier: MPL-2.0
//
// Search (UI-011): debounce, stale results, grouping, history, keyboard.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/screens/search_model.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

LibraryItem _item(String id, ItemKind kind) =>
    LibraryItem(id: id, kind: kind, title: id, filePath: '/media/$id');

Future<AppServices> _services(Preferences prefs) async {
  final s = AppServices(
    library: FakeLibrary.demo(scanStepDelay: Duration.zero),
    secureStore: MemorySecureStore(),
    preferences: prefs,
  );
  await s.init();
  return s;
}

/// The words over a button that says them itself: `find.byTooltip` does not see
/// a tooltip that is kept from the screen readers (BUG-402).
Finder _tip(String message) =>
    find.byWidgetPredicate((w) => w is Tooltip && w.message == message);

void main() {
  group('LibrarySearch', () {
    testWidgets('searches once, after the debounce of the last edit', (
      tester,
    ) async {
      final calls = <String>[];
      final search = LibrarySearch((q) async {
        calls.add(q);
        return [
          SearchGroup(ItemKind.movie, [_item(q, ItemKind.movie)]),
        ];
      });
      addTearDown(search.dispose);
      var notified = 0;
      search.addListener(() => notified++);

      search.update('d');
      await tester.pump(const Duration(milliseconds: 20));
      search.update('da');
      await tester.pump(const Duration(milliseconds: 20));
      search.update('dar ');
      expect(search.busy, isTrue);
      await tester.pump(searchDebounce - const Duration(milliseconds: 1));
      expect(calls, isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      expect(calls, ['dar']);
      expect(search.query, 'dar');
      expect(search.groups.single.items.single.id, 'dar');
      expect(search.busy, isFalse);
      expect(notified, greaterThan(0));

      // The same text again does not search again.
      search.update('dar');
      await tester.pump(searchDebounce * 2);
      expect(calls, ['dar']);

      // Clearing the text clears the results at once.
      search.update('  ');
      expect(search.groups, isEmpty);
      expect(search.query, '');
      expect(search.isEmptyResult, isFalse);
    });

    testWidgets('results of an older query are dropped', (tester) async {
      final pending = <String, Completer<List<SearchGroup>>>{};
      final search = LibrarySearch(
        (q) => (pending[q] = Completer<List<SearchGroup>>()).future,
      );
      addTearDown(search.dispose);

      unawaited(search.submit('ab'));
      search.update('abc');
      await tester.pump(searchDebounce);
      expect(pending.keys, ['ab', 'abc']);
      pending['abc']!.complete([
        SearchGroup(ItemKind.show, [_item('abc', ItemKind.show)]),
      ]);
      await tester.pump();
      pending['ab']!.complete([
        SearchGroup(ItemKind.movie, [_item('ab', ItemKind.movie)]),
      ]);
      await tester.pump();
      expect(search.query, 'abc');
      expect(search.groups.single.kind, ItemKind.show);
    });

    testWidgets('no results and errors', (tester) async {
      final search = LibrarySearch((q) async {
        if (q == 'boom') throw StateError('index');
        return const [];
      });
      addTearDown(search.dispose);
      await search.submit('zzz');
      expect(search.isEmptyResult, isTrue);
      await search.submit('boom');
      expect(search.error, isA<StateError>());
      expect(search.isEmptyResult, isFalse);
    });
  });

  test('demo library groups movies, shows, episodes and music', () async {
    final lib = FakeLibrary.demo(scanStepDelay: Duration.zero);
    // "o" is in titles of every kind.
    final groups = await lib.searchGrouped('o', perGroup: 3);
    expect(groups.map((g) => g.kind), searchGroupOrder);
    for (final g in groups) {
      expect(g.items.length, lessThanOrEqualTo(3));
      expect(g.items.every((i) => i.kind == g.kind), isTrue);
    }
    // Titles that start with the query come first.
    final moon = await lib.searchGrouped('moon');
    expect(moon.first.items.first.title.toLowerCase(), startsWith('moon'));
    expect(await lib.searchGrouped(' '), isEmpty);
  });

  group('SearchHistory', () {
    test('newest first, no duplicates, capped, saved', () async {
      final prefs = MemoryPreferences();
      final h = SearchHistory(prefs, max: 3);
      await h.add('Dune');
      await h.add('  ');
      await h.add('Dark');
      await h.add('dune');
      expect(h.value, ['dune', 'Dark']);
      await h.add('Alien');
      await h.add('Up');
      expect(h.value, ['Up', 'Alien', 'dune']);

      final again = SearchHistory(prefs, max: 3);
      await again.load();
      expect(again.value, ['Up', 'Alien', 'dune']);

      await again.remove('Alien');
      expect(again.value, ['Up', 'dune']);
      await again.clear();
      expect(again.value, isEmpty);
      expect(prefs.values.containsKey(Preferences.searchHistory), isFalse);
    });

    test('a broken saved value is ignored', () async {
      final prefs = MemoryPreferences()
        ..values[Preferences.searchHistory] = '{not json';
      final h = SearchHistory(prefs);
      await h.load();
      expect(h.value, isEmpty);
    });
  });

  group('screen', () {
    setUpAll(loadAppFonts);

    testWidgets('results appear within 100 ms of typing, grouped', (
      tester,
    ) async {
      setSurface(tester, const Size(1280, 800));
      await tester.pumpWidget(
        testApp(await _services(MemoryPreferences()), section: Section.search),
      );
      await settle(tester);
      await tester.enterText(find.byType(TextField), 'lunar');
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
      expect(find.text('Episodes'), findsOneWidget);
      expect(find.text('Lunar Paperwork'), findsWidgets);
      // A screen reader hears the title of a group on its own (BUG-341),
      // once the group has come in.
      await settle(tester, 6);
      expect(
        tester.getSemantics(find.text('Episodes')),
        matchesSemantics(label: 'Episodes', isHeader: true),
      );
      await tester.enterText(find.byType(TextField), 'qqqqq');
      await settle(tester, 2);
      expect(find.text('No results for “qqqqq”'), findsOneWidget);
    });

    testWidgets('a screen reader hears the field without the best match', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        testApp(
          await _services(MemoryPreferences()),
          section: Section.search,
          formFactor: FormFactor.phone,
        ),
      );
      setSurface(tester, const Size(390, 844));
      await settle(tester);
      await tester.enterText(find.byType(TextField), 'orbit');
      await settle(tester, 3);
      expect(find.byKey(const ValueKey('search-best')), findsOneWidget);
      final field = tester.getSemantics(find.byType(EditableText));
      expect(field.value, 'orbit');
      expect(field.label, isNot(contains('Orbit')));
      semantics.dispose();
    });

    testWidgets('keyboard: ↓ to the results, Enter opens, Esc clears', (
      tester,
    ) async {
      setSurface(tester, const Size(1280, 800));
      final prefs = MemoryPreferences();
      await tester.pumpWidget(
        testApp(await _services(prefs), section: Section.search),
      );
      await settle(tester);
      await tester.tap(find.byType(TextField));
      await tester.enterText(find.byType(TextField), 'orbit');
      await settle(tester, 3);
      final field = FocusManager.instance.primaryFocus;
      await pressKey(tester, LogicalKeyboardKey.arrowDown);
      await settle(tester, 2);
      expect(FocusManager.instance.primaryFocus, isNot(field));
      // DSN-054: the main button of the best match first, as on every banner;
      // the page is one step to the side.
      expect(
        FocusManager.instance.primaryFocus!.debugLabel,
        'search-best-play',
      );
      await pressKey(tester, LogicalKeyboardKey.arrowRight);
      await pressKey(tester, LogicalKeyboardKey.enter);
      await settle(tester, 6);
      expect(find.byType(MovieDetailScreen), findsOneWidget);
      // The query that led to a result is remembered.
      expect(prefs.values[Preferences.searchHistory], '["orbit"]');
      await tester.tap(find.byTooltip('Back').first);
      await settle(tester, 6);

      await tester.tap(find.byType(TextField));
      await settle(tester, 2);
      await pressKey(tester, LogicalKeyboardKey.escape);
      await settle(tester, 2);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      expect(find.text('Recent searches'), findsOneWidget);
    });

    for (final scale in [1.0, 2.0]) {
      testWidgets('history: a long query fits a phone at ${scale * 100}%', (
        tester,
      ) async {
        setSurface(tester, const Size(390, 844), dpr: 2);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        const long =
            'the lord of the rings the return of the king extended edition';
        expect(long.length, greaterThanOrEqualTo(60));
        final prefs = MemoryPreferences();
        await prefs.write(Preferences.searchHistory, '["$long","orbit"]');
        await tester.pumpWidget(
          testApp(
            await _services(prefs),
            formFactor: FormFactor.phone,
            section: Section.search,
          ),
        );
        await settle(tester, 4);
        // Cut with an ellipsis inside the page, the «×» still on screen.
        final chip = tester.getRect(
          find.byKey(const ValueKey('search-history-$long')),
        );
        expect(chip.right, lessThanOrEqualTo(390));
        final remove = _tip('Remove “$long” from history');
        expect(remove, findsOneWidget);
        expect(tester.getRect(remove).right, lessThanOrEqualTo(chip.right));
        expect(tester.takeException(), isNull);
        await tester.tap(remove);
        await settle(tester, 2);
        expect(
          find.byKey(const ValueKey('search-history-$long')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('search-history-orbit')), findsOne);
      });
    }

    testWidgets('a screen reader reads each heading alone (BUG-486)', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      setSurface(tester, const Size(390, 844));
      final prefs = MemoryPreferences();
      await prefs.write(Preferences.searchHistory, '["orbit"]');
      await tester.pumpWidget(
        testApp(
          await _services(prefs),
          formFactor: FormFactor.phone,
          section: Section.search,
        ),
      );
      await settle(tester, 6);
      for (final name in ['Recent searches', 'Browse by genre']) {
        expect(
          tester.getSemantics(find.text(name)),
          isSemantics(label: name, isHeader: true),
        );
      }
      semantics.dispose();
    });

    testWidgets('history: removing one keeps the focus off «Clear history» '
        '(BUG-343)', (tester) async {
      setSurface(tester, const Size(1280, 800));
      final prefs = MemoryPreferences();
      await tester.pumpWidget(
        testApp(await _services(prefs), section: Section.search),
      );
      await settle(tester);
      for (final q in ['lunar', 'orbit', 'moonlit']) {
        await tester.enterText(find.byType(TextField), q);
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await settle(tester, 2);
      }
      await tester.tap(find.byTooltip('Clear'));
      await settle(tester, 2);
      // Newest first: moonlit, orbit, lunar.
      final entry = [
        for (final q in ['moonlit', 'orbit', 'lunar'])
          find.byKey(ValueKey('search-history-$q')),
      ];
      await tester.tap(_tip('Remove “orbit” from history'));
      await settle(tester, 2);
      expect([for (final e in entry) e.evaluate().length], [1, 0, 1]);
      // Enter takes the one after it, then the one before, then the field.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester, 2);
      expect([for (final e in entry) e.evaluate().length], [1, 0, 0]);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester, 2);
      expect(find.text('Browse by genre'), findsOneWidget);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.focusNode!.hasFocus, isTrue);
    });

    testWidgets('typing on a result goes on in the field (BUG-343)', (
      tester,
    ) async {
      setSurface(tester, const Size(1280, 800));
      await tester.pumpWidget(
        testApp(await _services(MemoryPreferences()), section: Section.search),
      );
      await settle(tester);
      await tester.enterText(find.byType(TextField), 'lun');
      await settle(tester, 2);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(tester, 2);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.focusNode!.hasFocus, isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA, character: 'a');
      await settle(tester, 2);
      expect(field.focusNode!.hasFocus, isTrue);
      expect(field.controller!.text, 'luna');
      expect(
        field.controller!.selection,
        const TextSelection.collapsed(offset: 4),
      );
      expect(find.text('Lunar Paperwork'), findsWidgets);
    });

    testWidgets('history: submit saves, an entry searches, clear empties', (
      tester,
    ) async {
      setSurface(tester, const Size(1280, 800));
      final prefs = MemoryPreferences();
      await tester.pumpWidget(
        testApp(await _services(prefs), section: Section.search),
      );
      await settle(tester);
      expect(find.text('Browse by genre'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'moonlit');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await settle(tester, 2);
      expect(find.text('Moonlit Bureau'), findsWidgets);
      await tester.tap(find.byTooltip('Clear'));
      await settle(tester, 2);
      expect(find.text('Recent searches'), findsOneWidget);
      await tester.tap(find.text('moonlit'));
      await settle(tester, 2);
      expect(find.text('Moonlit Bureau'), findsWidgets);
      await tester.tap(find.byTooltip('Clear'));
      await settle(tester, 2);
      await tester.tap(find.text('Clear history'));
      await settle(tester, 2);
      expect(find.text('Browse by genre'), findsOneWidget);
      expect(prefs.values.containsKey(Preferences.searchHistory), isFalse);
    });

    testWidgets('BUG-673: a TV takes the remote to what is found', (t) async {
      setSurface(t, const Size(960, 540), dpr: 2);
      await t.pumpWidget(
        testApp(
          await _services(MemoryPreferences()),
          formFactor: FormFactor.tv,
          section: Section.search,
        ),
      );
      await settle(t);
      FocusNode now() => FocusManager.instance.primaryFocus!;
      Future<void> search(String q) async {
        await t.enterText(find.byType(TextField), q);
        await t.testTextInput.receiveAction(TextInputAction.search);
        await settle(t, 6);
      }

      await search('moonlit');
      expect(now().debugLabel, 'search-best-play');
      // No best match: the first card under the field.
      await search('lunar');
      expect(now().debugLabel, isNot('search-best-play'));
      expect(now(), isNot(isA<FocusScopeNode>()));
      expect(
        now().rect.top,
        greaterThan(t.getRect(find.byType(TextField)).bottom),
      );
      // A recent query is gone from the page with the focus on it.
      await t.enterText(find.byType(TextField), '');
      await settle(t, 6);
      Focus.of(t.element(find.text('moonlit'))).requestFocus();
      await settle(t, 2);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(t, 6);
      expect(now().debugLabel, 'search-best-play');
      // Nothing found: what the page offers instead.
      await search('qqqqq');
      expect(now(), isNot(isA<FocusScopeNode>()));
      expect(
        now().rect.top,
        greaterThan(t.getRect(find.byType(TextField)).bottom),
      );
    });
  });
}

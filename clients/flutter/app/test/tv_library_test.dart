// SPDX-License-Identifier: MPL-2.0
//
// DSN-066: films and shows on a TV. The first focus is a poster, only the
// poster in focus says its name, two whole rows are seen, and one button
// opens the sheet with every choice. With KINOLUNE_SCREENSHOTS_DIR set the
// frames go there.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/tv_mode/library/tv_library.dart';
import 'package:kinolune/tv_mode/library/tv_marks.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart' hide pressKey;

FocusNode get _focus => FocusManager.instance.primaryFocus!;
Finder _key(String k) => find.byKey(ValueKey(k));

String? _poster() =>
    _focus.context?.findAncestorWidgetOfExactType<PosterCard>()?.item.title;

String? _button() {
  final key = _focus.context?.findAncestorWidgetOfExactType<KFocusable>()?.key;
  return key is ValueKey<String> ? key.value : null;
}

Future<void> _press(WidgetTester t, LogicalKeyboardKey key, [int n = 1]) async {
  for (var i = 0; i < n; i++) {
    await t.sendKeyEvent(key);
    await settle(t, 6);
  }
}

AppShellState _shell(WidgetTester t) => t.state(find.byType(AppShell));

void main() {
  setUpAll(loadAppFonts);

  Future<AppServices> open(WidgetTester t, {double size = 1}) async {
    setSurface(t, const Size(1920, 1080), dpr: 1);
    final s = await demoServices();
    await s.setLocale(const Locale('ru'));
    await s.tvMode.load();
    await s.tvMode.setInterfaceSize(size);
    await t.pumpWidget(testApp(s, formFactor: FormFactor.desktop));
    await settle(t);
    s.tvMode.set(true);
    await settle(t);
    _shell(t).select(Section.movies);
    _shell(t).menuFocus[Section.movies]!.requestFocus();
    await settle(t, 20);
    return s;
  }

  Future<void> end(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  for (final size in [1.0, 1.3]) {
    testWidgets('a wall of posters at ${(size * 100).round()} %', (t) async {
      await open(t, size: size);
      await capture(t, 'dsn-066-wall-${(size * 100).round()}-menu');
      await _press(t, LogicalKeyboardKey.arrowDown);
      expect(_poster(), isNotNull, reason: 'the first focus is a poster');
      await capture(t, 'dsn-066-wall-${(size * 100).round()}');
      double seen(PosterCard c) => t
          .widget<AnimatedOpacity>(
            find
                .ancestor(
                  of: find.descendant(
                    of: find.byWidget(c),
                    matching: find.text(c.item.title),
                  ),
                  matching: find.byType(AnimatedOpacity),
                )
                .first,
          )
          .opacity;
      final cards = t.widgetList<PosterCard>(find.byType(PosterCard)).toList();
      expect(
        [
          for (final c in cards)
            if (c.captioned) c.item.title,
        ],
        [_poster()],
      );
      expect(seen(cards.firstWhere((c) => c.captioned)), 1);

      // The second row and any after it stand at one place.
      await _press(t, LogicalKeyboardKey.arrowDown);
      expect(
        t
            .getRect(
              find.byWidgetPredicate((w) => w is PosterCard && w.captioned),
            )
            .top,
        inInclusiveRange(118 * size, 150 * size),
      );
      await capture(t, 'dsn-066-wall-${(size * 100).round()}-second');
      await _press(t, LogicalKeyboardKey.arrowDown);
      // The last row: as far as the page goes, whole.
      final last = t.getRect(
        find.byWidgetPredicate((w) => w is PosterCard && w.captioned),
      );
      expect(last.top, greaterThan(100));
      expect(last.bottom, lessThanOrEqualTo(1080));
      await _press(t, LogicalKeyboardKey.arrowUp, 2);
      expect(t.getRect(find.byType(TvLibraryHead)).top, closeTo(0, 1));
      expect(t.takeException(), isNull);
      await end(t);
    });
  }

  testWidgets('the button says the choice, the sheet changes it at once', (
    t,
  ) async {
    await open(t);
    String words() =>
        t.widget<TvLibraryHead>(find.byType(TvLibraryHead)).choice;
    int? count() => t.widget<TvLibraryHead>(find.byType(TvLibraryHead)).count;
    final all = count()!, before = words();
    await _press(t, LogicalKeyboardKey.arrowDown);
    final poster = _poster();
    await _press(t, LogicalKeyboardKey.arrowUp);
    expect(_button(), 'tv-library-choice');
    await _press(t, LogicalKeyboardKey.select);
    expect(_key('tv-sheet'), findsOneWidget);
    expect(_button(), startsWith('tv-choice-sort-'));
    await capture(t, 'dsn-066-sheet');

    // The sorting changes behind the open sheet, the focus stays.
    await _press(t, LogicalKeyboardKey.arrowDown);
    final line = _button();
    await _press(t, LogicalKeyboardKey.select);
    expect(_key('tv-sheet'), findsOneWidget);
    expect(_button(), line);
    expect(words(), isNot(before));

    for (
      var i = 0;
      i < 20 && _button() != 'tv-choice-filter-watch-inProgress';
    ) {
      await _press(t, LogicalKeyboardKey.arrowDown);
      i++;
    }
    expect(_button(), 'tv-choice-filter-watch-inProgress');
    await _press(t, LogicalKeyboardKey.select);
    await settle(t);
    expect(words(), contains(' · '));
    expect(count(), inExclusiveRange(0, all));
    await capture(t, 'dsn-066-sheet-filter');

    // BUG-686: to the first line, its heading is in sight.
    final glass = t.getRect(_key('tv-sheet'));
    for (var i = 0; i < 30 && _button() != 'tv-choice-filter-clear'; i++) {
      await _press(t, LogicalKeyboardKey.arrowUp);
      await settle(t, 12);
      expect(_focus.rect.top, greaterThan(glass.top + 16));
    }
    expect(_button(), 'tv-choice-filter-clear');
    await capture(t, 'bug-686-sheet-clear');
    // All the filters go at once.
    await _press(t, LogicalKeyboardKey.select);
    await settle(t);
    expect(_key('tv-sheet'), findsNothing);
    expect(words(), isNot(contains(' · ')));
    expect(count(), all);
    expect(_button(), 'tv-library-choice');
    await _press(t, LogicalKeyboardKey.select);
    expect(_key('tv-choice-filter-clear'), findsNothing);

    await _press(t, LogicalKeyboardKey.escape);
    expect(_key('tv-sheet'), findsNothing);
    expect(_button(), 'tv-library-choice');
    // Past the button: to the menu and straight back to a poster.
    await _press(t, LogicalKeyboardKey.arrowUp);
    expect(_shell(t).menuFocus[Section.movies]!.hasFocus, isTrue);
    await _press(t, LogicalKeyboardKey.arrowDown);
    expect(_poster(), isNotNull, reason: poster);
    await end(t);
  });

  testWidgets('«Go to…» and the rewind keys go from mark to mark', (t) async {
    await open(t);
    await _press(t, LogicalKeyboardKey.arrowDown);
    final first = _poster();
    // The next month; a demo film was added long before the others.
    Future<void> press(LogicalKeyboardKey key) async {
      await t.sendKeyEvent(key);
      await t.pump(const Duration(milliseconds: 200));
      expect(_key('tv-mark-said'), findsOneWidget);
      await settle(t, 14);
      expect(_key('tv-mark-said'), findsNothing);
    }

    // By the year: every year is a mark.
    await _press(t, LogicalKeyboardKey.arrowUp);
    await _press(t, LogicalKeyboardKey.select);
    await t.tap(_key('tv-choice-sort-year'));
    await settle(t);
    await _press(t, LogicalKeyboardKey.escape);
    await _press(t, LogicalKeyboardKey.arrowDown);
    await _press(t, LogicalKeyboardKey.arrowLeft, 5);
    final cards = t.widgetList<PosterCard>(find.byType(PosterCard));
    final years = [for (final c in cards) c.item.year!];
    expect(years, orderedEquals([...years]..sort((a, b) => b - a)));
    final start = years.first;
    int year() =>
        _focus.context!.findAncestorWidgetOfExactType<PosterCard>()!.item.year!;
    expect(year(), start);
    await press(LogicalKeyboardKey.mediaFastForward);
    final next = years.firstWhere((y) => y < start);
    expect(year(), next);
    await press(LogicalKeyboardKey.mediaRewind);
    expect(year(), start);

    // The same marks as a list.
    await _press(t, LogicalKeyboardKey.arrowUp);
    await _press(t, LogicalKeyboardKey.select);
    await t.tap(_key('tv-choice-go-to'));
    await settle(t, 6);
    await capture(t, 'dsn-066-go-to');
    final last = years.last;
    expect(find.text('$last'), findsWidgets);
    await t.tap(
      find.descendant(of: _key('tv-sheet'), matching: find.text('$last')),
    );
    await settle(t, 20);
    expect(_key('tv-sheet'), findsNothing);
    expect(year(), last);
    expect(first, isNotNull);
    await end(t);
  });

  testWidgets('«Down» held goes by whole screens, let go the focus is in the '
      'same column', (t) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    final s = await demoServices(
      library: FakeLibrary.items([
        for (var i = 0; i < 200; i++)
          LibraryItem(
            id: 'm$i',
            kind: ItemKind.movie,
            title: 'Film ${'$i'.padLeft(3, '0')}',
            filePath: '/m$i.mkv',
            year: 2000 + i ~/ 20,
            addedAt: DateTime(2026, 1, 1).subtract(Duration(days: i)),
          ),
      ]),
    );
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.tv, section: Section.movies),
    );
    await settle(t, 20);
    await _press(t, LogicalKeyboardKey.arrowDown);
    await _press(t, LogicalKeyboardKey.arrowLeft, 5);
    await _press(t, LogicalKeyboardKey.arrowRight, 2);
    int column() => (_focus.rect.left / 150).floor();
    int number() => int.parse(_poster()!.split(' ').last);
    expect(column(), 2);
    final from = number();

    Future<void> hold(LogicalKeyboardKey key, int ms) async {
      await t.sendKeyDownEvent(key);
      for (var i = 0; i < ms ~/ 100; i++) {
        await t.pump(const Duration(milliseconds: 100));
        await t.sendKeyRepeatEvent(key);
      }
    }

    // Row by row first, then by screens with the mark over them.
    await hold(LogicalKeyboardKey.arrowDown, 3000);
    expect(_key('tv-mark-said'), findsOneWidget);
    expect(_poster(), isNull, reason: 'the light comes when it stands');
    await t.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
    await settle(t, 20);
    expect(_key('tv-mark-said'), findsNothing);
    expect(column(), 2);
    expect((number() - from).abs(), greaterThan(90));

    // A remote that never says the key was let go.
    await hold(LogicalKeyboardKey.arrowUp, 4500);
    await settle(t, 20);
    expect(_poster(), isNotNull);
    expect(column(), 2);
    expect(number(), from, reason: 'the first row');
    await end(t);
  });

  testWidgets('the TV mode over a wall that was open: its marks are there, and '
      'there is nothing over the menu (BUG-764, BUG-765)', (t) async {
    setSurface(t, const Size(1920, 1080), dpr: 1);
    final s = await demoServices(
      library: FakeLibrary.items([
        for (var i = 0; i < 200; i++)
          LibraryItem(
            id: 'm$i',
            kind: ItemKind.movie,
            title:
                '${String.fromCharCode(65 + i ~/ 8)} film '
                '${'$i'.padLeft(3, '0')}',
            filePath: '/m$i.mkv',
            addedAt: DateTime(2026, 1, 1).subtract(Duration(days: i)),
          ),
      ]),
    );
    await s.tvMode.load();
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.desktop, section: Section.movies),
    );
    await settle(t, 20);
    s.tvMode.set(true);
    await settle(t, 20);
    _shell(t).enterTvPage();
    await settle(t, 6);
    expect(_poster(), isNotNull);
    await t.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
    for (var i = 0; i < 30; i++) {
      await t.pump(const Duration(milliseconds: 100));
      await t.sendKeyRepeatEvent(LogicalKeyboardKey.arrowDown);
    }
    expect(_key('tv-mark-said'), findsOneWidget);
    await t.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
    await settle(t, 20);

    final tab = _shell(t).menuFocus[Section.movies]!..requestFocus();
    await settle(t, 6);
    await _press(t, LogicalKeyboardKey.arrowUp);
    expect(tab.hasPrimaryFocus, isTrue);
    await end(t);
  });

  testWidgets('the favorites alone', (t) async {
    final s = await open(t);
    await (s.library as FakeLibrary).setFavorite('movie-copper-sky', true);
    await settle(t);
    await _press(t, LogicalKeyboardKey.arrowDown);
    await _press(t, LogicalKeyboardKey.arrowUp);
    await _press(t, LogicalKeyboardKey.select);
    // Down the sheet by the remote, as a person does.
    for (var i = 0; i < 12; i++) {
      if (_button() == 'tv-choice-filter-favorites') break;
      await _press(t, LogicalKeyboardKey.arrowDown);
    }
    expect(_button(), 'tv-choice-filter-favorites');
    await _press(t, LogicalKeyboardKey.select);
    await settle(t);
    final head = t.widget<TvLibraryHead>(find.byType(TvLibraryHead));
    expect(head.count, 1);
    expect(head.choice, endsWith('Избранное'));
    expect(
      t.widget<PosterCard>(find.byType(PosterCard)).item.title,
      'Copper Sky',
    );
    await end(t);
  });

  test('marks of the other orders', () {
    LibraryItem film(String id, {DateTime? added, int? minutes}) => LibraryItem(
      id: id,
      kind: ItemKind.movie,
      title: id,
      filePath: '/$id',
      addedAt: added,
      durationMs: minutes == null ? null : minutes * 60000,
    );
    final l = lookupAppLocalizations(const Locale('ru'));
    List<(String, int)> of(SortField f, List<LibraryItem> items) => [
      for (final m in tvMarks(l, f, items, DateTime(2026, 12, 29)))
        (m.label, m.offset),
    ];
    expect(
      of(SortField.added, [
        film('a', added: DateTime(2026, 12, 28)),
        film('b', added: DateTime(2026, 12, 25)),
        film('c', added: DateTime(2026, 12, 3)),
        film('d', added: DateTime(2026, 11, 3)),
        film('e', added: DateTime(2025, 11, 3)),
        film('f'),
      ]),
      [
        ('На этой неделе', 0),
        ('Декабрь', 2),
        ('Ноябрь', 3),
        ('Ноябрь 2025', 4),
      ],
    );
    expect(
      of(SortField.duration, [
        film('a', minutes: 12),
        film('b', minutes: 70),
        film('c', minutes: 80),
        film('d', minutes: 95),
      ]).map((m) => m.$2),
      [0, 1, 3],
    );
    List<(String, int)> by(SortField f, Map<String, int> values) => [
      for (final m in tvMarks(
        l,
        f,
        [film('a'), film('b'), film('c'), film('d')],
        DateTime(2026, 12, 29),
        values: values,
      ))
        (m.label, m.offset),
    ];
    int day(int year, int month) =>
        DateTime(year, month, 5).millisecondsSinceEpoch;
    expect(
      by(SortField.lastWatched, {
        'a': day(2026, 12),
        'b': day(2026, 12),
        'c': day(2025, 11),
      }),
      [('Декабрь', 0), ('Ноябрь 2025', 2), ('Не смотрели', 3)],
    );
    expect(by(SortField.userRating, {'a': 5, 'b': 3, 'c': 3}), [
      ('5', 0),
      ('3', 1),
      ('Без оценки', 3),
    ]);
    const marks = [TvMark('a', 0), TvMark('b', 4), TvMark('c', 9)];
    expect(tvMarkFrom(marks, 5, 1)!.label, 'c');
    expect(tvMarkFrom(marks, 5, -1)!.label, 'b', reason: 'its own start');
    expect(tvMarkFrom(marks, 4, -1)!.label, 'a');
    expect(tvMarkFrom(marks, 9, 1), isNull);
  });
}

// SPDX-License-Identifier: MPL-2.0
//
// DSN-066: films and shows on a TV. The first focus is a poster, only the
// poster in focus says its name, two whole rows are seen, and one button
// opens the sheet with every choice. With KINOLUNE_SCREENSHOTS_DIR set the
// frames go there.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/tv_mode/library/tv_library.dart';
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
}

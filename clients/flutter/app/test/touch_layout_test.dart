// SPDX-License-Identifier: MPL-2.0
//
// DSN-046: the touch layout in the manner of iOS, the same on Android — the
// tab bar with Search apart, the large title that stays in the bar, one
// button for the view, sorting and filters of the library.

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/app_localizations_en.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:kinolune/widgets/format.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

Future<void> _pump(WidgetTester t, Section section) async {
  setSurface(t, const Size(402, 874), dpr: 2);
  await t.pumpWidget(
    testApp(
      await demoServices(),
      formFactor: FormFactor.phone,
      section: section,
    ),
  );
  await settle(t, 12);
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('search stands apart and opens the Search tab', (t) async {
    await _pump(t, Section.home);
    final search = find.byKey(const ValueKey('nav-search-glass'));
    // DSN-053: one surface of glass, two drops that stand apart on it.
    final last = t.getRect(find.byKey(const ValueKey('nav-tab-2')));
    expect(t.getRect(search).left, greaterThan(last.right + 8));
    expect(t.getSize(search), const Size.square(58));
    expect(find.byKey(const ValueKey('nav-tabs-lens')), findsOneWidget);
    await t.tap(search);
    await settle(t, 10);
    expect(
      t.state<AppShellState>(find.byType(AppShell)).section,
      Section.search,
    );
    // No tab of the capsule is the current one now: the lens went over.
    expect(
      t.getRect(find.byKey(const ValueKey('nav-tabs-lens'))).left,
      greaterThan(last.right),
    );
    await _close(t);
  });

  testWidgets('the large title goes into the bar and comes back', (t) async {
    await _pump(t, Section.music);
    final bar = find.byKey(const ValueKey('inline-title'));
    expect(bar, findsNothing);
    final page = t
        .stateList<ScrollableState>(find.byType(Scrollable).hitTestable())
        .firstWhere(
          (s) =>
              s.position.axis == Axis.vertical &&
              s.position.viewportDimension > 400,
        );
    page.position.jumpTo(400);
    await settle(t, 4);
    expect(bar, findsOneWidget);
    expect(
      find.descendant(of: bar, matching: find.text('Music')),
      findsOneWidget,
    );
    page.position.jumpTo(0);
    await settle(t, 4);
    expect(bar, findsNothing);
    await _close(t);
  });

  testWidgets('one button holds the view, sorting and filters', (t) async {
    await _pump(t, Section.movies);
    expect(find.byKey(const ValueKey('library-tab-search')), findsNothing);
    expect(find.byKey(const ValueKey('sort-button')), findsNothing);
    // The posters start right under the header.
    expect(t.getTopLeft(find.byType(PosterCard).first).dy, lessThan(120));

    await t.tap(find.byKey(const ValueKey('library-options')));
    await settle(t, 10);
    expect(find.byKey(const ValueKey('library-options-sheet')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('filter-watch-unwatched')));
    await settle(t, 10);
    await t.tapAt(const Offset(200, 20));
    await settle(t, 10);
    expect(find.byKey(const ValueKey('library-options-sheet')), findsNothing);
    final active = find.byKey(const ValueKey('library-active-filters'));
    expect(t.widget<Text>(active).data, contains('Unwatched'));
    await t.tap(find.byKey(const ValueKey('filter-clear')));
    await settle(t, 10);
    expect(active, findsNothing);
    await _close(t);
  });

  testWidgets('a scrolled library keeps the button in the bar', (t) async {
    await _pump(t, Section.movies);
    final grid = t
        .stateList<ScrollableState>(find.byType(Scrollable).hitTestable())
        .firstWhere((s) => s.position.axis == Axis.vertical);
    grid.position.jumpTo(300);
    await settle(t, 4);
    expect(find.byKey(const ValueKey('inline-title')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('library-options-bar')));
    await settle(t, 10);
    expect(find.byKey(const ValueKey('library-options-sheet')), findsOneWidget);
    await _close(t);
  });

  testWidgets('Android has the same chevron, push and springy lists', (
    t,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      final theme = buildKinoluneTheme(FormFactor.phone);
      expect(
        theme.pageTransitionsTheme.builders[TargetPlatform.android],
        isA<KCupertinoTransitionsBuilder>(),
      );
      expect(theme.actionIconTheme?.backButtonIconBuilder, isNotNull);
      expect(theme.platform, TargetPlatform.iOS);
      expect(
        buildKinoluneTheme(FormFactor.tv).platform,
        TargetPlatform.android,
      );
      late ScrollPhysics physics;
      await t.pumpWidget(
        Builder(
          builder: (context) {
            physics = const KScrollBehavior(FormFactor.phone)
                .getScrollPhysics(context);
            return const SizedBox();
          },
        ),
      );
      expect(physics, isA<BouncingScrollPhysics>());
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  test('a file of the app on an iPhone is «This device»', () {
    final l = AppLocalizationsEn();
    expect(
      displayFilePath(
        l,
        '/var/mobile/Containers/Data/Application/'
        '01234567-89AB-CDEF-0123-456789ABCDEF/Documents/Lantern/S01E01.mkv',
      ),
      'This device / Lantern / S01E01.mkv',
    );
    expect(displayFilePath(l, '/media/Films/A.mkv'), '/media/Films/A.mkv');
    // BUG-459: a file of a server by its place there, not by its address.
    for (final (path, shown) in [
      (
        'http://10.0.0.2:8096/Films/A%20(1949).mkv',
        '10.0.0.2:8096 / Films / A (1949).mkv',
      ),
      (
        'smb://me:secret@nas/Films/100% Wolf.mkv',
        'nas / Films / 100% Wolf.mkv',
      ),
      ('webdav://nas/', 'nas'),
    ]) {
      expect(displayFilePath(l, path), shown);
    }
    // BUG-220: a folder of «Files» by its name, not by the way to it.
    const id = '01234567-89AB-CDEF-0123-456789ABCDEF';
    expect(
      displayFilePath(
        l,
        '/private/var/mobile/Containers/Shared/AppGroup/$id/'
        'File Provider Storage/Films/',
      ),
      'Films',
    );
    expect(
      displayFilePath(
        l,
        '/private/var/mobile/Library/Mobile Documents/'
        'com~apple~CloudDocs/Films',
      ),
      'Films',
    );
  });
}

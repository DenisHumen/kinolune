// SPDX-License-Identifier: MPL-2.0
//
// DSN-046, DSN-053: the tablet has its sections on the glass bar at the top,
// as a computer does, with the profile in place of the settings sign.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);

  testWidgets('tabs at the top, the page under them', (t) async {
    setSurface(t, const Size(834, 1194));
    t.view.padding = const FakeViewPadding(top: 24, bottom: 20);
    t.view.viewPadding = const FakeViewPadding(top: 24, bottom: 20);
    await t.pumpWidget(
      testApp(await demoServices(), formFactor: FormFactor.phone),
    );
    await settle(t, 12);
    final bar = find.byKey(const ValueKey('nav-top-glass'));
    expect(bar, findsOneWidget);
    // The sections stand in the middle, or as near as the tools allow.
    expect(
      t.getCenter(find.byKey(const ValueKey('nav-movies'))).dx,
      inInclusiveRange(250, 500),
    );
    await capture(t, 'tablet-home');

    await t.tap(find.byKey(const ValueKey('nav-movies')));
    await settle(t, 12);
    final shell = t.state<AppShellState>(find.byType(AppShell));
    expect(shell.section, Section.movies);
    expect(
      t
          .getRect(
            find.descendant(
              of: find.byType(PageTitle),
              matching: find.text('Movies'),
            ),
          )
          .top,
      greaterThan(t.getRect(bar).bottom),
    );
    await capture(t, 'tablet-movies');

    await t.tap(find.byType(PosterCard).first);
    await settle(t, 20);
    expect(find.byType(MovieDetailScreen), findsOneWidget);
    // «Back» stands in the row of the bar, clear of the sections.
    final back = t.getRect(find.byType(BackButtonIcon));
    expect(back.center.dy, closeTo(t.getCenter(bar).dy, 6));
    expect(
      back.right,
      lessThan(t.getRect(find.byKey(const ValueKey('nav-home'))).left),
    );
    await capture(t, 'tablet-movie');

    await t.tap(find.byKey(const ValueKey('nav-settings')));
    await settle(t, 12);
    expect(shell.section, Section.settings);
    await capture(t, 'tablet-settings');
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });
}

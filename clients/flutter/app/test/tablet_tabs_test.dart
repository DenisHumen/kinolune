// SPDX-License-Identifier: MPL-2.0
//
// DSN-046: the tablet has its tabs on a glass capsule at the top.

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
    expect(t.getCenter(bar).dx, closeTo(417, 2));
    await capture(t, 'tablet-home');

    await t.tap(find.descendant(of: bar, matching: find.text('Movies')));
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
    expect(
      t.getRect(find.byType(BackButtonIcon)).top,
      greaterThan(t.getRect(bar).bottom),
    );
    await capture(t, 'tablet-movie');

    await t.tap(find.byKey(const ValueKey('nav-profile')));
    await settle(t, 12);
    expect(shell.section, Section.settings);
    await capture(t, 'tablet-settings');
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });
}

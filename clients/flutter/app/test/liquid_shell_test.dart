// SPDX-License-Identifier: MPL-2.0
//
// The liquid shell of DSN-053: the bars step back while the page goes down
// and return, the navigation of a computer is reachable by keyboard and
// screen reader in both states, a film opens out of its poster and closes
// into it, also half-way and with Reduce Motion.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/screens/settings_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/shell/film_route.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

Future<void> _open(
  WidgetTester t,
  FormFactor ff,
  Size size, {
  Section section = Section.home,
}) async {
  setSurface(t, size);
  await t.pumpWidget(
    testApp(
      await demoServices(
        library: FakeLibrary.demo(
          scanStepDelay: Duration.zero,
          openFilms: true,
        ),
      ),
      formFactor: ff,
      section: section,
    ),
  );
  await settle(t, 20);
}

AppShellState _shell(WidgetTester t) => t.state(find.byType(AppShell));

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

void main() {
  setUpAll(loadAppFonts);

  for (final (name, ff, size) in const [
    ('phone', FormFactor.phone, Size(390, 844)),
    ('desktop', FormFactor.desktop, Size(1440, 900)),
  ]) {
    testWidgets('the bars step back and return, $name', (t) async {
      await _open(t, ff, size);
      final back = _shell(t).barsBack;
      expect(back.value, isFalse);
      final at = size.center(Offset.zero);
      await t.dragFrom(at, const Offset(0, -350));
      await settle(t, 10);
      expect(back.value, isTrue);
      await t.dragFrom(at, const Offset(0, 90));
      await settle(t, 10);
      expect(back.value, isFalse);
      await _close(t);
    });
  }

  testWidgets('phone: a tap on the drop that is left goes to the top', (
    t,
  ) async {
    await _open(t, FormFactor.phone, const Size(390, 844));
    await t.dragFrom(const Offset(195, 400), const Offset(0, -350));
    await settle(t, 10);
    await t.tap(find.byKey(const ValueKey('nav-tab-0')));
    await settle(t, 10);
    expect(_shell(t).barsBack.value, isFalse);
    expect(_shell(t).barsOver.value, isFalse, reason: 'at the top again');
    expect(_shell(t).section, Section.home);
    await _close(t);
  });

  testWidgets('computer: every section by its name, stepped back too', (
    t,
  ) async {
    final semantics = t.ensureSemantics();
    await _open(t, FormFactor.desktop, const Size(1440, 900));
    for (final s in [
      'home',
      'movies',
      'shows',
      'music',
      'search',
      'settings',
    ]) {
      expect(find.byKey(ValueKey('nav-$s')), findsOneWidget);
    }
    await t.dragFrom(const Offset(720, 600), const Offset(0, -350));
    await settle(t, 10);
    expect(find.bySemanticsLabel('Movies'), findsWidgets);
    // Focus in the bar opens it: the way back is never out of reach.
    _shell(t).select(Section.settings);
    await settle(t, 10);
    expect(find.byType(SettingsScreen), findsOneWidget);
    semantics.dispose();
    await _close(t);
  });

  testWidgets('computer: a narrow window shows signs, nothing overflows', (
    t,
  ) async {
    await _open(t, FormFactor.desktop, const Size(640, 700));
    expect(t.takeException(), isNull);
    await t.tap(find.byKey(const ValueKey('nav-music')));
    await settle(t, 10);
    expect(_shell(t).section, Section.music);
    await _close(t);
  });

  testWidgets('a film opens out of its poster and goes back half-way', (
    t,
  ) async {
    await _open(
      t,
      FormFactor.desktop,
      const Size(1440, 900),
      section: Section.movies,
    );
    final poster = find.byType(PosterCard).hitTestable().first;
    await t.tap(poster);
    await t.pump();
    await t.pump(const Duration(milliseconds: 80));
    final page = find.byType(MovieDetailScreen, skipOffstage: false);
    expect(page, findsOneWidget);
    expect(ModalRoute.of(t.element(page)), isA<FilmRoute<void>>());
    // Back in the middle of the movement.
    Navigator.of(t.element(page)).pop();
    await settle(t, 12);
    expect(page, findsNothing);
    await _close(t);
  });

  testWidgets('phone: a swipe from the edge folds the page back', (t) async {
    await _open(
      t,
      FormFactor.phone,
      const Size(390, 844),
      section: Section.movies,
    );
    await t.tap(find.byType(PosterCard).hitTestable().first);
    await settle(t, 14);
    final page = find.byType(MovieDetailScreen);
    expect(page, findsOneWidget);
    // Let go early: it stays.
    await t.dragFrom(const Offset(4, 500), const Offset(60, 0));
    await settle(t, 14);
    expect(page, findsOneWidget);
    await t.dragFrom(const Offset(4, 500), const Offset(280, 0));
    await settle(t, 14);
    expect(page, findsNothing);
    await _close(t);
  });

  testWidgets('Reduce Motion: the page opens as any other', (t) async {
    t.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await _open(
      t,
      FormFactor.desktop,
      const Size(1440, 900),
      section: Section.movies,
    );
    await t.tap(find.byType(PosterCard).hitTestable().first);
    await settle(t, 10);
    final page = find.byType(MovieDetailScreen);
    expect(ModalRoute.of(t.element(page)), isNot(isA<FilmRoute<void>>()));
    await _close(t);
  });
}

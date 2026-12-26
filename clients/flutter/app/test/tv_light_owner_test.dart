// SPDX-License-Identifier: MPL-2.0
//
// DSN-061: the one lamp of the TV mode. In the whole app on a TV, in every
// frame of a walk between the sections, into pages and back, exactly one page
// is asked for the light; a hidden section, a page under another one and a
// menu are not. And the picture a card gives to the layer comes back to it,
// also from half way.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/tv_mode/tv_light_controller.dart';
import 'package:kinolune/tv_mode/tv_root.dart';
import 'package:kinolune/widgets/k_overlays.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

TvRootState _root(WidgetTester t) => t.state(find.byType(TvRoot));
AppShellState _shell(WidgetTester t) => t.state(find.byType(AppShell));

void main() {
  /// What each painted frame of the layer found, and each pumped one.
  final painted = <int>[];
  setUp(() {
    painted.clear();
    TvLightPainter.onPaint = (light) => painted.add(light.heard.length);
  });
  tearDown(() => TvLightPainter.onPaint = null);

  Future<AppServices> open(
    WidgetTester t, {
    FormFactor ff = FormFactor.tv,
    Size size = const Size(960, 540),
  }) async {
    setSurface(t, size);
    final s = await demoServices();
    await t.pumpWidget(testApp(s, formFactor: ff));
    await settle(t);
    return s;
  }

  /// Frame by frame: one owner in each. Gives the owners in their order.
  Future<List<Route<Object?>?>> frames(WidgetTester t, [int n = 40]) async {
    final seen = <Route<Object?>?>[];
    for (var i = 0; i < n; i++) {
      await t.pump(const Duration(milliseconds: 16));
      final light = _root(t).light!;
      expect(light.heard, hasLength(1), reason: 'frame $i');
      expect(light.owner, same(light.heard.single));
      final route = light.owner!.route;
      if (seen.isEmpty || seen.last != route) seen.add(route);
    }
    return seen;
  }

  testWidgets('between the sections and back: one owner in every frame', (
    t,
  ) async {
    await open(t);
    final home = _root(t).light!.owner!.route;
    final sections = _shell(t).menuSections;
    expect(sections.length, greaterThan(5));
    final owners = <Section, Route<Object?>?>{Section.home: home};
    for (final s in [...sections.skip(1), ...sections.reversed.skip(1)]) {
      _shell(t).select(s);
      final seen = await frames(t);
      // From the first frame: nothing of the section before is heard.
      expect(seen, hasLength(1), reason: s.name);
      owners.putIfAbsent(s, () => seen.single);
      expect(seen.single, owners[s], reason: s.name);
    }
    expect(owners.values.toSet(), hasLength(sections.length));
    expect(_root(t).light!.owner!.route, home);
    expect(painted, isNotEmpty);
    expect(painted.toSet(), {1});
  });

  testWidgets('the remote opens a film: the light goes with it and returns', (
    t,
  ) async {
    await open(t);
    _shell(t).select(Section.movies);
    await settle(t);
    final grid = _root(t).light!.owner!.route;
    final nav = _shell(t).navigatorOf(Section.movies)!;
    // Past the filters, onto a poster.
    for (var i = 0; i < 4; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await frames(t, 20);
    }
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await frames(t, 4);
    expect(find.byType(MovieDetailScreen), findsOneWidget);
    await frames(t, 60);
    final light = _root(t).light!;
    final film = light.owner!.route;
    expect(film, isNot(grid));
    // The page asks for the picture it shows, and says where it stands.
    expect(light.ask.kind, TvLightKind.picture);
    expect(light.ask.art, isNotNull);
    final place = light.ask.place()!;
    expect(place.width, greaterThan(400));
    expect(
      const Rect.fromLTWH(-1, -300, 962, 1000).contains(place.topLeft),
      isTrue,
    );

    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    // With the first frame of the way back.
    expect(await frames(t, 60), [grid]);
    expect(nav.canPop(), isFalse);
    expect(painted.toSet(), {1});
  });

  testWidgets('a dialog leaves the light where it is', (t) async {
    await open(t);
    final light = _root(t).light!;
    final before = light.owner!.route;
    final context = t.element(find.byType(AppShell));
    showKDialog<void>(
      context: context,
      builder: (_) => const Dialog(child: Text('Sure?')),
    ).ignore();
    expect(await frames(t), [before]);
    expect(find.text('Sure?'), findsOneWidget);
    Navigator.of(context, rootNavigator: true).pop();
    expect(await frames(t), [before]);
  });

  testWidgets('a page over the shell has the light, the shell has none', (
    t,
  ) async {
    await open(t);
    final light = _root(t).light!;
    final before = light.owner!.route;
    final nav = Navigator.of(
      t.element(find.byType(AppShell)),
      rootNavigator: true,
    );
    final page = MaterialPageRoute<void>(builder: (_) => const SizedBox());
    nav.push(page).ignore();
    expect(await frames(t), [page]);
    // It asks for nothing: the light of nobody else shines on it.
    expect(light.ask, same(TvLightAsk.neutral));
    nav.pop();
    expect(await frames(t), [before]);
  });

  testWidgets('a computer: a light only in the TV mode, no page is lost', (
    t,
  ) async {
    final s = await open(
      t,
      ff: FormFactor.desktop,
      size: const Size(1440, 900),
    );
    expect(_root(t).light, isNull);
    final shell = _shell(t);
    shell.select(Section.shows);
    await settle(t);
    s.tvMode.set(true);
    await settle(t);
    expect(_shell(t), same(shell));
    expect(shell.section, Section.shows);
    await frames(t);
    s.tvMode.set(false);
    await settle(t);
    expect(_root(t).light, isNull);
    expect(_shell(t), same(shell));
    expect(t.takeException(), isNull);
  });

  group('the picture on its way', () {
    const art = TvLightArt(seed: 'Heat', backdropUrl: 'https://x.org/a.jpg');
    const card = Rect.fromLTWH(40, 300, 200, 112);
    const time = Duration(milliseconds: 400);

    testWidgets('grows into the page and comes back to the card', (t) async {
      await open(t);
      final light = _root(t).light!;
      final flight = light.give(art, from: () => card, duration: time);
      // The card stops drawing it in this very frame.
      expect(flight.lent.value, isTrue);
      expect(light.flight, same(flight));
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      expect(light.flown, closeTo(.5, .05));
      await t.pump(time);
      expect(light.flown, 1);
      expect(flight.lent.value, isTrue, reason: 'the page is open');

      light.takeBack(flight, duration: time);
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      expect(light.flown, closeTo(.5, .05));
      expect(flight.lent.value, isTrue);
      await t.pump(time);
      expect(flight.lent.value, isFalse, reason: 'the card has it back');
      expect(light.flight, isNull);
    });

    testWidgets('«Back» half way turns it round where it is', (t) async {
      await open(t);
      final light = _root(t).light!;
      final flight = light.give(art, from: () => card, duration: time);
      await t.pump();
      await t.pump(const Duration(milliseconds: 160));
      final at = light.flown;
      expect(at, closeTo(.4, .05));
      light.takeBack(flight, duration: time);
      expect(light.flown, at, reason: 'no jump');
      var last = at;
      for (var i = 0; i < 30 && light.flight != null; i++) {
        await t.pump(const Duration(milliseconds: 16));
        expect(light.flown, lessThanOrEqualTo(last));
        last = light.flown;
      }
      expect(flight.lent.value, isFalse);
    });

    testWidgets('another card: the first one has its picture again', (t) async {
      await open(t);
      final light = _root(t).light!;
      final first = light.give(art, from: () => card, duration: time);
      await t.pump(const Duration(milliseconds: 100));
      final second = light.give(
        const TvLightArt(seed: 'Alien'),
        from: () => card,
        duration: Duration.zero,
      );
      expect(first.lent.value, isFalse);
      expect(light.flight, same(second));
      expect(light.flown, 1, reason: 'reduced motion: at once');
      light.takeBack(first, duration: time);
      expect(light.flight, same(second), reason: 'not its flight any more');
      light.takeBack(second, duration: Duration.zero);
      expect(second.lent.value, isFalse);
      await t.pump();
      expect(t.takeException(), isNull);
    });
  });
}

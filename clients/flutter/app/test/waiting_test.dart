// SPDX-License-Identifier: MPL-2.0
//
// DSN-021: a page that is being read shows its own shape. It comes after
// 0.2 s, so a fast page never flashes; stands where the content will, so
// nothing jumps; says «loading» once; stands still with Reduce Motion and
// rests after a few breaths, so a TV nobody touches draws nothing (DSN-074).
//
// With KINOLUNE_SCREENSHOTS_DIR the pages are written down as they wait.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/platform/app_links.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/home_screen.dart';
import 'package:kinolune/screens/show_detail_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:kinolune/widgets/settings_tiles.dart';
import 'package:kinolune/widgets/thing_row.dart';
import 'package:kinolune/widgets/waiting.dart';
import 'package:kinolune/widgets/work_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaWaiting;

import 'support/test_app.dart';

Finder _key(String k) => find.byKey(ValueKey(k));

/// The demo library that answers when the test says so.
class _Held extends FakeLibrary {
  _Held({this.titles = true}) : super.demo(scanStepDelay: Duration.zero);

  /// The titles too, not only the episodes and the details.
  final bool titles;
  final _open = Completer<void>();

  void answer() => _open.complete();

  Stream<T> _late<T>(bool held, Stream<T> Function() of) => !held
      ? of()
      : Stream.multi((c) {
          StreamSubscription<T>? sub;
          _open.future.then((_) {
            if (!c.isClosed) sub = of().listen(c.add, onError: c.addError);
          });
          c.onCancel = () => sub?.cancel();
        });

  @override
  Stream<List<LibraryItem>> movies() => _late(titles, super.movies);

  @override
  Stream<List<LibraryItem>> shows() => _late(titles, super.shows);

  @override
  Stream<ShowEpisodes> showEpisodes(String showId, {EpisodeOrder? order}) =>
      _late(true, () => super.showEpisodes(showId, order: order));

  @override
  Future<ItemDetails> details(String itemId) async {
    await _open.future;
    return super.details(itemId);
  }
}

const _forms = [
  (FormFactor.tv, Size(960, 540), 2.0),
  (FormFactor.desktop, Size(1280, 800), 1.0),
  (FormFactor.phone, Size(390, 844), 3.0),
];

/// How much of the shapes under [of] is seen.
double _seen(WidgetTester t, Finder of) => t
    .widgetList<FadeTransition>(
      find.descendant(of: of, matching: find.byType(FadeTransition)),
    )
    .take(2)
    .fold(1, (a, f) => a * f.opacity.value);

Rect _shape(WidgetTester t, String page, [int i = 0]) => t.getRect(
  find.descendant(of: _key(page), matching: find.byType(WaitingShape)).at(i),
);

/// The picture of the first card under [page].
Rect _card(WidgetTester t, String page) => t.getRect(
  find
      .descendant(
        of: find
            .descendant(of: _key(page), matching: find.byType(WaitingCard))
            .first,
        matching: find.byType(AspectRatio),
      )
      .first,
);

void _same(Rect now, Rect was) {
  expect(now.left, moreOrLessEquals(was.left, epsilon: 1));
  expect(now.top, moreOrLessEquals(was.top, epsilon: 1));
  expect(now.width, moreOrLessEquals(was.width, epsilon: 1));
}

Widget _plain(Widget child, {bool still = false}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: still),
    child: FormFactorScope(
      formFactor: FormFactor.tv,
      child: Material(child: Center(child: child)),
    ),
  ),
);

Future<void> _openTitle(WidgetTester t, String id) async {
  final shell = t.state<AppShellState>(find.byType(AppShell));
  openAppLink(shell, ItemLink(id)).ignore();
  await settle(t, 12);
}

void main() {
  setUpAll(loadAppFonts);

  group('PaWaiting', () {
    const shapes = PaWaiting(
      label: 'Loading',
      child: SizedBox(key: ValueKey('shapes'), width: 100, height: 40),
    );

    for (final still in [false, true]) {
      testWidgets('nothing for the first 0.2 s, still: $still', (t) async {
        final said = t.ensureSemantics();
        if (still) {
          t.platformDispatcher.accessibilityFeaturesTestValue =
              const FakeAccessibilityFeatures(disableAnimations: true);
          addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
        }
        await t.pumpWidget(_plain(shapes, still: still));
        // Its room is kept from the start.
        expect(t.getSize(_key('shapes')), const Size(100, 40));
        for (var ms = 0; ms < 200; ms += 20) {
          expect(_seen(t, find.byType(PaWaiting)), 0, reason: '$ms ms');
          expect(find.bySemanticsLabel('Loading'), findsNothing);
          await t.pump(const Duration(milliseconds: 20));
        }
        await t.pump(const Duration(milliseconds: 320));
        expect(_seen(t, find.byType(PaWaiting)), greaterThan(.4));
        expect(find.bySemanticsLabel('Loading'), findsOneWidget);
        said.dispose();
      });
    }

    testWidgets('breathes, then rests whole', (t) async {
      await t.pumpWidget(_plain(shapes));
      await t.pump(const Duration(milliseconds: 1300));
      expect(_seen(t, find.byType(PaWaiting)), closeTo(.5, .05));
      var now = const Duration(milliseconds: 1300);
      while (now < PaWaiting.breathes) {
        await t.pump(const Duration(milliseconds: 100));
        now += const Duration(milliseconds: 100);
      }
      await t.pump(const Duration(milliseconds: 100));
      await t.pump();
      expect(t.binding.transientCallbackCount, 0);
      expect(_seen(t, find.byType(PaWaiting)), 1);
      // Told of something, it does not begin again.
      await t.pumpWidget(_plain(const SizedBox(child: shapes)));
      await t.pumpAndSettle();
    });

    testWidgets('stands still with Reduce Motion', (t) async {
      await t.pumpWidget(_plain(shapes, still: true));
      await settle(t, 6);
      for (var i = 0; i < 20; i++) {
        expect(_seen(t, find.byType(PaWaiting)), 1);
        expect(t.binding.transientCallbackCount, 0);
        await t.pump(const Duration(milliseconds: 100));
      }
    });

    testWidgets('without words for a part of a page', (t) async {
      final said = t.ensureSemantics();
      await t.pumpWidget(
        _plain(const PaWaiting(child: Text('shape', semanticsLabel: 'shape'))),
      );
      await settle(t, 6);
      expect(find.bySemanticsLabel('shape'), findsNothing);
      said.dispose();
    });
  });

  for (final (form, size, dpr) in _forms) {
    final tv = form == FormFactor.tv;

    testWidgets('${form.name}: the wall comes where its shapes were', (
      t,
    ) async {
      final said = t.ensureSemantics();
      setSurface(t, size, dpr: dpr);
      final library = _Held();
      final s = await demoServices(library: library);
      await t.pumpWidget(testApp(s, formFactor: form, section: Section.movies));
      await settle(t, 12);
      expect(find.byType(PosterCard), findsNothing);
      expect(_seen(t, _key('library-waiting')), greaterThan(.4));
      expect(find.bySemanticsLabel('Reading the library…'), findsOneWidget);
      await capture(t, 'waiting-wall-${form.name}');
      final was = _card(t, 'library-waiting');
      library.answer();
      await settle(t, 12);
      expect(_key('library-waiting'), findsNothing);
      expect(find.bySemanticsLabel('Reading the library…'), findsNothing);
      _same(t.getRect(find.byType(PosterCard).first), was);
      said.dispose();
    });

    testWidgets('${form.name}: Home comes where its shapes were', (t) async {
      final said = t.ensureSemantics();
      setSurface(t, size, dpr: dpr);
      final library = _Held();
      final s = await demoServices(library: library);
      await t.pumpWidget(testApp(s, formFactor: form));
      await settle(t, 12);
      expect(_seen(t, _key('home-waiting')), greaterThan(.4));
      expect(find.bySemanticsLabel('Reading the library…'), findsOneWidget);
      await capture(t, 'waiting-home-${form.name}');
      final was = tv
          ? _shape(t, 'home-waiting')
          : t.getRect(
              find.descendant(
                of: _key('home-waiting'),
                matching: find.byType(WaitingWords),
              ),
            );
      library.answer();
      await settle(t, 12);
      expect(_key('home-waiting'), findsNothing);
      final now = tv
          ? t.getRect(
              find
                  .byWidgetPredicate(
                    (w) => '${w.key}'.contains('tv-first-') && w is SizedBox,
                  )
                  .first,
            )
          : t.getRect(_key('home-hero'));
      _same(now, was);
      expect(now.height, moreOrLessEquals(was.height, epsilon: 1));
      said.dispose();
    });

    testWidgets('${form.name}: the episodes come where their shapes were', (
      t,
    ) async {
      final said = t.ensureSemantics();
      setSurface(t, size, dpr: dpr);
      final library = _Held(titles: false);
      final s = await demoServices(library: library);
      await t.pumpWidget(testApp(s, formFactor: form));
      await settle(t, 8);
      // One season: how many a show has is not known while it is read.
      LibraryItem? show;
      for (final i in await library.shows().first) {
        final eps = await library.episodes(i.id).first;
        if (eps.map((e) => e.season).toSet().length == 1) show ??= i;
      }
      await _openTitle(t, show!.id);
      expect(find.byKey(showPlayKey), findsNothing);
      expect(_seen(t, _key('show-waiting')), greaterThan(.4));
      // The second wait of the page (the button) says nothing.
      expect(find.bySemanticsLabel('Reading the library…'), findsOneWidget);
      await capture(t, 'waiting-show-${form.name}');
      final was = _card(t, 'show-waiting');
      library.answer();
      await settle(t, 12);
      expect(_key('show-waiting'), findsNothing);
      final first = find.byWidgetPredicate(
        (w) => '${w.key}'.contains('show-episode-row') && w is ListView,
        skipOffstage: false,
      );
      final row = t.getRect(first);
      // The air over the cards.
      expect(row.top + 10, moreOrLessEquals(was.top, epsilon: 3));
      expect(find.byKey(showPlayKey), findsOneWidget);
      said.dispose();
    });

    testWidgets('${form.name}: pages that wait come to rest', (t) async {
      setSurface(t, size, dpr: dpr);
      for (final section in [Section.home, Section.movies]) {
        final s = await demoServices(library: _Held());
        await t.pumpWidget(
          KeyedSubtree(
            key: ValueKey(section),
            child: testApp(s, formFactor: form, section: section),
          ),
        );
        await settle(t, 140);
        for (var i = 0; i < 40; i++) {
          expect(t.binding.transientCallbackCount, 0, reason: section.name);
          await t.pump(const Duration(milliseconds: 50));
        }
      }
    });
  }

  testWidgets('a fast page never shows its shapes', (t) async {
    setSurface(t, const Size(1280, 800));
    final library = _Held();
    final s = await demoServices(library: library);
    await t.pumpWidget(testApp(s, section: Section.movies));
    await t.pump();
    library.answer();
    for (var ms = 0; ms < 180; ms += 20) {
      if (_key('library-waiting').evaluate().isNotEmpty) {
        expect(_seen(t, _key('library-waiting')), 0);
      }
      await t.pump(const Duration(milliseconds: 20));
    }
    expect(_key('library-waiting'), findsNothing);
    await settle(t);
  });

  testWidgets('the cast of a film is waited for in its place', (t) async {
    setSurface(t, const Size(1280, 1400));
    final library = _Held(titles: false);
    final s = await demoServices(library: library);
    await t.pumpWidget(testApp(s));
    await settle(t, 8);
    final film = (await library.movies().first).firstWhere(
      (i) => i.overview != null,
    );
    await _openTitle(t, film.id);
    final was = t.getRect(_key('detail-credits-waiting'));
    library.answer();
    await settle(t, 12);
    expect(_key('detail-credits-waiting'), findsNothing);
    final row = t.getRect(_key('detail-credits'));
    expect(row.bottom, moreOrLessEquals(was.bottom, epsilon: 1));
  });

  for (final (form, size, dpr) in _forms) {
    testWidgets('${form.name}: rows are as tall as those that come', (t) async {
      setSurface(t, size, dpr: dpr);
      final s = await demoServices();
      await t.pumpWidget(
        KeyedSubtree(
          key: ValueKey(form),
          child: testApp(s, formFactor: form),
        ),
      );
      await settle(t);
      Navigator.of(t.element(find.byType(HomeScreen)), rootNavigator: true)
          .push(
            MaterialPageRoute<void>(
              builder: (_) => const Material(
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      WorkWaiting(key: ValueKey('a'), rows: 1),
                      ThingRow(
                        key: ValueKey('b'),
                        title: 'A folder',
                        detail: 'Online',
                        picture: ThingPicture(icon: Icons.folder_rounded),
                      ),
                      SettingsWaiting(key: ValueKey('c'), rows: 1),
                      SettingsTile(
                        key: ValueKey('d'),
                        icon: Icons.folder_rounded,
                        title: 'A folder',
                      ),
                    ],
                  ),
                ),
              ),
            ),
          )
          .ignore();
      await settle(t, 8);
      await settle(t, 4);
      double h(String k) => t.getSize(_key(k)).height;
      expect(h('a'), moreOrLessEquals(h('b'), epsilon: 1), reason: form.name);
      expect(h('c'), moreOrLessEquals(h('d'), epsilon: 1), reason: form.name);
    });
  }
}

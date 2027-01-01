// SPDX-License-Identifier: MPL-2.0
//
// The floating bar and what stands beside it (DSN-053), kept from coming
// back: «Back» to a section whose page is at its top, saved films that cover
// nothing, a scan the page ends above, the words of the menu on a TV with
// large text, the focus that Shift+Tab brings from the bar, a white lens
// after a click, the logo under «Back», and the wheel beside the settings.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_offline.dart';
import 'package:kinolune/fakes/fake_personal_media.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/offline/offline_downloads.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/detail_sections.dart' show GlassBackButton;
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/shell/glass_nav_bar.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:kinolune/widgets/k_panel.dart';
import 'package:kinolune/widgets/logo.dart';
import 'package:kinolune/widgets/sliding_lens.dart' show KLens;
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

Future<void> _show(
  WidgetTester t,
  AppServices services,
  Size size, {
  FormFactor formFactor = FormFactor.desktop,
  Section section = Section.home,
}) async {
  setSurface(t, size);
  await t.pumpWidget(
    testApp(services, formFactor: formFactor, section: section),
  );
  await settle(t, 20);
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

AppShellState _shell(WidgetTester t) => t.state(find.byType(AppShell));

ScrollPosition _page(WidgetTester t) => t
    .stateList<ScrollableState>(pageScrollables())
    .map((s) => s.position)
    .firstWhere((p) => p.hasContentDimensions && p.maxScrollExtent > 0);

/// To the end of a list that finds out its length on the way.
Future<void> _toEnd(WidgetTester t) async {
  final p = _page(t);
  for (var i = 0; i < 6; i++) {
    p.jumpTo(p.maxScrollExtent);
    await settle(t, 3);
  }
}

Future<void> _tab(WidgetTester t, {bool back = false}) async {
  if (back) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await t.sendKeyEvent(LogicalKeyboardKey.tab);
  if (back) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await settle(t, 8);
}

void main() {
  setUpAll(loadAppFonts);

  for (final (size, ff) in const [
    (Size(390, 500), FormFactor.phone),
    (Size(820, 600), FormFactor.phone),
    (Size(1100, 640), FormFactor.desktop),
  ]) {
    testWidgets('Back from a scrolled section opens the bar, $size', (t) async {
      await _show(
        t,
        await demoServices(),
        size,
        formFactor: ff,
        section: Section.movies,
      );
      await t.dragFrom(size.center(Offset.zero), const Offset(0, -200));
      await t.dragFrom(size.center(Offset.zero), const Offset(0, -200));
      await settle(t, 10);
      final shell = _shell(t);
      expect(shell.barsBack.value, isTrue);
      expect(shell.barsOver.value, isTrue);
      shell.back();
      await settle(t, 14);
      expect(shell.section, Section.home);
      expect(shell.barsBack.value, isFalse);
      expect(shell.barsOver.value, isFalse);
      // One press away again.
      final music = size.width < 600
          ? find.bySemanticsLabel(RegExp('Music'))
          : find.byKey(const ValueKey('nav-music'));
      await t.tap(music.hitTestable().first);
      await settle(t, 6);
      expect(shell.section, Section.music);
      await _close(t);
    });
  }

  testWidgets('a tab with too little to scroll has its title whole', (t) async {
    const size = Size(1280, 800);
    await _show(t, await demoServices(), size, section: Section.music);
    final shell = _shell(t);
    final albums = find.byKey(const ValueKey('music-section-albums'));
    await t.dragFrom(size.center(Offset.zero), const Offset(0, -90));
    await settle(t, 6);
    expect(shell.barsOver.value, isTrue);
    await t.tap(albums);
    await settle(t, 14);
    expect(shell.barsOver.value, isFalse);
    expect(shell.barsBack.value, isFalse);
    await _close(t);
  });

  testWidgets('the shade over a scrolled list stays while a film grows', (
    t,
  ) async {
    const size = Size(1440, 900);
    await _show(t, await demoServices(), size, section: Section.movies);
    await t.dragFrom(size.center(Offset.zero), const Offset(0, -200));
    await settle(t, 10);
    final shell = _shell(t);
    expect(shell.barsOver.value, isTrue);
    await t.tap(find.byType(PosterCard).hitTestable().at(3));
    await t.pump();
    await t.pump(const Duration(milliseconds: 60));
    await t.pump(const Duration(milliseconds: 60));
    expect(find.byType(MovieDetailScreen), findsOneWidget);
    expect(shell.barsOver.value, isTrue, reason: 'words of the list in sight');
    await settle(t, 14);
    expect(shell.barsOver.value, isFalse, reason: 'the page is at its top');
    await _close(t);
  });

  testWidgets('a section switched off leaves an open bar behind', (t) async {
    final services = await demoServices();
    await services.setShowTwitch(true);
    await _show(t, services, const Size(1100, 640), section: Section.twitch);
    final shell = _shell(t);
    expect(shell.section, Section.twitch);
    shell.barsBack.value = true;
    shell.barsOver.value = true;
    await settle(t, 4);
    await services.setShowTwitch(false);
    await settle(t, 6);
    expect(shell.section, Section.home);
    expect(shell.barsBack.value, isFalse);
    expect(shell.barsOver.value, isFalse);
    await _close(t);
  });

  for (final (size, ff) in const [
    (Size(1440, 900), FormFactor.desktop),
    (Size(1100, 800), FormFactor.desktop),
    (Size(820, 700), FormFactor.phone),
  ]) {
    testWidgets('downloads cover nothing of a page, $size', (t) async {
      final services = await demoServices(
        offline: OfflineController(FakeOfflineBackend.demo()),
      );
      await _show(t, services, size, formFactor: ff, section: Section.movies);
      expect(services.offline!.visible, isNotEmpty);
      final entry = find.byKey(const ValueKey('nav-downloads'));
      expect(entry.hitTestable(), findsOneWidget);
      expect(
        find.descendant(of: find.byType(GlassNavBar), matching: entry),
        findsOneWidget,
      );
      await _toEnd(t);
      final last = t.getRect(find.byType(PosterCard).last);
      expect(last.bottom, lessThan(size.height));
      expect(
        find.ancestor(of: entry, matching: find.byType(KPanel)),
        findsNothing,
      );
      await t.tap(entry);
      await settle(t, 8);
      expect(find.byKey(const ValueKey('downloads-page')), findsOneWidget);
      await _close(t);
    });
  }

  testWidgets('Downloads that come and go leave the focus where it is', (
    t,
  ) async {
    final backend = FakeOfflineBackend(titles: {'a': 'Arrival'});
    final offline = OfflineController(backend);
    final services = await demoServices(offline: offline);
    await offline.start();
    await _show(t, services, const Size(1440, 900));
    await _tab(t);
    final search = find.byKey(const ValueKey('nav-search'));
    Focus.of(
      t.element(find.descendant(of: search, matching: find.byType(Icon))),
    ).requestFocus();
    await settle(t, 4);
    final node = FocusManager.instance.primaryFocus!;
    expect(node.rect.overlaps(t.getRect(search)), isTrue);
    await offline.download(const OfflineTarget.item('a'));
    await settle(t, 6);
    expect(find.byKey(const ValueKey('nav-downloads')), findsOneWidget);
    expect(FocusManager.instance.primaryFocus, same(node));
    expect(node.rect.overlaps(t.getRect(search)), isTrue);
    await _close(t);
  });

  for (final size in const [Size(1440, 900), Size(1100, 800)]) {
    testWidgets('a page ends above the plate of a scan, $size', (t) async {
      final services = await demoServices(
        library: FakeLibrary.demo(scanStepDelay: const Duration(minutes: 10)),
      );
      await _show(t, services, size, section: Section.movies);
      unawaited(services.scan());
      await settle(t, 6);
      expect(services.scanning, isTrue);
      await _toEnd(t);
      final plate = t.getRect(
        find.byWidgetPredicate((w) => '${w.runtimeType}' == '_ScanPlate'),
      );
      expect(plate.height, greaterThan(20));
      var bottom = 0.0;
      for (final card in t.widgetList(find.byType(PosterCard))) {
        bottom = math.max(bottom, t.getRect(find.byWidget(card)).bottom);
      }
      expect(bottom, lessThanOrEqualTo(plate.top));
      for (var i = 0; i < 40 && services.scanning; i++) {
        await t.pump(const Duration(minutes: 10));
      }
      await settle(t, 6);
      expect(_shell(t).scanHeight.value, 0);
      await _close(t);
    });
  }

  for (final scale in [1.0, 1.15, 1.3]) {
    for (final locale in ['ru', 'uk', 'en']) {
      testWidgets('the menu of a TV says its sections, $locale x$scale', (
        t,
      ) async {
        t.platformDispatcher
          ..localesTestValue = [Locale(locale)]
          ..textScaleFactorTestValue = scale;
        addTearDown(t.platformDispatcher.clearAllTestValues);
        final library = FakeLibrary.demo(scanStepDelay: Duration.zero);
        library.audiobookList.value = [
          const Audiobook(
            key: 'file:aaaa',
            title: 'Book',
            author: 'A',
            sourceId: 1,
            relPath: 'x',
            durationMs: 60000,
            parts: [
              LibraryItem(
                id: 't1',
                kind: ItemKind.track,
                title: 'x',
                filePath: '/x',
                durationMs: 60000,
              ),
            ],
          ),
        ];
        final services = await demoServices(
          library: library,
          personal: FakePersonalMedia.demo(),
        );
        await services.setShowTwitch(true);
        // DSN-073: the fullest bar there is.
        await services.tvMode.setPersonalTab(true);
        await _show(
          t,
          services,
          const Size(960, 540),
          formFactor: FormFactor.tv,
        );
        // DSN-071: the books are a shelf of «Music».
        expect(_shell(t).menuSections, hasLength(8));
        expect(_shell(t).menuSections, isNot(contains(Section.audiobooks)));
        // DSN-064: the search and the settings are pictures, the rest words.
        final glass = t.getRect(find.byKey(const ValueKey('nav-top-glass')));
        final words = <Rect>[];
        for (final s in _shell(t).menuSections) {
          if (s == Section.search || s == Section.settings) continue;
          final word = find.descendant(
            of: find.byKey(ValueKey('tv-tab-${s.name}')),
            matching: find.byType(Text),
          );
          expect(word, findsOneWidget, reason: s.name);
          expect(
            t
                .renderObject<RenderParagraph>(
                  find.descendant(of: word, matching: find.byType(RichText)),
                )
                .didExceedMaxLines,
            isFalse,
            reason: s.name,
          );
          words.add(t.getRect(word));
        }
        expect(words, hasLength(6));
        for (var i = 1; i < words.length; i++) {
          expect(words[i].left - words[i - 1].right, greaterThan(12));
        }
        // The capsule stays between the profile and the clock.
        expect(glass.left, greaterThanOrEqualTo(0));
        expect(
          glass.right,
          lessThan(t.getRect(find.byKey(const ValueKey('nav-tv-clock'))).left),
        );
        await _close(t);
      });
    }
  }

  testWidgets('a TV menu too narrow for its words says the chosen one', (
    t,
  ) async {
    final chosen = ValueNotifier(1);
    addTearDown(chosen.dispose);
    final back = ValueNotifier(false);
    addTearDown(back.dispose);
    final nodes = [for (var i = 0; i < 6; i++) FocusNode()];
    addTearDown(() {
      for (final n in nodes) {
        n.dispose();
      }
    });
    setSurface(t, const Size(420, 200));
    await t.pumpWidget(
      FormFactorScope(
        formFactor: FormFactor.tv,
        child: MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: chosen,
              builder: (context, at, _) => GlassNavBar(
                back: back,
                lead: 130,
                logo: const KinoluneLogo(size: 22),
                selectedTab: at,
                selectedTool: null,
                tools: const [],
                tabs: [
                  for (var i = 0; i < 6; i++)
                    GlassNavItem(
                      icon: Icons.star,
                      label: 'Section $i',
                      focusNode: nodes[i],
                      onTap: () {},
                      onFocus: (f) {
                        if (f) chosen.value = i;
                      },
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    for (final i in [1, 2, 4]) {
      nodes[i].requestFocus();
      await settle(t, 8);
      expect(nodes[i].hasPrimaryFocus, isTrue);
      expect(find.text('Section $i'), findsOneWidget);
      expect(find.byType(Icon), findsNWidgets(5));
      expect(find.byType(KinoluneLogo), findsNothing);
    }
    expect(t.takeException(), isNull);
  });

  for (final (size, scale) in const [
    (Size(1000, 480), 1.0),
    (Size(1280, 680), 2.0),
  ]) {
    testWidgets('Shift+Tab from the bar into a film stays clear of it, $size', (
      t,
    ) async {
      t.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(t.platformDispatcher.clearAllTestValues);
      await _show(
        t,
        await demoServices(
          library: FakeLibrary.demo(
            scanStepDelay: Duration.zero,
            openFilms: true,
          ),
        ),
        size,
        section: Section.movies,
      );
      final poster = find.byType(PosterCard);
      final film = t
          .widgetList<PosterCard>(poster)
          .firstWhere((c) => c.item.kind == ItemKind.movie)
          .item;
      unawaited(
        Navigator.of(t.element(poster.first)).push(
          MaterialPageRoute<void>(
            builder: (_) => MovieDetailScreen(item: film),
          ),
        ),
      );
      await settle(t, 20);
      // Through the page into the bar, and back.
      final back = t.getRect(find.byType(GlassBackButton));
      for (var i = 0; i < 20; i++) {
        if (FocusManager.instance.primaryFocus!.rect == back) break;
        await _tab(t);
      }
      expect(FocusManager.instance.primaryFocus!.rect, back);
      await _tab(t, back: true);
      final node = FocusManager.instance.primaryFocus!;
      expect(
        node.context!.findAncestorWidgetOfExactType<MovieDetailScreen>(),
        isNotNull,
      );
      final bar = t.getRect(find.byType(GlassNavBar));
      expect(node.rect.top, greaterThanOrEqualTo(bar.bottom));
      expect(node.rect.bottom, lessThanOrEqualTo(size.height));
      await _close(t);
    });
  }

  testWidgets('a click takes the white lens off the chosen section', (t) async {
    await _show(t, await demoServices(), const Size(1440, 900));
    await _tab(t);
    final music = find.byKey(const ValueKey('nav-music'));
    Focus.of(t.element(find.descendant(of: music, matching: find.byType(Text))))
        .requestFocus();
    await settle(t, 4);
    await pressKey(t, LogicalKeyboardKey.enter);
    await settle(t, 8);
    expect(_shell(t).section, Section.music);
    final lens = find.byKey(const ValueKey('nav-top-lens'));
    expect(t.widget<KLens>(lens).lit, isTrue);
    final node = FocusManager.instance.primaryFocus;
    // The button goes down on the page: the focus is still in the bar, and is
    // not drawn any more. At the empty edge: held on a track it would open
    // the menu of the track.
    final mouse = await t.startGesture(
      const Offset(6, 500),
      kind: PointerDeviceKind.mouse,
    );
    await settle(t, 6);
    expect(FocusManager.instance.primaryFocus, same(node));
    expect(t.widget<KLens>(lens).lit, isFalse);
    // And the bar steps back again under the wheel.
    _shell(t).barsBack.value = true;
    await settle(t, 10);
    expect(find.byKey(const ValueKey('nav-shows')).hitTestable(), findsNothing);
    await mouse.up();
    // A key that moves the focus shows it again.
    await _tab(t);
    node!.requestFocus();
    await settle(t, 8);
    expect(t.widget<KLens>(lens).lit, isTrue);
    await _close(t);
  });

  testWidgets('the logo is gone when Back takes its place', (t) async {
    await _show(
      t,
      await demoServices(
        library: FakeLibrary.demo(
          scanStepDelay: Duration.zero,
          openFilms: true,
        ),
      ),
      const Size(1440, 900),
      section: Section.movies,
    );
    double logo() => t
        .widget<FadeTransition>(
          find
              .ancestor(
                of: find.byType(KinoluneLogo).first,
                matching: find.byType(FadeTransition),
              )
              .first,
        )
        .opacity
        .value;
    expect(logo(), 1);
    await t.tap(find.byType(PosterCard).hitTestable().first);
    var seen = 0;
    for (var i = 0; i < 30; i++) {
      await t.pump(const Duration(milliseconds: 16));
      if (find.byType(GlassBackButton).evaluate().isEmpty) continue;
      seen++;
      expect(logo(), 0, reason: 'frame $i');
    }
    expect(seen, greaterThan(10));
    await t.tap(find.byType(GlassBackButton));
    await settle(t, 14);
    expect(find.byType(GlassBackButton), findsNothing);
    expect(logo(), 1);
    await _close(t);
  });

  testWidgets('the wheel turns the settings from the edges of the window', (
    t,
  ) async {
    await _show(
      t,
      await demoServices(advancedSettings: true),
      const Size(1920, 900),
      section: Section.settings,
    );
    final list = find.descendant(
      of: find.byKey(const ValueKey('settings-content')),
      matching: find.byType(Scrollable),
    );
    final p = t.state<ScrollableState>(list.first).position;
    expect(p.maxScrollExtent, greaterThan(300));
    for (final x in [1200.0, 1700.0, 1910.0]) {
      p.jumpTo(0);
      await t.pump();
      final mouse = TestPointer(1, PointerDeviceKind.mouse)
        ..hover(Offset(x, 600));
      await t.sendEventToBinding(mouse.scroll(const Offset(0, 120)));
      await settle(t, 4);
      expect(p.pixels, greaterThan(60), reason: 'x = $x');
    }
    // The column itself stays in the middle of the window.
    final words = t.getRect(find.byKey(const ValueKey('settings-search')));
    expect(words.left, closeTo(400 + 32, 2));
    await _close(t);
  });
}

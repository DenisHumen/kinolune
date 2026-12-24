// SPDX-License-Identifier: MPL-2.0
//
// What the reviews of «Glass and light» (DSN-053) found, kept from coming
// back: «Back» after a window changed its size, the focus of a gamepad, a
// screen reader and a bar that stepped back, a swipe overtaken by the
// system's Back, a picture that cannot be read, a light that comes too late,
// the cost of a scroll, the downloads beside the mini player, the shade of a
// bright picture, and glass that stays with its content while it moves.

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_offline.dart';
import 'package:kinolune/offline/offline_downloads.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/platform/key_press.dart' as made;
import 'package:kinolune/screens/detail_sections.dart' show GlassBackButton;
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/shell/section_active.dart';
import 'package:kinolune/theme/backdrop.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/theme/room.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:kinolune/widgets/hero_scrim.dart';
import 'package:kinolune/widgets/k_panel.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';
import 'package:pa_player/pa_player.dart' show NowPlayingBar;

import 'support/test_app.dart';

Future<AppServices> _open(
  WidgetTester t,
  FormFactor ff,
  Size size, {
  Section section = Section.home,
}) async {
  setSurface(t, size);
  final services = await demoServices(
    library: FakeLibrary.demo(scanStepDelay: Duration.zero, openFilms: true),
  );
  await t.pumpWidget(testApp(services, formFactor: ff, section: section));
  await settle(t, 20);
  return services;
}

Future<void> _openFilm(WidgetTester t) async {
  await t.tap(find.byType(PosterCard).hitTestable().first);
  await settle(t, 20);
  expect(find.byType(MovieDetailScreen), findsOneWidget);
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

int _rings() => find
    .byWidgetPredicate(
      (w) =>
          w is AnimatedContainer &&
          w.foregroundDecoration is PaSpectralDecoration &&
          (w.foregroundDecoration! as PaSpectralDecoration).light ==
              PaEdgeLight.focus &&
          (w.foregroundDecoration! as PaSpectralDecoration).opacity > 0,
    )
    .evaluate()
    .length;

void _lightOn() {
  PaAmbientLight.forceMode = PaAmbientMode.still;
  PaRoomField.synchronous = true;
  addTearDown(() {
    PaAmbientLight.forceMode = PaAmbientMode.off;
    PaRoomField.synchronous = false;
    PaRoomField.clear();
  });
}

void main() {
  setUpAll(loadAppFonts);
  final back = find.byType(GlassBackButton).hitTestable();

  group('«Back» stays while a film is open', () {
    for (final (name, a, b) in const [
      ('a phone turned', Size(390, 844), Size(844, 390)),
      ('a split view made wider', Size(500, 1000), Size(820, 1000)),
    ]) {
      testWidgets(name, (t) async {
        await _open(t, FormFactor.phone, a, section: Section.movies);
        await _openFilm(t);
        expect(back, findsOneWidget);
        for (final size in [b, a, b]) {
          setSurface(t, size);
          await settle(t, 6);
          expect(find.byType(MovieDetailScreen), findsOneWidget);
          expect(back, findsOneWidget, reason: '$size');
        }
        await t.tap(back);
        await settle(t, 14);
        expect(find.byType(MovieDetailScreen), findsNothing);
        expect(back, findsNothing);
        await _close(t);
      });
    }

    testWidgets('the sidebar switched on and off', (t) async {
      final services = await _open(
        t,
        FormFactor.desktop,
        const Size(1440, 900),
        section: Section.movies,
      );
      await _openFilm(t);
      expect(back, findsOneWidget);
      for (final sidebar in [true, false]) {
        services.navSidebar.value = sidebar;
        await settle(t, 6);
        expect(back, findsOneWidget, reason: 'sidebar $sidebar');
      }
      await _close(t);
    });
  });

  testWidgets('a gamepad shows the focus it moves', (t) async {
    await _open(t, FormFactor.desktop, const Size(1440, 900));
    expect(_rings(), 0);
    for (var i = 0; i < 2; i++) {
      made.pressKey(
        LogicalKeyboardKey.arrowDown,
        PhysicalKeyboardKey.arrowDown,
      );
      await settle(t, 8);
    }
    expect(_rings(), 1);
    await _close(t);
  });

  for (final (name, ff, size, label) in const [
    ('computer', FormFactor.desktop, Size(1440, 900), 'Music'),
    ('tablet', FormFactor.phone, Size(820, 1180), 'Music'),
    ('phone', FormFactor.phone, Size(390, 844), 'Music'),
  ]) {
    testWidgets('a screen reader opens a section of a bar that stepped back, '
        '$name', (t) async {
      final semantics = t.ensureSemantics();
      await _open(t, ff, size);
      await t.dragFrom(size.center(Offset.zero), const Offset(0, -350));
      await settle(t, 14);
      final shell = t.state<AppShellState>(find.byType(AppShell));
      expect(shell.barsBack.value, isTrue);
      final node = find.semantics.byPredicate(
        (n) =>
            n.label.split('\n').first == label &&
            n.getSemanticsData().hasAction(SemanticsAction.tap),
      );
      expect(node, findsOne);
      t.semantics.tap(node);
      await settle(t, 10);
      expect(shell.section, Section.music);
      semantics.dispose();
      await _close(t);
    });
  }

  testWidgets('a swipe overtaken by the system Back leaves no page behind', (
    t,
  ) async {
    await _open(
      t,
      FormFactor.phone,
      const Size(390, 844),
      section: Section.movies,
    );
    await _openFilm(t);
    final page = find.byType(MovieDetailScreen, skipOffstage: false);
    final nav = Navigator.of(t.element(page));
    final finger = await t.startGesture(const Offset(4, 500));
    for (var i = 0; i < 4; i++) {
      await finger.moveBy(const Offset(25, 0));
      await t.pump(const Duration(milliseconds: 16));
    }
    expect(nav.userGestureInProgress, isTrue);
    nav.pop();
    await t.pump(const Duration(milliseconds: 60));
    await finger.moveBy(const Offset(-10, 0));
    await t.pump(const Duration(milliseconds: 16));
    await finger.up();
    await settle(t, 20);
    expect(page, findsNothing);
    expect(nav.userGestureInProgress, isFalse);
    // The list answers again, and the page under it was not closed.
    await _openFilm(t);
    await _close(t);
  });

  group('the light', () {
    Widget lit({
      required Object art,
      required PaRoomField? Function(double) peek,
      required Future<PaRoomField?> Function(double) load,
      bool active = true,
      ScrollController? scroll,
    }) => MaterialApp(
      home: KBackdrop(
        child: SectionActive(
          active: active,
          child: SingleChildScrollView(
            controller: scroll,
            child: Column(
              children: [
                KRoomSource(
                  art: art,
                  peek: peek,
                  load: load,
                  child: const SizedBox(height: 300, width: 800),
                ),
                const SizedBox(height: 3000),
              ],
            ),
          ),
        ),
      ),
    );
    Future<PaRoomField> field(WidgetTester t, Color c) async =>
        (await t.runAsync(() => PaRoomField.solid(c, 1.6, .012)))!;
    KRoom room(WidgetTester t) =>
        KRoom.maybeOf(t.element(find.byType(KRoomSource)))!;

    testWidgets('a picture that cannot be read is asked for once', (t) async {
      _lightOn();
      setSurface(t, const Size(800, 600));
      final red = await field(t, const Color(0xFFFF0000));
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      var loads = 0;
      await t.pumpWidget(
        lit(
          art: 'red',
          peek: (_) => red,
          load: (_) async => red,
          scroll: scroll,
        ),
      );
      await settle(t, 14);
      expect(room(t).lamps.$2!.gain, greaterThan(.9));
      await t.pumpWidget(
        lit(
          art: 'broken',
          peek: (_) => null,
          load: (_) async {
            loads++;
            return null;
          },
          scroll: scroll,
        ),
      );
      await settle(t, 14);
      expect(loads, 1);
      for (var i = 1; i <= 30; i++) {
        scroll.jumpTo(i * 5.0);
        await t.pump(const Duration(milliseconds: 16));
      }
      expect(loads, 1);
      expect(
        room(t).lamps.$2!.gain,
        0,
        reason: 'not the light of the film before',
      );
    });

    testWidgets('one that comes after its page was left stays out', (t) async {
      _lightOn();
      setSurface(t, const Size(800, 600));
      final red = await field(t, const Color(0xFFFF0000));
      final blue = await field(t, const Color(0xFF0000FF));
      final late_ = Completer<PaRoomField?>();
      Future<void> show(String art, {bool active = true}) async {
        await t.pumpWidget(
          lit(
            art: art,
            peek: (_) => art == 'red' ? red : null,
            load: (_) => late_.future,
            active: active,
          ),
        );
        await settle(t, 14);
      }

      await show('red');
      await show('blue');
      await show('blue', active: false);
      expect(room(t).lamps.$2!.gain, closeTo(KRoom.quietGain, .01));
      late_.complete(blue);
      await settle(t, 14);
      expect(room(t).lamps.$2!.gain, closeTo(KRoom.quietGain, .01));
      expect(room(t).lamps.$2!.field, same(red));
    });

    test(
      'small text keeps 4.5:1 on the page and on a panel, every palette',
      () {
        addTearDown(() => KColors.palette = KColors.defaultPalette);
        for (final p in PaPalette.values.values) {
          KColors.palette = p;
          final ceiling = roomCeiling;
          // Enough of it left for a film to be seen on the page.
          expect(ceiling, greaterThan(.005), reason: p.name);
          for (final film in const [
            Color(0xFFFFFFFF),
            Color(0xFFFFC040),
            Color(0xFFFF2010),
            Color(0xFF2040FF),
            Color(0xFF30E060),
          ]) {
            final rgba = Uint8List.fromList([
              for (var i = 0; i < 16 * 9; i++)
                for (final c in [film.r, film.g, film.b, 1.0])
                  (c * 255).round(),
            ]);
            final f = PaRoomField.compute(rgba, 16, 9, 1.78, ceiling);
            var worst = double.infinity;
            for (var i = 0; i < f.length; i += 4) {
              double v(int k) =>
                  math.pow(f[i + k] / 255, 2) * PaRoomField.scale;
              final b = KColors.bgBase;
              final page = Color.from(
                alpha: 1,
                red: b.r + v(0) * (1 - b.r),
                green: b.g + v(1) * (1 - b.g),
                blue: b.b + v(2) * (1 - b.b),
              );
              for (final on in [page, Color.alphaBlend(KPanel.matte, page)]) {
                worst = math.min(
                  worst,
                  PaContrast.ratio(
                    Color.alphaBlend(KColors.textSecondary, on),
                    on,
                  ),
                );
              }
            }
            expect(worst, greaterThanOrEqualTo(4.5), reason: '${p.name} $film');
          }
        }
      },
    );
  });

  for (final (ff, size, most) in const [
    (FormFactor.phone, Size(390, 844), 1500),
    (FormFactor.desktop, Size(1440, 900), 1700),
  ]) {
    testWidgets('a scroll does not build the bar again and again, '
        '${ff.name}', (t) async {
      await _open(t, ff, size);
      var built = 0, items = 0;
      debugOnRebuildDirtyWidget = (e, _) {
        built++;
        final name = '${e.widget.runtimeType}';
        if (name == '_Tab' || name == '_Item') items++;
      };
      final finger = await t.startGesture(size.center(Offset.zero));
      for (var i = 0; i < 40; i++) {
        await finger.moveBy(const Offset(0, -10));
        await t.pump(const Duration(milliseconds: 16));
      }
      await finger.up();
      debugOnRebuildDirtyWidget = null;
      expect(
        t.state<AppShellState>(find.byType(AppShell)).barsBack.value,
        isTrue,
      );
      // Two frames may build them: the step back and a change of the choice.
      expect(items, lessThanOrEqualTo(16));
      expect(built, lessThan(most));
      await _close(t);
    });
  }

  for (final size in const [
    Size(1280, 800),
    Size(1440, 900),
    Size(1920, 1080),
    Size(820, 1180),
  ]) {
    testWidgets('downloads stand clear of the mini player, $size', (t) async {
      setSurface(t, size);
      final offline = OfflineController(
        FakeOfflineBackend(titles: {'a': 'Arrival'}),
      );
      final services = await demoServices(offline: offline);
      await offline.start();
      await t.pumpWidget(
        testApp(
          services,
          section: Section.music,
          formFactor: size.width < 900 ? FormFactor.phone : FormFactor.desktop,
        ),
      );
      await settle(t);
      final album = find.text('Nocturne Avenue').last;
      await Scrollable.ensureVisible(t.element(album), alignment: .5);
      await settle(t, 4);
      await t.tap(album);
      await settle(t);
      await t.tap(find.text('Play'));
      await settle(t, 3);
      await offline.download(const OfflineTarget.item('a'));
      await settle(t, 6);
      final bar = t.getRect(find.byType(NowPlayingBar));
      final plate = find.ancestor(
        of: find.byKey(const ValueKey('nav-downloads')),
        matching: find.byType(KPanel),
      );
      expect(plate, findsOneWidget);
      expect(bar.overlaps(t.getRect(plate)), isFalse);
      expect(
        find.byKey(const ValueKey('nav-downloads')).hitTestable(),
        findsOneWidget,
      );
      services.music.pause();
      await settle(t, 2);
      await _close(t);
    });
  }

  // A band of light across a white picture is what two ramps with a clear
  // window between them make: in any column the picture may only get darker
  // on its way down.
  for (final (name, ff, size, hero) in const [
    ('Home, computer', FormFactor.desktop, Size(1440, 900), 621.0),
    ('Movies, computer', FormFactor.desktop, Size(1440, 900), 342.0),
    ('Movies, TV', FormFactor.tv, Size(960, 540), 216.0),
    ('Home, TV', FormFactor.tv, Size(960, 540), 400.0),
    ('film, phone', FormFactor.phone, Size(390, 844), 540.0),
  ]) {
    testWidgets('no band across a white picture, $name', (t) async {
      setSurface(t, size);
      final key = GlobalKey();
      await t.pumpWidget(
        FormFactorScope(
          formFactor: ff,
          child: MaterialApp(
            theme: buildKinoluneTheme(ff),
            home: Align(
              alignment: Alignment.topCenter,
              child: RepaintBoundary(
                key: key,
                child: SizedBox(
                  width: size.width,
                  height: hero,
                  child: const ColoredBox(
                    color: Color(0xFFFFFFFF),
                    child: HeroGlare(
                      glare: PaArtGlare.unknown,
                      child: HeroScrim(words: 600),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final box =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final data = await t.runAsync(
        () async => (await box.toImage()).toByteData(),
      );
      for (final share in [.03, .2, .4, .6, .8, .95]) {
        final x = (size.width * share).round();
        var before = 255;
        for (var y = 1; y < hero - 1; y += 2) {
          final v = data!.getUint8((y * size.width.round() + x) * 4 + 1);
          expect(v, lessThanOrEqualTo(before + 2), reason: '$x, $y');
          before = math.min(before, v);
        }
      }
    });
  }

  testWidgets('the glass of a film page lies under its buttons in every '
      'frame of the opening', (t) async {
    PaLiquidGlass.debugFilter = ui.ImageFilter.blur(sigmaX: 1);
    addTearDown(() => PaLiquidGlass.debugFilter = null);
    await _open(
      t,
      FormFactor.phone,
      const Size(390, 844),
      section: Section.movies,
    );
    await t.tap(find.byType(PosterCard).hitTestable().first);
    await t.pump();
    var checked = 0;
    for (var i = 0; i < 40; i++) {
      await t.pump(const Duration(milliseconds: 16));
      for (final e
          in find
              .descendant(
                of: find.byType(MovieDetailScreen),
                matching: find.byType(PaLiquidBackdrop),
              )
              .evaluate()) {
        final box = e.renderObject! as RenderPaLiquidBackdrop;
        final lens = box.debugLensRect;
        if (lens == null) continue; // Not painted yet: the words fade in.
        final at = MatrixUtils.transformRect(
          box.getTransformTo(null),
          Offset.zero & box.size,
        );
        expect((lens.topLeft - at.topLeft).distance, lessThan(.01));
        expect((lens.bottomRight - at.bottomRight).distance, lessThan(.01));
        checked++;
      }
    }
    expect(checked, greaterThan(20));
    await _close(t);
  });
}

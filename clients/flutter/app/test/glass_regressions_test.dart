// SPDX-License-Identifier: MPL-2.0
//
// What the reviews of «Glass and light» (DSN-053) found, kept from coming
// back: «Back» after a window changed its size, the focus of a gamepad, a
// screen reader and a bar that stepped back, a swipe overtaken by the
// system's Back, a picture that cannot be read, a light that comes too late,
// the cost of a scroll, the shade of a bright picture, and glass that stays
// with its content while it moves.

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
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
import 'package:kinolune/widgets/artwork.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:kinolune/widgets/hero_scrim.dart';
import 'package:kinolune/widgets/k_panel.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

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

  testWidgets('the focused card of a TV stands whole on the screen', (t) async {
    await _open(t, FormFactor.tv, const Size(960, 540));
    final page = t.state<ScrollableState>(pageScrollables().first).position;
    await pressKey(t, LogicalKeyboardKey.arrowDown);
    final button = FocusManager.instance.primaryFocus!;
    expect(page.pixels, 0);
    for (var row = 0; row < 3; row++) {
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      await settle(t, 14);
      final node = FocusManager.instance.primaryFocus!;
      // The row holds the caption of its cards.
      final box =
          Scrollable.of(
                node.context!,
                axis: Axis.horizontal,
              ).context.findRenderObject()!
              as RenderBox;
      final bottom = box.localToGlobal(Offset(0, box.size.height)).dy;
      expect(bottom, lessThanOrEqualTo(540 - 24), reason: 'row $row');
      expect(node.rect.top, greaterThan(60), reason: 'row $row');
    }
    // Back at the banner it is whole again.
    await pressKey(t, LogicalKeyboardKey.arrowUp, times: 3);
    await settle(t, 14);
    expect(FocusManager.instance.primaryFocus, button);
    expect(page.pixels, 0);
    await _close(t);
  });

  for (final lang in const ['uk', 'ru', 'en']) {
    for (final width in const [320.0, 360.0, 390.0]) {
      testWidgets('the main button of a film keeps its words, '
          '$lang ${width.round()}', (t) async {
        setSurface(t, Size(width, 844));
        final services = await demoServices(
          library: FakeLibrary.demo(
            scanStepDelay: Duration.zero,
            openFilms: true,
          ),
        );
        services.locale.value = Locale(lang);
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        await t.pumpWidget(
          testApp(
            services,
            formFactor: FormFactor.phone,
            section: Section.movies,
          ),
        );
        await settle(t, 20);
        await _openFilm(t);
        final label = find.descendant(
          of: find.byKey(detailPlayKey),
          matching: find.byType(RichText),
        );
        for (final scale in const [1.0, 1.15, 1.3, 1.5, 1.75, 2.0]) {
          t.platformDispatcher.textScaleFactorTestValue = scale;
          await settle(t, 6);
          final words = [
            for (final e in label.evaluate())
              if ((e.widget as RichText).text.toPlainText().contains(':')) e,
          ].single;
          final text = words.renderObject! as RenderParagraph;
          expect(
            text.didExceedMaxLines,
            isFalse,
            reason: '${text.text.toPlainText()} at $scale',
          );
          final pill = t.getRect(find.byKey(detailPlayKey));
          final at = text.localToGlobal(Offset.zero) & text.size;
          expect(at.right, lessThanOrEqualTo(pill.right), reason: '$scale');
          if (scale == 1) {
            expect(at.center.dx, moreOrLessEquals(pill.center.dx, epsilon: 1));
          }
        }
        await _close(t);
      });
    }
  }

  testWidgets('the title of a drawn poster stays readable', (t) async {
    double sizeOf(String title) => t
        .widget<Text>(
          find.descendant(
            of: find.byKey(ValueKey(title)),
            matching: find.byType(Text),
          ),
        )
        .style!
        .fontSize!;
    const cases = {
      '千と千尋の神隠しとても長い日本語の題名です': 110.0,
      'Donaudampfschifffahrtselektrizitätenhauptbetriebswerkbauunter': 110.0,
      'Перепідпорядкування': 60.0,
      'the.quiet.orbit.2024.1080p.web.x265': 110.0,
    };
    await t.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Wrap(
          children: [
            for (final MapEntry(key: title, value: w) in cases.entries)
              SizedBox(
                key: ValueKey(title),
                width: w,
                height: w * 1.5,
                child: GeneratedArt(
                  seed: title,
                  style: ArtStyle.poster,
                  title: title,
                ),
              ),
          ],
        ),
      ),
    );
    for (final title in cases.keys) {
      expect(sizeOf(title), greaterThanOrEqualTo(8), reason: title);
    }
    // Script without spaces and joined words keep the usual size.
    expect(sizeOf(cases.keys.first), 110 * .115);
    expect(sizeOf(cases.keys.last), 110 * .115);
  });

  test('the hills of drawn art reach the edge at any width', () async {
    for (final w in const [205.0, 300.0, 333.0, 410.0]) {
      final rec = ui.PictureRecorder();
      paintGeneratedArt(Canvas(rec), Size(w, 120), 'orbit', ArtStyle.backdrop);
      final image = await rec.endRecording().toImage(w.toInt(), 120);
      final data = (await image.toByteData())!;
      int at(int x, int channel) =>
          data.getUint8((118 * image.width + x) * 4 + channel);
      // Low down the front hill covers everything: one even colour.
      for (var c = 0; c < 3; c++) {
        expect(
          at(image.width - 1, c),
          closeTo(at(image.width ~/ 2, c), 3),
          reason: '$w',
        );
      }
      image.dispose();
    }
  });

  testWidgets('the name under a round picture is not cut, Twitch', (t) async {
    for (final (ff, size) in const [
      (FormFactor.desktop, Size(1440, 900)),
      (FormFactor.phone, Size(390, 844)),
    ]) {
      setSurface(t, size);
      for (final lang in const ['en', 'ru', 'uk']) {
        final services = await twitchServices();
        services.locale.value = Locale(lang);
        await t.pumpWidget(
          testApp(services, formFactor: ff, section: Section.twitch),
        );
        await settle(t, 20);
        await t.ensureVisible(
          find.byKey(const ValueKey('twitch-row-favorites')),
        );
        await settle(t, 4);
        final add = find.byKey(const ValueKey('twitch-favorite-add'));
        await t.scrollUntilVisible(
          add,
          120,
          scrollable: find.descendant(
            of: find.byKey(const ValueKey('twitch-row-favorites')),
            matching: find.byType(Scrollable),
          ),
        );
        final words = find.descendant(of: add, matching: find.byType(Text));
        expect(
          find.ancestor(
            of: words,
            matching: find.descendant(
              of: add,
              matching: find.byType(ClipRRect),
            ),
          ),
          findsNothing,
          reason: '$lang $ff: the round clip of the picture',
        );
        final text = t.renderObject<RenderParagraph>(
          find.descendant(of: words, matching: find.byType(RichText)),
        );
        expect(text.didExceedMaxLines, isFalse, reason: '$lang $ff');
        await _close(t);
      }
    }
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

  testWidgets('with a screen reader on the bar does not step back', (t) async {
    await _open(t, FormFactor.phone, const Size(390, 844));
    final shell = t.state<AppShellState>(find.byType(AppShell));
    await t.dragFrom(const Offset(195, 422), const Offset(0, -350));
    await settle(t, 14);
    expect(shell.barsBack.value, isTrue);
    t.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(accessibleNavigation: true);
    addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await settle(t, 14);
    expect(shell.barsBack.value, isFalse);
    await t.dragFrom(const Offset(195, 422), const Offset(0, -200));
    await settle(t, 14);
    expect(shell.barsBack.value, isFalse);
    await _close(t);
  });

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

    testWidgets('pages that leave in one frame are not asked for their '
        'pictures any more', (t) async {
      _lightOn();
      setSurface(t, const Size(800, 600));
      var gone = false;
      final late = <String>[];
      Widget page(String art) => KRoomSource(
        art: art,
        peek: (_) {
          if (gone) late.add(art);
          return null;
        },
        load: (_) async => null,
        child: const SizedBox(height: 100, width: 800),
      );
      // Not on screen, as under another page, and without a picture: the next
      // in line is asked for its own as soon as one leaves.
      Widget app(List<Widget> pages) => MaterialApp(
        home: KBackdrop(
          child: SectionActive(active: false, child: Column(children: pages)),
        ),
      );
      await t.pumpWidget(app([page('one'), page('two'), page('three')]));
      await settle(t, 14);
      gone = true;
      await t.pumpWidget(app(const []));
      await settle(t, 4);
      expect(late, isEmpty);
    });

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

// SPDX-License-Identifier: MPL-2.0
//
// Glass and light (DSN-053): the focus is drawn only once a key moved it,
// the picture on the screen is the lamp of the page and a page without one
// keeps its quiet light, the ring of the main button shows what was watched,
// and the quiet version has no light and no blur.

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/theme/room.dart';
import 'package:kinolune/tv_mode/parts/tv_parts.dart' show TvRim;
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:kinolune/widgets/hero_art.dart' show HeroFadeOut;
import 'package:kinolune/widgets/hero_scrim.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import 'support/test_app.dart';

Future<void> _pump(
  WidgetTester t, {
  FormFactor ff = FormFactor.desktop,
  Size size = const Size(1440, 900),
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
    ),
  );
  await settle(t, 20);
}

Future<void> _load(WidgetTester t) async {
  for (var i = 0; i < 6; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    await settle(t, 3);
  }
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

/// The focus rings on screen.
int _rings(WidgetTester t) => find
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

void main() {
  setUpAll(loadAppFonts);

  testWidgets('computer: the ring of the focus comes with a key, goes with '
      'a click', (t) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    setSurface(t, const Size(800, 600));
    await t.pumpWidget(
      MaterialApp(
        home: KeepFocusVisible(
          child: Scaffold(
            body: Column(
              children: [
                KButton(
                  label: 'one',
                  autofocus: true,
                  focusNode: node,
                  onPressed: () {},
                ),
                KButton(label: 'two', onPressed: () {}),
              ],
            ),
          ),
        ),
      ),
    );
    await settle(t, 4);
    expect(node.hasFocus, isTrue);
    expect(_rings(t), 0, reason: 'opened with a mouse');
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await settle(t, 4);
    expect(_rings(t), 1);
    await t.tapAt(const Offset(700, 500), kind: PointerDeviceKind.mouse);
    await settle(t, 4);
    expect(_rings(t), 0);
  });

  testWidgets('TV: the focus is always drawn', (t) async {
    await _pump(t, ff: FormFactor.tv, size: const Size(960, 540));
    await pressKey(t, LogicalKeyboardKey.arrowDown);
    await settle(t, 8);
    // A picture has the white rim of the TV mode, everything else the ring.
    final rims = find
        .byWidgetPredicate((w) => w is TvRim && w.focused)
        .evaluate()
        .length;
    expect(_rings(t) + rims, 1);
    await _close(t);
  });

  for (final (name, ff, size) in const [
    ('computer', FormFactor.desktop, Size(1440, 900)),
    ('phone', FormFactor.phone, Size(390, 844)),
    ('TV', FormFactor.tv, Size(960, 540)),
  ]) {
    testWidgets(
      'the film lights the page, Settings keep a quiet light, $name',
      (t) async {
        PaAmbientLight.forceMode = PaAmbientMode.still;
        PaRoomField.synchronous = true;
        addTearDown(() {
          PaAmbientLight.forceMode = PaAmbientMode.off;
          PaRoomField.synchronous = false;
          PaRoomField.clear();
        });
        await _pump(t, ff: ff, size: size);
        await _load(t);
        final room = KRoom.maybeOf(
          t.element(find.byType(KRoomSource, skipOffstage: false).first),
        )!;
        final (_, lit) = room.lamps;
        expect(lit, isNotNull);
        expect(lit!.gain, greaterThan(.9));
        expect(lit.screen.width, closeTo(size.width, 1));
        t.state<AppShellState>(find.byType(AppShell)).select(Section.settings);
        await settle(t, 30);
        await _load(t);
        final (_, quiet) = room.lamps;
        expect(quiet!.field, same(lit.field), reason: 'the light of the film');
        expect(quiet.gain, closeTo(KRoom.quietGain, .01));
        await _close(t);
      },
    );
  }

  testWidgets('light off («Reduce transparency»): an even page', (t) async {
    await _pump(t); // The tests' own mode: light off.
    await _load(t);
    final box = find
        .descendant(
          of: find.byType(KRoomBackdrop),
          matching: find.byType(CustomPaint),
        )
        .first;
    expect(t.renderObject(box), paints..rect(color: KColors.bgBase));
    await _close(t);
  });

  // Words of a hero over a white picture, the worst there is, and over
  // darker ones, where the shade is weaker.
  for (final (name, ff, size, hero, from, words) in [
    // Name, form, window, height of the hero, share where its fade begins,
    // where the words stand (px across, shares of the height).
    (
      'Home, computer',
      FormFactor.desktop,
      const Size(1440, 900),
      666.0,
      .42,
      const Rect.fromLTRB(32, .58, 632, .9),
    ),
    (
      'film, computer',
      FormFactor.desktop,
      const Size(1440, 900),
      756.0,
      .62,
      const Rect.fromLTRB(32, .66, 732, .99),
    ),
    (
      'Home, TV',
      FormFactor.tv,
      const Size(960, 540),
      400.0,
      .42,
      const Rect.fromLTRB(40, .58, 560, .95),
    ),
    (
      'film, TV',
      FormFactor.tv,
      const Size(960, 540),
      486.0,
      .62,
      const Rect.fromLTRB(40, .6, 640, .99),
    ),
    (
      'Home, phone',
      FormFactor.phone,
      const Size(390, 844),
      506.0,
      .42,
      const Rect.fromLTRB(16, .74, 374, .99),
    ),
    (
      'film, phone',
      FormFactor.phone,
      const Size(390, 844),
      540.0,
      .62,
      const Rect.fromLTRB(16, .66, 374, .99),
    ),
  ]) {
    for (final tone in const [0xFF, 0xD0, 0xA8, 0x80, 0x60]) {
      testWidgets('words over a picture of tone $tone keep 4.5:1, $name', (
        t,
      ) async {
        setSurface(t, size);
        final key = GlobalKey();
        await t.pumpWidget(
          FormFactorScope(
            formFactor: ff,
            child: MaterialApp(
              theme: buildKinoluneTheme(ff),
              home: RepaintBoundary(
                key: key,
                child: ColoredBox(
                  color: KColors.bgBase,
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: SizedBox(
                      height: hero,
                      width: size.width,
                      child: HeroFadeOut(
                        from: from,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            ColoredBox(
                              color: Color.fromARGB(255, tone, tone, tone),
                            ),
                            HeroGlare(
                              glare: PaArtGlare(
                                start: tone / 255,
                                all: tone / 255,
                              ),
                              child: HeroScrim(words: words.right),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final data = await t.runAsync(() async {
          final image = await boundary.toImage();
          return image.toByteData();
        });
        var worst = double.infinity;
        var at = Offset.zero;
        for (var y = words.top; y <= words.bottom; y += .02) {
          for (var x = words.left; x <= words.right; x += 12) {
            final px = x.round(), py = (y * hero).round();
            final o = (py * size.width.round() + px) * 4;
            final c = Color.fromARGB(
              255,
              data!.getUint8(o),
              data.getUint8(o + 1),
              data.getUint8(o + 2),
            );
            final r = PaContrast.ratio(textOnHero, c);
            if (r < worst) {
              worst = r;
              at = Offset(x, y);
            }
          }
        }
        expect(worst, greaterThanOrEqualTo(4.5), reason: '$worst at $at');
      });
    }
  }

  testWidgets('the ring of the main button is the watched share', (t) async {
    await _pump(t);
    final ring = t.widget<PaMoonRing>(
      find
          .descendant(
            of: find.byKey(const ValueKey('home-hero-play')),
            matching: find.byType(PaMoonRing),
          )
          .first,
    );
    expect(ring.progress, inExclusiveRange(0, 1));
    await _close(t);
  });
}

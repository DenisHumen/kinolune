// SPDX-License-Identifier: MPL-2.0
//
// Glass and light (DSN-053): the focus is drawn only once a key moved it,
// the picture on the screen is the lamp of the page and a page without one
// keeps its quiet light, the ring of the main button shows what was watched,
// and the quiet version has no light and no blur.

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/theme/room.dart';
import 'package:kinolune/widgets/focusable.dart';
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
    expect(_rings(t), 1);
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

  testWidgets('«Reduce transparency»: an even page, no lamp', (t) async {
    PaRoomField.clear();
    await _pump(t); // The tests' own mode: light off.
    await _load(t);
    expect(PaRoomField.pending, 0);
    final room = KRoom.maybeOf(
      t.element(find.byType(KRoomSource, skipOffstage: false).first),
    )!;
    expect(room.lamps, (null, null));
    await _close(t);
  });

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

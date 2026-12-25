// SPDX-License-Identifier: MPL-2.0
//
// UI-076: on Windows the lens and the blur of the glass come 1.5 s after the
// first screen. A menu or a notice opened before that is readable over a
// white and over a black picture alike.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/notices/in_app_notices.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/long_press_menu.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show
        PaGlass,
        PaGlassLevel,
        PaGlassSchemeLevel,
        PaGlassSettings,
        PaLiquidGlass;

import 'support/test_app.dart';

double _contrast(Color fg, Color bg) {
  final a = Color.alphaBlend(fg, bg).computeLuminance() + .05;
  final b = bg.computeLuminance() + .05;
  return a > b ? a / b : b / a;
}

/// What is under [text] of a panel that is [veil]: a button and the row
/// under the focus have a fill of their own.
Color _under(Element text, Element panel, Color veil) {
  final fills = <Color>[];
  text.visitAncestorElements((e) {
    if (e == panel) return false;
    final fill = switch (e.widget) {
      DecoratedBox(decoration: BoxDecoration(:final color?)) => color,
      DecoratedBox(decoration: ShapeDecoration(:final color?)) => color,
      ColoredBox(:final color) => color,
      Material(:final color?, type: != MaterialType.transparency) => color,
      _ => null,
    };
    if (fill != null) fills.add(fill);
    return true;
  });
  return fills.reversed.fold(veil, (under, c) => Color.alphaBlend(c, under));
}

/// Checks every text on the glass panels of the page against what is under
/// it: the veil without a lens over [picture]. Returns how many there were.
int _checkTexts(WidgetTester t, Color picture) {
  var texts = 0;
  for (final glass in find.byType(PaGlass).evaluate()) {
    final level = (glass.widget as PaGlass).level;
    if (level == PaGlassLevel.thin) continue;
    final veil = PaGlassSettings.schemeOf(glass).level(level).fallback;
    final panel = find.byElementPredicate((e) => e == glass);
    // What is painted, not only what the tokens say.
    expect(
      find.descendant(
        of: panel,
        matching: find.byWidgetPredicate(
          (w) => '${w.runtimeType}' == 'PaLiquidBackdrop',
        ),
      ),
      paints..rrect(color: veil),
    );
    final solid = Color.alphaBlend(veil, picture);
    for (final e
        in find
            .descendant(of: panel, matching: find.byType(RichText))
            .evaluate()) {
      final span = (e.widget as RichText).text;
      final colour = span.style?.color;
      if (colour == null || span.toPlainText().trim().isEmpty) continue;
      final under = _under(e, glass, solid);
      // An icon font: WCAG asks 3:1 of icons.
      final icon = span.style?.fontFamily?.contains('Icons') ?? false;
      texts++;
      expect(
        _contrast(colour, under),
        greaterThanOrEqualTo(icon ? 3 : 4.5),
        reason: '«${span.toPlainText()}» on $under',
      );
    }
  }
  return texts;
}

void main() {
  setUpAll(loadAppFonts);
  setUp(() {
    PaLiquidGlass.debugAvailable = true;
    PaLiquidGlass.strength.value = 0;
  });
  tearDown(PaLiquidGlass.reset);

  /// The app with a page that is [picture] all over, and [child] on it.
  Future<BuildContext> page(WidgetTester t, Color picture, Widget child) async {
    setSurface(t, const Size(1280, 800));
    await t.pumpWidget(testApp(await demoServices()));
    await settle(t, 4);
    final under = t.element(find.byType(AppShell));
    unawaited(
      Navigator.of(under, rootNavigator: true).push(
        PageRouteBuilder<void>(
          transitionDuration: Duration.zero,
          pageBuilder: (_, _, _) => Material(
            color: picture,
            child: Center(
              child: KeyedSubtree(key: const ValueKey('page'), child: child),
            ),
          ),
        ),
      ),
    );
    await settle(t, 4);
    return t.element(find.byKey(const ValueKey('page')));
  }

  Future<void> end(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  for (final picture in [Colors.white, Colors.black]) {
    final over = picture == Colors.white ? 'white' : 'black';

    testWidgets('a menu over $over', (t) async {
      final context = await page(t, picture, const SizedBox());
      unawaited(
        showLongPressMenu<int>(
          context,
          label: 'menu',
          origin: const Offset(400, 300),
          preview: const LongPressMenuPreview(
            art: ColoredBox(color: Colors.black),
            title: 'Film',
            subtitle: '2026',
          ),
          sections: const [
            [
              LongPressMenuAction(
                value: 1,
                key: ValueKey('menu-play'),
                icon: Icons.play_arrow,
                label: 'Play',
              ),
              LongPressMenuAction(
                value: 2,
                key: ValueKey('menu-delete'),
                icon: Icons.delete,
                label: 'Delete',
                destructive: true,
              ),
            ],
          ],
        ),
      );
      await settle(t, 6);
      expect(find.text('Play'), findsOneWidget);
      expect(_checkTexts(t, picture), greaterThanOrEqualTo(4));
      await end(t);
    });

    testWidgets('a notice over $over', (t) async {
      final context = await page(t, picture, const SizedBox());
      // The one that floats over everything; the cards of Home are matte
      // panels of the page and have no lens to wait for (DSN-053).
      Services.read(context).notices.post(
        InAppNotice(
          id: 'film',
          kind: InAppNoticeKind.library,
          title: (_) => 'A new film',
          body: (_) => 'Added just now',
          onAction: (_) {},
        ),
      );
      await settle(t, 6);
      expect(_checkTexts(t, picture), greaterThanOrEqualTo(2));
      await end(t);
    });
  }
}

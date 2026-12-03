// SPDX-License-Identifier: MPL-2.0
//
// DSN-021: EmptyState draws the DSN-016 illustration for its theme, hides it
// from screen readers, falls back to the icon in tight spaces and shows it at
// once under Reduce Motion.

import 'dart:io';

import 'package:kinolune/widgets/cards.dart';
import 'package:kinolune/widgets/empty_art.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Widget _host(
  Widget child, {
  Brightness brightness = Brightness.dark,
  bool reduceMotion = false,
}) => MaterialApp(
  theme: ThemeData(brightness: brightness),
  home: MediaQuery(
    data: MediaQueryData(
      size: const Size(800, 600),
      disableAnimations: reduceMotion,
    ),
    child: Scaffold(body: child),
  ),
);

void main() {
  test('every illustration exists in both schemes without nested <svg>', () {
    for (final art in EmptyArt.values) {
      for (final b in Brightness.values) {
        final f = File(art.asset(b));
        expect(f.existsSync(), isTrue, reason: f.path);
        final svg = f.readAsStringSync();
        // flutter_svg does not place nested <svg> elements.
        expect(RegExp(r'<svg\b').allMatches(svg).length, 1, reason: f.path);
      }
    }
  });

  test('the scheme follows the theme brightness', () {
    expect(
      EmptyArt.music.asset(Brightness.light),
      'assets/empty-states/light/music.svg',
    );
    expect(
      EmptyArt.music.asset(Brightness.dark),
      'assets/empty-states/dark/music.svg',
    );
  });

  testWidgets('draws the illustration instead of the icon', (tester) async {
    await tester.pumpWidget(
      _host(
        const EmptyState(
          icon: Icons.search,
          art: EmptyArt.search,
          title: 'Nothing',
          message: 'Hint',
        ),
        brightness: Brightness.light,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.search), findsNothing);
    final svg = tester.widget<SvgPicture>(find.byType(SvgPicture));
    expect(
      (svg.bytesLoader as SvgAssetLoader).assetName,
      'assets/empty-states/light/search.svg',
    );
    expect(
      tester.getSize(find.byType(SvgPicture)).height,
      EmptyState.defaultArtHeight,
    );
  });

  testWidgets('decorative: screen readers get only the texts', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      _host(
        const EmptyState(
          icon: Icons.search,
          art: EmptyArt.library,
          title: 'Nothing',
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Nothing'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(EmptyArtImage),
        matching: find.byWidgetPredicate((w) => w is Semantics),
      ),
      findsNothing,
    );
    handle.dispose();
  });

  testWidgets('falls back to the icon on a short screen', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(size: Size(800, 360)),
          child: const Scaffold(
            body: EmptyState(
              icon: Icons.search,
              art: EmptyArt.search,
              title: 'Nothing',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.search), findsOneWidget);
    expect(find.byType(EmptyArtImage), findsNothing);
  });

  testWidgets('works in SliverFillRemaining (intrinsics)', (tester) async {
    await tester.pumpWidget(
      _host(
        const CustomScrollView(
          slivers: [
            SliverFillRemaining(
              hasScrollBody: false,
              child: EmptyState(
                icon: Icons.search,
                art: EmptyArt.library,
                title: 'Nothing',
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(EmptyArtImage), findsOneWidget);
  });

  testWidgets('fades in on motion.page, at once under Reduce Motion', (
    tester,
  ) async {
    double opacity() => tester
        .widget<Opacity>(
          find.descendant(
            of: find.byType(EmptyArtImage),
            matching: find.byType(Opacity),
          ),
        )
        .opacity;

    const state = EmptyState(
      icon: Icons.search,
      art: EmptyArt.music,
      title: 'Nothing',
    );
    await tester.pumpWidget(_host(state));
    expect(opacity(), 0);
    await tester.pump(const Duration(milliseconds: 200));
    expect(opacity(), inExclusiveRange(0, 1));
    await tester.pumpAndSettle();
    expect(opacity(), 1);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_host(state, reduceMotion: true));
    expect(opacity(), 1);
  });
}

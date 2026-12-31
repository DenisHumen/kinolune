// SPDX-License-Identifier: MPL-2.0
//
// BUG-435: a phone held sideways without picture in picture has no buttons at
// the right end of the bar, so no drop of glass either; a screen reader stays
// in the open sheet and can work its switches.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_design/pa_design.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

Future<void> _open(WidgetTester t, Size size) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      home: PlayerScreen(
        request: const PlayRequest(uri: '/media/film.mkv', title: 'Film'),
        onProgress: (_, _) {},
        engineFactory: ({bool video = true}) =>
            FakePlayerEngine(loadedDuration: const Duration(minutes: 90)),
      ),
    ),
  );
  await t.pump(const Duration(milliseconds: 300));
  await t.pump(const Duration(milliseconds: 300));
}

void main() {
  const ios = TargetPlatformVariant({TargetPlatform.iOS});

  testWidgets('no glass round a side without buttons', (t) async {
    Future<int> drops(List<Widget> trailing) async {
      await t.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox(
              width: 700,
              child: PlayerBarRow(
                layout: PlayerBarLayout.touch,
                transport: const [SizedBox.square(dimension: 56)],
                leading: const [SizedBox.square(dimension: 44)],
                trailing: trailing,
              ),
            ),
          ),
        ),
      );
      await t.pump();
      return t.widget<PaGlassDrops>(find.byType(PaGlassDrops)).drops.length;
    }

    // Buttons that are away on this device: a row of nothing.
    expect(await drops(const [Row(mainAxisSize: MainAxisSize.min)]), 2);
    expect(await drops(const [SizedBox.square(dimension: 44)]), 3);
  });

  testWidgets('a screen reader stays in the sheet, its switch works', (
    t,
  ) async {
    final reader = t.ensureSemantics();
    await _open(t, const Size(402, 874));
    expect(find.semantics.byLabel('Subtitles'), findsOne);
    await t.tap(find.byKey(const ValueKey('osd-settings')));
    await t.pump(const Duration(milliseconds: 400));
    await t.pump(const Duration(milliseconds: 400));
    expect(find.semantics.byLabel('Subtitles'), findsNothing);
    await t.tap(find.text('Info'));
    await t.pump(const Duration(milliseconds: 400));
    await t.pump(const Duration(milliseconds: 400));
    final row = t.getSemantics(find.text('Show statistics'));
    expect(
      row,
      isSemantics(
        hasToggledState: true,
        isToggled: false,
        hasEnabledState: true,
        isEnabled: true,
      ),
    );
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 1));
    reader.dispose();
  }, variant: ios);
}

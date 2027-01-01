// SPDX-License-Identifier: MPL-2.0
//
// DSN-074: a TV that nobody touches draws nothing. Something always has the
// focus there, and its light once drifted the whole night: a third of a core
// and a quarter of the graphics card on a computer.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/integration/library.dart' show ItemKind;
import 'package:kinolune/platform/app_links.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';

import 'support/test_app.dart';

/// Frames in [time], once what moved has had [settles] to come to rest.
Future<int> _frames(
  WidgetTester t, {
  Duration settles = const Duration(seconds: 14),
  Duration time = const Duration(seconds: 10),
}) async {
  const step = Duration(milliseconds: 50);
  for (var d = Duration.zero; d < settles; d += step) {
    await t.pump(step);
  }
  var drawn = 0;
  for (var d = Duration.zero; d < time; d += step) {
    if (t.binding.transientCallbackCount > 0) drawn++;
    await t.pump(step);
  }
  return drawn;
}

void main() {
  for (final (form, size, dpr) in [
    (FormFactor.tv, const Size(960, 540), 2.0),
    (FormFactor.desktop, const Size(1280, 800), 1.0),
    (FormFactor.phone, const Size(390, 844), 3.0),
  ]) {
    for (final section in Section.values) {
      testWidgets('${form.name}: ${section.name} at rest', (t) async {
        setSurface(t, size, dpr: dpr);
        await t.pumpWidget(
          testApp(await demoServices(), formFactor: form, section: section),
        );
        await settle(t, 8);
        if (form != FormFactor.phone) {
          await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await settle(t, 4);
          await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        }
        expect(await _frames(t), 0);
      });
    }
  }

  for (final form in [FormFactor.tv, FormFactor.desktop]) {
    for (final kind in [ItemKind.movie, ItemKind.show]) {
      testWidgets('${form.name}: the page of a ${kind.name} at rest', (
        t,
      ) async {
        final tv = form == FormFactor.tv;
        setSurface(
          t,
          tv ? const Size(960, 540) : const Size(1280, 800),
          dpr: tv ? 2 : 1,
        );
        final s = await demoServices();
        await t.pumpWidget(testApp(s, formFactor: form));
        await settle(t, 8);
        final of = kind == ItemKind.movie
            ? s.library.movies()
            : s.library.shows();
        final shell = t.state<AppShellState>(find.byType(AppShell));
        openAppLink(shell, ItemLink((await of.first).first.id)).ignore();
        await settle(t, 12);
        expect(find.byType(AppShell), findsOneWidget);
        await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await settle(t, 4);
        await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        // The picture of a show drifts away and back first.
        expect(await _frames(t, settles: const Duration(seconds: 55)), 0);
      });
    }
  }

  testWidgets('the light of the focus lives again with a press', (t) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    await t.pumpWidget(
      testApp(
        await demoServices(),
        formFactor: FormFactor.tv,
        section: Section.movies,
      ),
    );
    await settle(t, 8);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    expect(await _frames(t), 0);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(
      await _frames(
        t,
        settles: const Duration(seconds: 2),
        time: const Duration(seconds: 2),
      ),
      greaterThan(30),
    );
    expect(await _frames(t), 0);
  });
}

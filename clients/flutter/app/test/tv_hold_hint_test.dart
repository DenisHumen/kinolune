// SPDX-License-Identifier: MPL-2.0
//
// «Удерживайте ОК» and the flight of the picked circle (DSN-073,
// docs/design/tv-mode.md 10.9 and 10.12).

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/tv_mode/shell/tv_hold_hint.dart';
import 'package:kinolune/tv_mode/shell/tv_top_bar.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

const _hint = ValueKey('tv-hold-hint');

void main() {
  setUpAll(loadAppFonts);

  bool onCard() =>
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<KFocusable>()
          ?.onContextMenu !=
      null;

  testWidgets('comes once an evening, on a card at rest, and goes', (t) async {
    final prefs = MemoryPreferences()
      ..values[Preferences.profilesPickerOnStart] = 'false';
    final s = await demoServices(preferences: prefs);
    setSurface(t, const Size(960, 540), dpr: 2);
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.tv, section: Section.movies),
    );
    await settle(t);
    for (var i = 0; i < 6 && !onCard(); i++) {
      await pressKey(t, LogicalKeyboardKey.arrowDown);
    }
    expect(onCard(), isTrue);
    expect(find.byKey(_hint), findsNothing);
    await t.pump(TvHoldHint.after);
    await settle(t, 6);
    expect(find.byKey(_hint), findsOneWidget);
    await capture(t, 'dsn-073-hold-hint');
    // It takes nothing: the card has the remote still.
    expect(onCard(), isTrue);
    final box = t.getRect(find.byKey(_hint));
    expect(box.right, closeTo(920, 1));
    expect(box.top, closeTo(78, 1));

    await t.pump(TvHoldHint.stays);
    await settle(t, 2);
    expect(find.byKey(_hint), findsNothing);
    expect(prefs.values[Preferences.tvHoldHintAt], isNotNull);
    // Another card the same evening: silence.
    await pressKey(t, LogicalKeyboardKey.arrowRight);
    await t.pump(TvHoldHint.after);
    await settle(t, 6);
    expect(find.byKey(_hint), findsNothing);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('does not come when the hints are off', (t) async {
    final prefs = MemoryPreferences()
      ..values[Preferences.profilesPickerOnStart] = 'false';
    final s = await demoServices(preferences: prefs);
    await s.tvMode.setHints(false);
    setSurface(t, const Size(960, 540), dpr: 2);
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.tv, section: Section.movies),
    );
    await settle(t);
    for (var i = 0; i < 6 && !onCard(); i++) {
      await pressKey(t, LogicalKeyboardKey.arrowDown);
    }
    expect(onCard(), isTrue);
    await t.pump(TvHoldHint.after);
    await settle(t, 6);
    expect(find.byKey(_hint), findsNothing);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('the picked circle flies to the place in the bar', (t) async {
    final s = await demoServices(
      preferences: MemoryPreferences(),
      profiles: FakeProfiles.demo(),
    );
    setSurface(t, const Size(960, 540), dpr: 2);
    await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
    await settle(t);
    final from = t.getRect(find.byKey(const ValueKey('profile-pick-2')));
    await t.tap(find.byKey(const ValueKey('profile-pick-2')));
    const flight = ValueKey('profile-flight');
    for (var i = 0; i < 20 && find.byKey(flight).evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 16));
    }
    expect(find.byKey(flight), findsOneWidget);
    final who = TvTopBar.who!;
    // It ends as large as the place in the bar, and there.
    var last = t.getRect(find.byKey(flight));
    for (var i = 0; i < 60 && find.byKey(flight).evaluate().isNotEmpty; i++) {
      final now = t.getRect(find.byKey(flight));
      expect(now.width, lessThanOrEqualTo(last.width + .1));
      last = now;
      await t.pump(const Duration(milliseconds: 16));
    }
    expect(from.width, greaterThan(who.width * 2));
    expect((last.center - who.center).distance, lessThan(4));
    expect(last.width, closeTo(who.width, 4));
    expect(find.byKey(flight), findsNothing);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });
}

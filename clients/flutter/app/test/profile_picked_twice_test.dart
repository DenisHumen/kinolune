// SPDX-License-Identifier: MPL-2.0
//
// BUG-678: a double click on a person of «Who is watching?» closes the page
// once. The second one took Home away: the menu over a black window.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/profiles/profile_picker.dart';
import 'package:kinolune/screens/home_screen.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

final _picker = find.byKey(const ValueKey('profile-picker'));
final _mia = find.byKey(const ValueKey('profile-pick-3'));

/// The picker over Home, as «Watch» after the sign-in opens it. The kid
/// profile is the one without a PIN.
Future<void> _openPicker(WidgetTester t, {bool canLeave = true}) async {
  final s = await demoServices(
    preferences: MemoryPreferences()
      ..values[Preferences.profilesPickerOnStart] = 'false',
    profiles: FakeProfiles.demo(kidActive: true),
  );
  setSurface(t, const Size(1280, 800));
  await t.pumpWidget(testApp(s, formFactor: FormFactor.desktop));
  await settle(t);
  unawaited(
    Navigator.of(t.element(find.byType(HomeScreen))).push(
      MaterialPageRoute<void>(
        builder: (_) => ProfilePickerScreen(canLeave: canLeave),
      ),
    ),
  );
  await settle(t, 8);
  expect(_picker, findsOneWidget);
}

void main() {
  setUpAll(loadAppFonts);
  final linux = TargetPlatformVariant.only(TargetPlatform.linux);

  testWidgets('a double click leaves Home in its place', (t) async {
    await _openPicker(t);
    await t.tap(_mia);
    await t.tap(_mia);
    await settle(t, 14);
    expect(_picker, findsNothing);
    expect(find.byType(HomeScreen), findsOneWidget);
  }, variant: linux);

  testWidgets('right after joining there is no way back', (t) async {
    Finder bar() => find.descendant(of: _picker, matching: find.byType(AppBar));
    await _openPicker(t);
    expect(bar(), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await _openPicker(t, canLeave: false);
    expect(bar(), findsNothing);
  }, variant: linux);

  testWidgets('so does a press while the page is leaving', (t) async {
    await _openPicker(t);
    final press = t.widget<KFocusable>(_mia).onActivate!;
    press();
    for (var i = 0; i < 4; i++) {
      await t.pump(const Duration(milliseconds: 20));
      if (_picker.evaluate().isNotEmpty) press();
    }
    await settle(t, 14);
    expect(_picker, findsNothing);
    expect(find.byType(HomeScreen), findsOneWidget);
  }, variant: linux);
}

// SPDX-License-Identifier: MPL-2.0
//
// BUG-822: Streams with a remote: «Right» goes on from the tabs to the tools
// at the end of the line, «Search» is ready to type.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);

  bool on(String key) {
    var found = false;
    FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
      found = found || e.widget.key == ValueKey(key);
      return !found;
    });
    return found;
  }

  testWidgets('from the tabs to «Search», and into its field', (t) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    final s = await demoServices(
      twitch: FakeTwitchBackend.demo(
        now: DateTime(2026, 11, 20, 20),
        signedIn: false,
        canSignIn: false,
      ),
    );
    await s.setShowTwitch(true);
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.tv, section: Section.twitch),
    );
    await settle(t, 8);
    Future<void> press(LogicalKeyboardKey key) async {
      await t.sendKeyEvent(key);
      await settle(t, 3);
    }

    for (var i = 0; i < 4 && !on('twitch-tab-home'); i++) {
      await press(LogicalKeyboardKey.arrowDown);
    }
    expect(on('twitch-tab-home'), isTrue);
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.arrowRight);
    expect(on('twitch-tab-channels'), isTrue);
    await press(LogicalKeyboardKey.arrowRight);
    expect(on('twitch-tab-search'), isTrue, reason: 'the same line goes on');
    await press(LogicalKeyboardKey.arrowLeft);
    expect(on('twitch-tab-channels'), isTrue);
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.select);
    await settle(t, 4);
    expect(on('twitch-search-field'), isTrue);
  });
}

// SPDX-License-Identifier: MPL-2.0
//
// BUG-822: Streams with a remote: «Right» goes on from the tabs to the tools
// at the end of the line, «Search» is ready to type.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);

  final l = lookupAppLocalizations(const Locale('en'));

  bool on(String key) {
    var found = false;
    FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
      found = found || e.widget.key == ValueKey(key);
      return !found;
    });
    return found;
  }

  Future<void> press(WidgetTester t, LogicalKeyboardKey key) async {
    await t.sendKeyEvent(key);
    await settle(t, 3);
  }

  Future<void> open(WidgetTester t) async {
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
    for (var i = 0; i < 4 && !on('twitch-tab-home'); i++) {
      await press(t, LogicalKeyboardKey.arrowDown);
    }
    expect(on('twitch-tab-home'), isTrue);
  }

  testWidgets('from the tabs to «Search», and into its field', (t) async {
    await open(t);
    await press(t, LogicalKeyboardKey.arrowRight);
    await press(t, LogicalKeyboardKey.arrowRight);
    expect(on('twitch-tab-channels'), isTrue);
    await press(t, LogicalKeyboardKey.arrowRight);
    expect(on('twitch-tab-search'), isTrue, reason: 'the same line goes on');
    await press(t, LogicalKeyboardKey.arrowLeft);
    expect(on('twitch-tab-channels'), isTrue);
    await press(t, LogicalKeyboardKey.arrowRight);
    await press(t, LogicalKeyboardKey.select);
    await settle(t, 4);
    expect(on('twitch-search-field'), isTrue);
  });

  testWidgets('from «Search» of an empty page, which goes', (t) async {
    await open(t);
    await press(t, LogicalKeyboardKey.arrowRight);
    await press(t, LogicalKeyboardKey.arrowRight);
    await press(t, LogicalKeyboardKey.select);
    final button = find.widgetWithText(KButton, l.twitchTabSearch);
    for (var i = 0; i < 4; i++) {
      final at = FocusManager.instance.primaryFocus?.context;
      if (at?.findAncestorWidgetOfExactType<KButton>()?.label ==
          l.twitchTabSearch) {
        break;
      }
      await press(t, LogicalKeyboardKey.arrowDown);
    }
    expect(button, findsOneWidget);
    await press(t, LogicalKeyboardKey.select);
    await settle(t, 4);
    expect(button, findsNothing);
    expect(on('twitch-search-field'), isTrue);

    // BUG-823: under the field the first button is first.
    await t.enterText(
      find.byKey(const ValueKey('twitch-search-field')),
      'somebody_new',
    );
    await settle(t, 6);
    await press(t, LogicalKeyboardKey.arrowDown);
    expect(on('twitch-add-by-name'), isTrue);
    await press(t, LogicalKeyboardKey.arrowUp);
    expect(on('twitch-search-field'), isTrue);
  });
}

// SPDX-License-Identifier: MPL-2.0
//
// BUG-190: a switch row says «on» or «off» to a screen reader. Flutter's
// accessibility bridge for Windows and macOS gives a node one role and a
// «button» wins over a switch, so the row must not be both.
// BUG-324: without the enabled flag VoiceOver on an iPhone calls a working
// switch «dimmed»; a digit of the PIN pad is read once.
//
// BUG-338: the texts of a section are read one by one, not as one long
// heading, and a dimmed button stays a button.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/profiles/pin_pad.dart';
import 'package:kinolune/profiles/profile_controller.dart' show PinCheck;
import 'package:kinolune/widgets/focusable.dart';
import 'package:kinolune/widgets/settings_tiles.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final on in [true, false]) {
    testWidgets('a switch row is a switch, ${on ? 'on' : 'off'}', (t) async {
      final handle = t.ensureSemantics();
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SettingsSwitchTile(
              icon: Icons.lock,
              title: 'App Lock',
              value: on,
              onChanged: (_) {},
            ),
          ),
        ),
      );
      expect(
        t.getSemantics(find.bySemanticsLabel('App Lock')),
        isSemantics(
          label: 'App Lock',
          hasToggledState: true,
          hasEnabledState: true,
          isEnabled: true,
          isToggled: on,
          isButton: false,
          hasTapAction: true,
        ),
      );
      handle.dispose();
    });
  }

  testWidgets('a section reads its title, hint and texts one by one '
      '(BUG-338)', (t) async {
    final handle = t.ensureSemantics();
    await t.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              Text('The page'),
              SettingsSection(
                icon: Icons.subtitles,
                title: 'Subtitles',
                subtitle: 'Where they come from',
                children: [
                  Text('A note'),
                  KButton(label: 'Reset'),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    expect(
      t.getSemantics(find.text('Subtitles')),
      isSemantics(label: 'Subtitles', isHeader: true),
    );
    for (final text in ['The page', 'Where they come from', 'A note']) {
      expect(
        t.getSemantics(find.text(text)),
        isSemantics(label: text, isHeader: false),
      );
    }
    expect(
      t.getSemantics(find.bySemanticsLabel('Reset')),
      isSemantics(
        label: 'Reset',
        isButton: true,
        hasEnabledState: true,
        isEnabled: false,
        hasTapAction: false,
      ),
    );
    handle.dispose();
  });

  testWidgets('a key of the PIN pad is read once', (t) async {
    final handle = t.ensureSemantics();
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: PinPad(title: 'PIN', onSubmit: (_) async => PinCheck.ok),
        ),
      ),
    );
    await t.pumpAndSettle();
    for (var digit = 0; digit < 10; digit++) {
      expect(find.semantics.byLabel('$digit'), findsOne, reason: '$digit');
    }
    handle.dispose();
  });
}

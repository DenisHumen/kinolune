// SPDX-License-Identifier: MPL-2.0
//
// TWI-053: signing out of Twitch revokes the access, so the conversations
// of the account go too: said before, with «Undo» after. A sign-in that ran
// out deletes nothing.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/fakes/fake_twitch_history.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

final _en = lookupAppLocalizations(const Locale('en'));
final _dialog = find.byKey(const ValueKey('twitch-sign-out-dialog'));

Finder _k(String key) => find.byKey(ValueKey(key));

/// Presses the button of the Streams header, or the one in the settings.
Future<AppServices> _press(
  WidgetTester t,
  FakeTwitchHistory history, {
  required bool settings,
}) async {
  setSurface(t, const Size(1280, 800));
  addTearDown(() => t.pumpWidget(const SizedBox()));
  final services = await demoServices(
    twitch: FakeTwitchBackend.demo(now: demoNow, signedIn: true),
    twitchHistory: history,
    advancedSettings: true,
  );
  await services.setShowTwitch(true);
  await t.pumpWidget(
    testApp(services, section: settings ? Section.settings : Section.twitch),
  );
  await settle(t, 8);
  if (settings) {
    await openSettingsGroup(t, 'twitch');
    final button = _k('settings-twitch-sign-out');
    await t.scrollUntilVisible(button, 200, scrollable: settingsContent());
    await settle(t, 3);
    await t.tap(button);
  } else {
    await t.tap(_k('twitch-account'));
    await settle(t, 4);
    await t.tap(_k('twitch-account-sign-out'));
  }
  await settle(t, 6);
  return services;
}

Future<void> _wait(WidgetTester t) async {
  await t.pump(const Duration(seconds: 12));
  await settle(t);
}

void main() {
  setUpAll(loadAppFonts);

  for (final settings in [false, true]) {
    final where = settings ? 'settings' : 'streams';

    testWidgets('$where: asked, signed out, deleted', (t) async {
      final h = FakeTwitchHistory.demo(now: demoNow);
      final services = await _press(t, h, settings: settings);
      expect(_dialog, findsOne);
      expect(find.textContaining(_en.twitchHistorySignOutWarning), findsOne);
      expect(services.twitch.account, isNotNull, reason: 'not before «Yes»');
      final id = services.twitch.account!.userId;
      await t.tap(_k('twitch-sign-out-confirm'));
      await settle(t, 6);
      expect(services.twitch.account, isNull);
      expect(find.text(_en.twitchHistorySignOutDeleted), findsOne);
      expect(h.forgotten, isEmpty);
      await _wait(t);
      expect(h.forgotten, ['account:$id']);
      expect(
        await services.preferences.read(Preferences.twitchHistoryPending),
        isNull,
      );
    });
  }

  testWidgets('cancelled: signed in, nothing deleted', (t) async {
    final h = FakeTwitchHistory.demo(now: demoNow);
    final services = await _press(t, h, settings: true);
    await t.tap(find.text(_en.commonCancel));
    await _wait(t);
    expect(services.twitch.account, isNotNull);
    expect(h.forgotten, isEmpty);
  });

  testWidgets('«Undo» keeps the conversations, not the sign-in', (t) async {
    final h = FakeTwitchHistory.demo(now: demoNow);
    final services = await _press(t, h, settings: true);
    await t.tap(_k('twitch-sign-out-confirm'));
    await settle(t, 6);
    await t.tap(find.text(_en.commonUndo));
    await _wait(t);
    expect(services.twitch.account, isNull);
    expect(h.forgotten, isEmpty);
  });

  testWidgets('no conversation: no question', (t) async {
    final h = FakeTwitchHistory();
    final services = await _press(t, h, settings: true);
    expect(_dialog, findsNothing);
    await _wait(t);
    expect(services.twitch.account, isNull);
    expect(h.forgotten, isEmpty);
  });

  testWidgets('the lines cannot be counted: they go all the same', (t) async {
    final h = FakeTwitchHistory.demo(now: demoNow)
      ..failure = StateError('disk');
    await _press(t, h, settings: true);
    expect(find.textContaining(_en.twitchHistorySignOutWarning), findsOne);
    await t.tap(_k('twitch-sign-out-confirm'));
    await settle(t, 6);
    await _wait(t);
    expect(h.forgotten.single, startsWith('account:'));
  });

  testWidgets('a sign-in that ran out deletes nothing', (t) async {
    final h = FakeTwitchHistory.demo(now: demoNow);
    final services = await demoServices(
      twitch: FakeTwitchBackend.demo(now: demoNow, signedIn: true),
      twitchHistory: h,
    );
    await services.twitch.signOut();
    await _wait(t);
    expect(h.forgotten, isEmpty);
  });
}

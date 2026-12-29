// SPDX-License-Identifier: MPL-2.0
//
// BUG-406: explanations that must be read to their end are never cut with
// «…» on a phone: the RSA keys, trailers from the internet, live
// notifications. Three languages, normal and large text. The blocked
// account is in account_screen_test.dart.

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);

  for (final code in const ['ru', 'en', 'uk']) {
    for (final scale in const [1.0, 2.0]) {
      testWidgets('phone, $code, text ×$scale: the explanations are whole', (
        t,
      ) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        try {
          final l = lookupAppLocalizations(Locale(code));
          final s = await demoServices(
            preferences: MemoryPreferences(),
            advancedSettings: true,
            twitch: FakeTwitchBackend.demo(now: demoNow, signedIn: true),
          );
          await s.setLocale(Locale(code));
          setSurface(t, const Size(390, 844), dpr: 2);
          t.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
          final cut = <String>[];
          for (final (group, key, words) in [
            ('library', 'settings-ssh-rsa-keys', l.settingsSshRsaKeysSubtitle),
            (
              'playback',
              'settings-trailers-internet',
              l.settingsTrailersInternetSubtitle,
            ),
            (
              'twitch',
              'settings-twitch-live-notifications',
              l.settingsTwitchLiveAndroid,
            ),
          ]) {
            await t.pumpWidget(
              testApp(
                s,
                formFactor: FormFactor.phone,
                section: Section.settings,
              ),
            );
            await settle(t, 8);
            await openSettingsGroup(t, group);
            final row = find.byKey(ValueKey(key));
            await t.scrollUntilVisible(
              row,
              200,
              scrollable: settingsContent(),
              maxScrolls: 80,
            );
            final text = t.renderObject<RenderParagraph>(
              find.descendant(of: row, matching: find.text(words)),
            );
            if (text.didExceedMaxLines) cut.add(key);
            // The next group opens from the list again.
            await t.pumpWidget(const SizedBox());
            await settle(t, 2);
          }
          expect(cut, isEmpty, reason: 'cut with «…»');
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }
  }
}

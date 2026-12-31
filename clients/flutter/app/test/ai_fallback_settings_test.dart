// SPDX-License-Identifier: MPL-2.0
//
// META-020: «ИИ-помощник распознавания» in Settings → Metadata — off by
// default; a local model is remembered without the consent to send names
// (and then sends nothing); the consent and the key turn it on; the key
// lives only in the secure store; «Выключено» clears everything.

import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

final ru = lookupAppLocalizations(const Locale('ru'));

void main() {
  setUpAll(() async {
    await loadAppFonts();
    await initializeDateFormatting();
  });

  test('settings are active only with a model and the consent', () {
    const local = AiFallbackSettings(
      mode: AiFallbackMode.local,
      endpoint: 'http://localhost:11434/v1',
      model: 'qwen',
    );
    expect(AiFallbackSettings.off.active, isFalse);
    expect(local.active, isFalse);
    expect(local.copyWith(shareNames: true).active, isTrue);
    expect(local.copyWith(shareNames: true, model: ' ').active, isFalse);
    expect(AiFallbackMode.ownKey.coreName, 'own_key');
    expect(AiFallbackMode.fromName('nonsense'), AiFallbackMode.off);
    expect(
      local.copyWith(apiKey: 'secret-key').toString(),
      isNot(contains('secret-key')),
    );
  });

  testWidgets('off by default, consent apart, key in the secure store', (
    t,
  ) async {
    setSurface(t, const Size(1280, 900));
    final services = await demoServices(advancedSettings: true);
    expect(services.aiFallback.value, AiFallbackSettings.off);
    expect(await services.preferences.read(Preferences.aiMode), isNull);
    services.locale.value = const Locale('ru');
    await t.pumpWidget(
      testApp(
        services,
        formFactor: FormFactor.desktop,
        section: Section.settings,
      ),
    );
    await settle(t);
    await openSettingsKeys(t);
    final form = find.byKey(const ValueKey('settings-ai-fallback'));
    await t.ensureVisible(form);
    await settle(t, 2);
    expect(find.text(ru.settingsAiTitle), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-ai-endpoint')), findsNothing);

    // A local model, no consent yet: saved, but nothing may be sent.
    await t.tap(find.byKey(const ValueKey('settings-ai-mode')));
    await settle(t, 2);
    await t.tap(find.byKey(const ValueKey('settings-ai-mode-1')));
    await settle(t, 2);
    // A test runs as Android: «localhost» there would be the phone itself.
    expect(find.text(ru.settingsAiEndpointPhoneHint), findsOneWidget);
    expect(find.textContaining('localhost'), findsNothing);
    await t.enterText(
      find.byKey(const ValueKey('settings-ai-endpoint')),
      'http://localhost:11434/v1',
    );
    await t.enterText(find.byKey(const ValueKey('settings-ai-model')), 'qwen');
    // Nothing to press: the field is left.
    await leaveField(t);
    var s = services.aiFallback.value;
    expect(s.mode, AiFallbackMode.local);
    expect(s.shareNames, isFalse);
    expect(s.active, isFalse);
    expect(await services.preferences.read(Preferences.aiMode), 'local');
    expect(await services.preferences.read(Preferences.aiShareNames), isNull);

    // The consent and a key: on; the key never goes to preferences.
    final consent = find.byKey(const ValueKey('settings-ai-share-names'));
    await t.ensureVisible(consent);
    await t.tap(consent);
    await settle(t, 2);
    await t.enterText(
      find.byKey(const ValueKey('settings-ai-key')),
      'sk-test-not-a-real-key', // gitleaks:allow
    );
    await leaveField(t);
    s = services.aiFallback.value;
    expect(s.active, isTrue);
    expect(s.apiKey, 'sk-test-not-a-real-key'); // gitleaks:allow
    expect(
      await services.secureStore.read(SecureStore.aiKey),
      'sk-test-not-a-real-key', // gitleaks:allow
    );
    expect(await services.preferences.read(Preferences.aiShareNames), 'true');
    for (final k in [
      Preferences.aiMode,
      Preferences.aiEndpoint,
      Preferences.aiModel,
      Preferences.aiShareNames,
    ]) {
      expect(await services.preferences.read(k), isNot(contains('sk-test')));
    }
    final library = services.library;
    if (library is LibraryAiFallback) {
      expect((library as LibraryAiFallback).aiFallback.active, isTrue);
    }

    // «Выключено» clears the model, the consent and the key.
    final mode = find.byKey(const ValueKey('settings-ai-mode'));
    await t.ensureVisible(mode);
    await settle(t, 2);
    await t.tap(mode);
    await settle(t, 2);
    await t.tap(find.byKey(const ValueKey('settings-ai-mode-0')));
    await settle(t, 2);
    expect(services.aiFallback.value, AiFallbackSettings.off);
    expect(await services.secureStore.read(SecureStore.aiKey), isNull);
    expect(await services.preferences.read(Preferences.aiMode), isNull);
    expect(await services.preferences.read(Preferences.aiEndpoint), isNull);
    expect(await services.preferences.read(Preferences.aiShareNames), isNull);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('phone: a choice does not pull the page to the field in edit', (
    t,
  ) async {
    setSurface(t, const Size(390, 844));
    final services = await demoServices(advancedSettings: true);
    services.locale.value = const Locale('ru');
    await t.pumpWidget(
      testApp(
        services,
        formFactor: FormFactor.phone,
        section: Section.settings,
      ),
    );
    await settle(t);
    await openSettingsKeys(t);
    await t.tap(find.byKey(const ValueKey('settings-tmdb-key')));
    await settle(t, 2);
    final list = find.ancestor(
      of: find.byKey(const ValueKey('settings-tmdb-key')),
      matching: find.byType(Scrollable),
    );
    final position = t.state<ScrollableState>(list.last).position;
    final mode = find.byKey(const ValueKey('settings-ai-mode'));
    await t.scrollUntilVisible(
      mode,
      300,
      scrollable: find.byType(Scrollable).hitTestable().first,
    );
    await settle(t, 2);
    final there = position.pixels;
    expect(there, greaterThan(200));
    await t.tap(mode);
    await settle(t, 6);
    await t.tap(find.byKey(const ValueKey('settings-ai-mode-1')));
    await settle(t, 12);
    expect(position.pixels, closeTo(there, 60));
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });
}

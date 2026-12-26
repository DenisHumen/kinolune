// SPDX-License-Identifier: MPL-2.0
//
// CORE-007: when the OS keychain does not work the core keeps secrets in an
// encrypted file; the app says so once, Settings → Privacy says where they
// are, and a secret error in the Sources flow is a readable sentence instead
// of an endless spinner.

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secret_storage.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/sources/source_text.dart';
import 'package:kinolune/widgets/form_window.dart';
import 'package:kinolune/widgets/secret_storage_text.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

final en = lookupAppLocalizations(const Locale('en'));
final ru = lookupAppLocalizations(const Locale('ru'));

const _fallback = SecretStorageInfo(
  backend: 'encrypted-file',
  fallbackKind: SecretFallbackKind.locked,
  fallbackReason:
      'OS keychain: secret storage is locked or access was denied: '
      'the default keyring is locked; unlocking it needs a prompt',
  fallbackFile: '/home/user/.local/share/kinolune/secrets.enc',
);

/// Its `create` fails like a Rust bridge call that is not a SourcesError.
class _CrashingSourceManager extends FakeSourceManager {
  _CrashingSourceManager(super.library);

  @override
  Future<ManagedSource> create(SourceDraft draft) async =>
      throw StateError('bridge call failed');
}

/// The plain SMB form (the fallback of the UI-028 setup, whose errors are
/// tested in smb_setup_test.dart).
Future<void> _submitSmb(WidgetTester tester, AppServices s) async {
  (s.sourceManager as FakeSourceManager).browseSmb = false;
  await tester.tap(find.text(en.addSourceTitle).first);
  await settle(tester, 4);
  await pickSourceKind(tester, SourceType.smb);
  await settle(tester, 4);
  for (final (key, text) in [('source-host', 'nas'), ('source-share', 'tv')]) {
    await tester.ensureVisible(find.byKey(ValueKey(key)));
    await tester.enterText(find.byKey(ValueKey(key)), text);
    await tester.pump();
  }
  await tester.ensureVisible(find.byKey(const ValueKey('source-submit')));
  await tester.tap(find.byKey(const ValueKey('source-submit')));
  await settle(tester, 8);
}

void main() {
  group('secret errors of the core', () {
    test('locked and timed-out keychains are told apart', () {
      expect(
        classifySourceError(
          'secrets',
          'secret store: secret storage did not answer: '
              'secret-service set took longer than 10 s',
        ),
        SourceErrorCode.secretStoreTimeout,
      );
      expect(
        classifySourceError(
          'secrets',
          'secret store: secret storage is locked or access was denied: x',
        ),
        SourceErrorCode.secretStoreLocked,
      );
      expect(
        classifySourceError('secrets', 'secret store: secret storage failed'),
        SourceErrorCode.secretStore,
      );
    });

    test('texts in en and ru', () {
      for (final l in [en, ru]) {
        expect(
          sourceErrorText(l, SourceErrorCode.secretStoreTimeout),
          isNot(sourceErrorText(l, SourceErrorCode.secretStoreLocked)),
        );
        for (final kind in [...SecretFallbackKind.values, null]) {
          expect(secretFallbackWhy(l, kind), isNotEmpty);
        }
        expect(secretStorageText(l, _fallback), contains('secrets.enc'));
        expect(
          secretStorageText(l, const SecretStorageInfo(backend: 'keychain')),
          contains('Keychain'),
        );
      }
    });
  });

  // BUG-259: an iPhone said its secrets were in the Android Keystore.
  test('the platform store is named after the platform', () {
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    expect(secretBackendName('platform'), 'Keychain');
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(secretBackendName('platform'), 'Android Keystore');
  });

  group('fallback notice', () {
    test('is pending once, until dismissed', () async {
      final prefs = MemoryPreferences();
      final s = await demoServices(
        preferences: prefs,
        secretStorage: _fallback,
      );
      expect(s.secretNoticePending, isTrue);
      await s.dismissSecretNotice();
      expect(s.secretNoticePending, isFalse);
      expect(await prefs.read(Preferences.secretFallbackNoticeShown), 'true');
      final again = await demoServices(
        preferences: prefs,
        secretStorage: _fallback,
      );
      expect(again.secretNoticePending, isFalse);
    });

    test('not shown when the keychain works', () async {
      final s = await demoServices(
        secretStorage: const SecretStorageInfo(backend: 'secret-service'),
      );
      expect(s.secretNoticePending, isFalse);
    });

    testWidgets('banner with the reason; "Got it" hides it', (tester) async {
      setSurface(tester, const Size(1280, 900));
      final s = await demoServices(secretStorage: _fallback);
      await tester.pumpWidget(testApp(s));
      await settle(tester);
      final banner = find.byKey(const ValueKey('secret-fallback-notice'));
      expect(banner, findsOneWidget);
      expect(find.text(secretFallbackNotice(en, _fallback)), findsOneWidget);
      expect(find.textContaining(en.secretsWhyLocked), findsWidgets);
      await tester.tap(find.text(en.secretsNoticeOk));
      await settle(tester, 4);
      expect(banner, findsNothing);
      expect(s.secretNoticePending, isFalse);
    });

    // UI-076: it hid the title of Settings and the Back button of a title
    // page until it was dismissed.
    for (final (ff, size, inset) in [
      (FormFactor.desktop, const Size(1280, 800), 0.0),
      (FormFactor.phone, const Size(390, 844), 34.0),
    ]) {
      testWidgets('the banner hides nothing of the page (${ff.name})', (
        tester,
      ) async {
        setSurface(tester, size);
        tester.view.padding = FakeViewPadding(top: inset, bottom: inset);
        addTearDown(tester.view.resetPadding);
        final s = await demoServices(secretStorage: _fallback);
        await tester.pumpWidget(
          testApp(s, section: Section.settings, formFactor: ff),
        );
        await settle(tester);
        final banner = tester.getRect(
          find.byKey(const ValueKey('secret-fallback-notice')),
        );
        final page = tester.getRect(find.byType(AppShell));
        expect(page.top, 0);
        expect(page.bottom, banner.top);
        expect(banner.bottom, size.height);
        // The strip keeps clear of the edge of the screen, the page need not.
        expect(
          tester.getRect(find.text(en.secretsNoticeOk)).bottom,
          lessThan(size.height - inset),
        );
        expect(
          MediaQuery.paddingOf(tester.element(find.byType(AppShell))).bottom,
          0,
        );
        expect(find.text(en.navSettings).hitTestable(), findsWidgets);
      });
    }
  });

  // BUG-402: with the settings of a fresh install, at the path the notice
  // names, and also after the notice was read.
  testWidgets('Settings → Privacy says where passwords are', (tester) async {
    final notice = secretFallbackNotice(en, _fallback);
    expect(
      notice,
      contains(
        '${en.navSettings} → ${en.settingsGroupProfile} → '
        '${en.settingsPrivacyTitle}',
      ),
    );
    setSurface(tester, const Size(1280, 4000));
    final s = await demoServices(secretStorage: _fallback);
    await s.dismissSecretNotice();
    await tester.pumpWidget(testApp(s, section: Section.settings));
    await settle(tester);
    final tile = find.byKey(const ValueKey('settings-secret-storage'));
    // DSN-029: in the «profile» group of Settings.
    await openSettingsGroup(tester, 'profile');
    await tester.scrollUntilVisible(tile, 300, scrollable: settingsContent());
    await settle(tester, 2);
    expect(find.text(en.settingsPrivacySecrets), findsOneWidget);
    expect(find.text(secretStorageText(en, _fallback)), findsOneWidget);
  });

  group('add source', () {
    testWidgets('a keychain that did not answer is a readable error', (
      tester,
    ) async {
      setSurface(tester, const Size(1280, 900));
      final s = await demoServices();
      (s.sourceManager as FakeSourceManager).nextError =
          SourceException.fromCore(
            'secrets',
            'secret store: secret storage did not answer: '
                'secret-service set took longer than 10 s',
          );
      await tester.pumpWidget(testApp(s, section: Section.settings));
      await settle(tester);
      await _submitSmb(tester, s);
      expect(find.text(en.sourcesErrorSecretTimeout), findsOneWidget);
      // Not busy: the form can be sent again.
      final submit = tester.widget<FormAction>(
        find.byKey(const ValueKey('source-submit')),
      );
      expect(submit.works, isTrue);
    });

    testWidgets('any other failure is shown, not an endless spinner', (
      tester,
    ) async {
      setSurface(tester, const Size(1280, 900));
      final s = await demoServices(sourceManager: _CrashingSourceManager.new);
      await tester.pumpWidget(testApp(s, section: Section.settings));
      await settle(tester);
      await _submitSmb(tester, s);
      expect(find.text(en.sourcesErrorOther), findsOneWidget);
      final submit = tester.widget<FormAction>(
        find.byKey(const ValueKey('source-submit')),
      );
      expect(submit.works, isTrue);
    });
  });
}

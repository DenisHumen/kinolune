// SPDX-License-Identifier: MPL-2.0
//
// SRV-029 (ADR-0262): access away from home is on by default. A server added
// before hears it from the owner's app, and the person is told once, in one
// true line with «Изменить»; not in a kid's profile, not when they chose.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/notices/remote_default_notice.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/plus/plus_availability.dart';
import 'package:kinolune/screens/server_manage_screen.dart';
import 'package:kinolune/screens/server_remote_section.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/image_cache_control.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/sources/remote_access.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'server_setup_test.dart' show FakeSetupLink;
import 'support/fake_remote_access.dart';
import 'support/test_app.dart';

const _default = RemoteAccessState(
  enabled: true,
  automatic: true,
  tellDefault: true,
  relay: RemoteRelay.plus,
);

void main() {
  setUpAll(loadAppFonts);

  final plus = plusAvailability;
  setUp(() {
    plusAvailability = PlusAvailability(
      mode: PlusMode.sandbox,
      accountUrl: 'https://api.example.test',
    )..relayOn = true;
  });
  tearDown(() => plusAvailability = plus);

  Future<(AppServices, FakeRemoteAccess)> open(
    WidgetTester t,
    RemoteAccessState state, {
    bool kid = false,
    FormFactor form = FormFactor.phone,
    String lang = 'ru',
    FamilyAccess? family,
  }) async {
    final lib = FakeLibrary(scanStepDelay: Duration.zero);
    final manager = FakeSourceManager(lib);
    await manager.create(
      const SourceDraft(
        type: SourceType.kinolune,
        name: 'Home',
        address: 'https://192.168.1.50:8487',
        username: 'Alex',
      ),
    );
    final prefs = MemoryPreferences();
    await prefs.write(Preferences.onboardingDone, 'true');
    if (kid) await prefs.write(Preferences.profilesPickerOnStart, 'false');
    final remote = FakeRemoteAccess(state)..others = family;
    final services = AppServices(
      library: lib,
      secureStore: MemorySecureStore(),
      preferences: prefs,
      playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
      sourceManager: manager,
      sync: FakeDeviceSync.demo(),
      clock: () => demoNow,
      imageCache: demoImageCache(),
      remoteAccess: remote,
      serverSetup: FakeSetupLink(),
      profileStore: kid ? FakeProfiles.demo(kidActive: true) : null,
    );
    await services.init();
    await services.setLocale(Locale(lang));
    setSurface(t, switch (form) {
      FormFactor.phone => const Size(390, 844),
      FormFactor.desktop => const Size(1280, 900),
      FormFactor.tv => const Size(960, 540),
    }, dpr: form == FormFactor.desktop ? 1 : 2);
    await t.pumpWidget(testApp(services, formFactor: form));
    await settle(t, 8);
    return (services, remote);
  }

  for (final form in FormFactor.values) {
    for (final lang in ['ru', 'en', 'uk']) {
      testWidgets('${form.name} $lang: told once, «Изменить» opens the '
          'settings', (t) async {
        final l = lookupAppLocalizations(Locale(lang));
        final (s, remote) = await open(t, _default, form: form, lang: lang);
        expect(find.text(l.serverRemoteToldPlus('Home')), findsOneWidget);
        expect(remote.calls, hasLength(2));
        expect(remote.calls.map((c) => c.split(' ').first).toSet(), {
          'told',
          'follow',
        });
        if (form == FormFactor.tv) {
          // Only read there; it waits in «Уведомления» (DSN-074).
          unawaited(
            s.notices.open(
              s.notices.kept.single,
              t.element(find.byType(AppShell)),
            ),
          );
        } else {
          await t.tap(find.text(l.serverRemoteToldChange));
        }
        await settle(t, 8);
        expect(find.byType(ServerManageScreen), findsOneWidget);
        expect(find.byKey(const ValueKey('server-remote')), findsOneWidget);
        expect(t.takeException(), isNull);
        await t.pump(const Duration(seconds: 30));
      });
    }
  }

  testWidgets('a server that learned to let the other devices in asks once '
      '(BUG-717)', (t) async {
    final l = lookupAppLocalizations(const Locale('ru'));
    final (s, remote) = await open(
      t,
      const RemoteAccessState(enabled: true),
      family: (allowed: false, canChange: true),
    );
    expect(find.text(l.serverFamilyAsk), findsOneWidget);
    await t.tap(find.text(l.serverFamilyAskYes));
    await settle(t, 8);
    await t.tap(find.byKey(const ValueKey('server-family-yes')));
    await settle(t, 8);
    expect(remote.calls, contains(startsWith('letFamilyIn ')));
    final id = s.managedSources.single.id;
    expect(await s.preferences.read(familyAskedKey(id)), 'true');
    await t.pump(const Duration(seconds: 30));
  });

  testWidgets('already told: only the server follows', (t) async {
    final (_, remote) = await open(
      t,
      const RemoteAccessState(
        enabled: true,
        automatic: true,
        relay: RemoteRelay.plus,
      ),
    );
    expect(remote.calls.map((c) => c.split(' ').first), ['follow']);
  });

  testWidgets('what the person chose is left alone', (t) async {
    final (services, remote) = await open(
      t,
      const RemoteAccessState(enabled: true, relay: RemoteRelay.custom),
    );
    expect(remote.calls, isEmpty);
    expect(services.notices.current, isNull);
  });

  testWidgets('switched off here: the owner\'s app says it to the server, '
      'once', (t) async {
    final (services, remote) = await open(
      t,
      const RemoteAccessState(problem: RemoteProblem.off),
    );
    // Out of reach, or not the owner's app: nothing is lost.
    expect(remote.calls, isEmpty);
    remote.own = const ServerRemote(enabled: true);
    for (var i = 0; i < 2; i++) {
      final d = RemoteDefaults(services, post: (_) {});
      await d.run();
    }
    expect(remote.calls, ['server false']);
  });

  testWidgets('not told in a kid\'s profile', (t) async {
    final (services, remote) = await open(t, _default, kid: true);
    expect(remote.calls.where((c) => c.startsWith('told')), isEmpty);
    expect(services.notices.current, isNull);
  });

  testWidgets('not told in a build without accounts', (t) async {
    plusAvailability = PlusAvailability(mode: PlusMode.sandbox, accountUrl: '');
    final (services, remote) = await open(t, _default);
    expect(remote.calls.where((c) => c.startsWith('told')), isEmpty);
    expect(services.notices.current, isNull);
  });

  test('the line promises only what is there', () {
    final l = lookupAppLocalizations(const Locale('ru'));
    String text(RemoteRelay r, bool runs) =>
        remoteDefaultText(l, 'Home', relay: r, relayRuns: runs);
    expect(text(RemoteRelay.builtin, false), l.serverRemoteTold('Home'));
    expect(text(RemoteRelay.plus, true), l.serverRemoteToldPlus('Home'));
    expect(text(RemoteRelay.plus, false), l.serverRemoteToldSoon('Home'));
  });
}

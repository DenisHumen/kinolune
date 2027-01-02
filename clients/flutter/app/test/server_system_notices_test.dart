// SPDX-License-Identifier: MPL-2.0
//
// DIST-073: what Kinolune OS wants its owner to know is said in the app:
// once, again when it got worse, and never to a child.

import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/notices/server_system_notices.dart';
import 'package:kinolune/screens/server_manage_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/image_cache_control.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/sources/remote_access.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:pa_player/testing.dart';

import 'server_setup_test.dart' show FakeSetupLink;
import 'support/fake_remote_access.dart';
import 'support/test_app.dart';

const _space = ServerSystemNotice(id: 'b', atMs: 10, title: 'Little space');
const _disk = ServerSystemNotice(
  id: 'a',
  atMs: 5,
  title: 'A disk fails',
  body: 'Replace it.',
  grave: true,
);

void main() {
  setUpAll(loadAppFonts);

  Future<AppServices> open(
    WidgetTester t,
    FakeRemoteAccess remote, {
    Preferences? prefs,
    bool kid = false,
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
    prefs ??= MemoryPreferences();
    await prefs.write(Preferences.onboardingDone, 'true');
    if (kid) await prefs.write(Preferences.profilesPickerOnStart, 'false');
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
    await services.setLocale(const Locale('uk'));
    setSurface(t, const Size(390, 844), dpr: 2);
    await t.pumpWidget(testApp(services));
    await settle(t, 8);
    return services;
  }

  testWidgets('the grave one first; opens the server; said once', (t) async {
    final l = lookupAppLocalizations(const Locale('uk'));
    final prefs = MemoryPreferences();
    final remote = FakeRemoteAccess()..system = [_space, _disk];
    final s = await open(t, remote, prefs: prefs);
    expect(remote.languages.first, 'uk');
    expect(find.text('Home: A disk fails'), findsOneWidget);
    expect(find.text('Replace it.'), findsOneWidget);
    await t.tap(find.text(l.noticeOpen));
    await settle(t, 8);
    expect(find.byType(ServerManageScreen), findsOneWidget);
    expect(s.notices.current?.id, endsWith('-b'));
    s.notices.dismiss();
    await settle(t, 2);

    // Nothing new: silence. Worse: told again.
    await t.pump(const Duration(minutes: 5));
    await settle(t, 2);
    expect(s.notices.current, isNull);
    remote.system = [
      _space,
      const ServerSystemNotice(id: 'a', atMs: 6, title: 'Two disks fail'),
    ];
    await t.pump(const Duration(minutes: 5));
    await settle(t, 2);
    expect(find.text('Home: Two disks fail'), findsOneWidget);
    final source = s.managedSources.single.id;
    expect(
      await prefs.read(systemNoticesToldKey(source)),
      '{"b":10,"a":6}',
    );
    await t.pump(const Duration(minutes: 2));
  });

  testWidgets('a child hears nothing', (t) async {
    final remote = FakeRemoteAccess()..system = [_disk];
    final s = await open(t, remote, kid: true);
    expect(s.notices.current, isNull);
    expect(remote.languages, isEmpty);
  });
}

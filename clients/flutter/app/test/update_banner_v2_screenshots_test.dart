// SPDX-License-Identifier: MPL-2.0
//
// Before/after screenshots of the update banner (DSN-034): «Kinolune
// обновлён до версии …» over Home, closed and with «Что нового» open, on a
// phone (390×844), a desktop (1440×900 and 1024×768) and a TV (960×540 logical,
// 1920×1080 pixels), with the real notes of app 0.1.0-alpha.27. Only the
// full flavor has the banner. The images go to $KINOLUNE_SCREENSHOTS_DIR
// when it is set (docs/qa/redesign-2026-12-10/dsn-034/); without it the
// test is skipped (update_banner_v2_test.dart covers the behaviour):
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots flutter test \
//     --dart-define=KINOLUNE_FLAVOR=full test/update_banner_v2_screenshots_test.dart

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/features/updates/app_version.dart';
import 'package:kinolune/features/updates/installers.dart';
import 'package:kinolune/features/updates/releases.dart';
import 'package:kinolune/features/updates/update_controller.dart';
import 'package:kinolune/features/updates/update_platform.dart';
import 'package:kinolune/flavor.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaAmbientLight, PaAmbientMode;

import 'support/fake_release_host.dart';
import 'support/release_notes_fixture.dart';
import 'support/test_app.dart';

/// Only when the frames are written somewhere.
final _skip =
    (Platform.environment['KINOLUNE_SCREENSHOTS_DIR'] ?? '').isEmpty ||
    !AppFlavor.selfUpdate;

class _Installer extends UpdateInstaller {
  @override
  Future<InstallOutcome> install(File verified) async =>
      InstallOutcome.restartNeeded;
}

void main() {
  setUpAll(loadAppFonts);
  setUpAll(() => HttpOverrides.global = null);
  setUp(() => PaAmbientLight.forceMode = PaAmbientMode.still);
  tearDown(() => PaAmbientLight.forceMode = PaAmbientMode.off);

  final targets = <(String, FormFactor, Size, double)>[
    ('phone', FormFactor.phone, const Size(390, 844), 1),
    ('desktop', FormFactor.desktop, const Size(1440, 900), 1),
    // The sidebar takes more of a small window: the banner keeps clear.
    ('desktop-1024', FormFactor.desktop, const Size(1024, 768), 1),
    ('tv', FormFactor.tv, const Size(960, 540), 2),
  ];

  for (final (name, ff, size, dpr) in targets) {
    testWidgets('update banner, $name', skip: _skip, (t) async {
      setSurface(t, size, dpr: dpr);
      final host = (await t.runAsync(FakeReleaseHost.start))!;
      final cache = Directory.systemTemp.createTempSync('dsn034-shots');
      addTearDown(() => cache.deleteSync(recursive: true));
      final prefs = MemoryPreferences();
      final c = (await t.runAsync(() async {
        await prefs.write(
          UpdatePrefs.whatsNew,
          jsonEncode({
            'version': '0.1.0-alpha.27',
            'notes': alpha27Release.changelog,
          }),
        );
        final c = UpdateController(
          current: AppVersion.tryParse('0.1.0-alpha.27')!,
          target: const UpdateTarget(
            UpdateKind.windowsInstaller,
            appPath: r'C:\Users\u\AppData\Local\Programs\Kinolune',
          ),
          source: GitHubReleaseSource(api: host.api),
          verify: ({
            required File file,
            required String assetName,
            required List<int> sums,
            required String? signature,
          }) async {},
          cacheDir: Directory('${cache.path}/updates'),
          preferences: prefs,
          installer: _Installer(),
          clock: () => demoNow.toUtc(),
          playback: ValueNotifier(false),
        );
        await c.start();
        return c;
      }))!;
      final s = await demoServices(updates: c);
      s.locale.value = const Locale('ru');
      await t.pumpWidget(testApp(s, formFactor: ff));
      await settle(t, 20);
      expect(find.byKey(const ValueKey('update-whats-new')), findsOneWidget);
      await capture(t, 'banner-$name');
      await t.tap(find.byKey(const ValueKey('update-whats-new-notes')));
      await settle(t, 8);
      await capture(t, 'banner-notes-$name');
      await t.runAsync(host.close);
    });
  }
}

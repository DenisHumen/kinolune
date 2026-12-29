// SPDX-License-Identifier: MPL-2.0
//
// PKG-022: the update strip on a desktop install (Windows installer):
// «Доступна версия X» with the changelog and «Скачать», then
// «Перезапустить»; and the setting «Обновлять автоматически / только
// сообщать» in About. With KINOLUNE_SCREENSHOTS_DIR set the frames go to
// docs/screenshots/progress/pkg-022:
//   KINOLUNE_SCREENSHOTS_DIR=$PWD/../../../docs/screenshots/progress/pkg-022 \
//     flutter test --dart-define=KINOLUNE_FLAVOR=full test/updates_desktop_screens_test.dart

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/branding.dart';
import 'package:kinolune/features/updates/app_version.dart';
import 'package:kinolune/features/updates/installers.dart';
import 'package:kinolune/features/updates/releases.dart';
import 'package:kinolune/features/updates/update_controller.dart';
import 'package:kinolune/features/updates/update_platform.dart';
import 'package:kinolune/flavor.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/kinolune_plus.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_release_host.dart';
import 'support/test_app.dart';

final ru = lookupAppLocalizations(const Locale('ru'));

const _notes =
    'Установщик для Windows и автообновление на всех десктопах.\n\n'
    '- Обновление скачивается и проверяется в фоне\n'
    '- «Перезапустить» ставит его и открывает новую версию\n'
    '- Подпись minisign обязательна\n\n'
    '## Downloads\n\n| Platform | File |\n';

const _setup = 'kinolune-0.1.0-alpha.12-windows-x64-setup.exe';

class _Installer extends UpdateInstaller {
  var restarts = 0;

  @override
  Future<InstallOutcome> install(File verified) async =>
      InstallOutcome.restartNeeded;

  @override
  Future<void> restart() async => restarts++;
}

void main() {
  setUpAll(loadAppFonts);
  setUpAll(() => HttpOverrides.global = null);

  late FakeReleaseHost host;
  late Directory cache;
  late MemoryPreferences prefs;

  setUp(() async {
    host = await FakeReleaseHost.start();
    cache = Directory.systemTemp.createTempSync('pkg022-shots');
    prefs = MemoryPreferences();
    host.releases.add(
      FakeRelease(
        '0.1.0-alpha.12',
        notes: _notes,
        assets: {
          _setup: utf8.encode('setup'),
          'SHA256SUMS': utf8.encode('sums'),
          'SHA256SUMS.minisig': utf8.encode('sig'),
        },
      ),
    );
  });

  tearDown(() async {
    await host.close();
    cache.deleteSync(recursive: true);
  });

  UpdateController controller(
    _Installer installer, {
    bool betaEntitled = false,
    UpdateTarget target = const UpdateTarget(
      UpdateKind.windowsInstaller,
      appPath: r'C:\Users\u\AppData\Local\Programs\Kinolune',
    ),
  }) => UpdateController(
    current: AppVersion.tryParse('0.1.0-alpha.11')!,
    target: target,
    source: GitHubReleaseSource(api: host.api),
    verify: ({
      required File file,
      required String assetName,
      required List<int> sums,
      required String? signature,
    }) async {},
    cacheDir: Directory('${cache.path}/updates'),
    preferences: prefs,
    installer: installer,
    clock: () => demoNow.toUtc(),
    betaChannelEntitled: () => betaEntitled,
  );

  group('desktop', () {
    testWidgets('the strip: available with the changelog, then restart', (
      t,
    ) async {
      setSurface(t, const Size(1280, 800));
      final installer = _Installer();
      final c = controller(installer);
      // «Только сообщать»: since PKG-024 «автоматически» asks nothing.
      await t.runAsync(() => c.setMode(UpdateMode.notify));
      await t.runAsync(c.check);
      final s = await demoServices(updates: c);
      s.locale.value = const Locale('ru');
      await t.pumpWidget(testApp(s));
      await settle(t);
      expect(
        t.widget<Text>(find.byKey(const ValueKey('update-banner-text'))).data,
        ru.updatesAvailable('0.1.0-alpha.12'),
      );
      await t.tap(find.byKey(const ValueKey('update-banner-notes')));
      await settle(t, 4);
      expect(
        find.byKey(const ValueKey('update-banner-changelog')),
        findsOneWidget,
      );
      expect(find.textContaining('Подпись minisign'), findsOneWidget);
      // The arrow that folds it again says so to a screen reader (DSN-054).
      expect(find.bySemanticsLabel(ru.updatesHideNotes), findsOneWidget);
      await capture(t, '01-banner-available-changelog');

      // «Скачать» runs c.update(); its HTTP needs real time, so the test
      // runs it outside the fake clock.
      expect(
        find.byKey(const ValueKey('update-banner-update')),
        findsOneWidget,
      );
      await t.runAsync(c.update);
      await settle(t, 4);
      expect(c.phase, UpdatePhase.restartNeeded);
      expect(
        t.widget<Text>(find.byKey(const ValueKey('update-banner-text'))).data,
        ru.updatesReadyToInstall('0.1.0-alpha.12'),
      );
      await t.tap(find.byKey(const ValueKey('update-banner-notes')));
      await settle(t, 4);
      await capture(t, '02-banner-restart');
      await t.tap(find.byKey(const ValueKey('update-banner-restart')));
      await settle(t, 2);
      expect(installer.restarts, 1);
    });

    // PKG-002: a copy from a package shows the command instead of a download.
    for (final (type, command) in const [
      ('deb', 'sudo apt update && sudo apt install --only-upgrade kinolune'),
      ('rpm', 'sudo dnf upgrade --refresh kinolune'),
      ('pacman', null),
    ]) {
      testWidgets('a copy from a $type package: how to update it', (t) async {
        setSurface(t, const Size(1280, 800));
        final copied = <String>[];
        t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              copied.add((call.arguments as Map)['text'] as String);
            }
            return null;
          },
        );
        final installer = _Installer();
        final c = controller(
          installer,
          target: UpdateTarget(UpdateKind.linuxPackage, packageType: type),
        );
        // Also with «Обновлять автоматически» nothing is downloaded.
        await t.runAsync(() => c.setMode(UpdateMode.auto));
        await t.runAsync(c.check);
        final s = await demoServices(updates: c);
        s.locale.value = const Locale('ru');
        await t.pumpWidget(
          testApp(s, formFactor: FormFactor.desktop, section: Section.settings),
        );
        await settle(t);
        // The notice copies the command instead of offering a download.
        final banner = find.byKey(const ValueKey('update-banner-command'));
        final download = find.byKey(const ValueKey('update-banner-update'));
        expect(banner, command == null ? findsNothing : findsOneWidget);
        expect(download, command == null ? findsOneWidget : findsNothing);
        if (command != null) {
          await t.tap(banner);
          await settle(t, 4);
          expect(copied, [command]);
        }
        // Settings show it.
        await openSettingsGroup(t, 'about');
        final about = find.text(ru.settingsAboutApp(kAppName));
        await t.ensureVisible(about);
        await t.tap(about);
        await settle(t, 8);
        final shown = find.byKey(const ValueKey('updates-package-command'));
        if (command == null) {
          expect(shown, findsNothing);
          expect(find.text(ru.updatesPackageHint(type)), findsOneWidget);
        } else {
          expect(t.widget<SelectableText>(shown).data, command);
          expect(find.text(ru.updatesPackageCommandHint), findsOneWidget);
          final copy = find.byKey(
            const ValueKey('updates-package-command-copy'),
          );
          // To the middle: the notice floats over the lower corner.
          await Scrollable.ensureVisible(t.element(copy), alignment: .4);
          await settle(t, 4);
          await t.tap(copy);
          await settle(t, 4);
          expect(copied, [command, command]);
        }
        expect(c.phase, UpdatePhase.available);
        expect(Directory('${cache.path}/updates').existsSync(), isFalse);
      });
    }

    testWidgets('About: «Обновлять автоматически / только сообщать»', (
      t,
    ) async {
      setSurface(t, const Size(1280, 900));
      final c = controller(_Installer());
      await t.runAsync(c.start);
      final s = await demoServices(updates: c);
      s.locale.value = const Locale('ru');
      await t.pumpWidget(
        testApp(s, formFactor: FormFactor.desktop, section: Section.settings),
      );
      await settle(t);
      // DSN-029: in the «about» group of Settings.
      await openSettingsGroup(t, 'about');
      final about = find.text(ru.settingsAboutApp(kAppName));
      await t.ensureVisible(about);
      await t.tap(about);
      await settle(t, 8);
      final mode = find.byKey(const ValueKey('updates-mode'));
      await t.ensureVisible(mode);
      await settle(t, 4);
      expect(find.text(ru.updatesMode), findsOneWidget);
      expect(find.text(ru.updatesModeAuto), findsOneWidget);
      await capture(t, '03-about-update-mode');

      await t.tap(mode);
      await settle(t, 4);
      expect(find.text(ru.updatesModeHint), findsOneWidget);
      await capture(t, '04-update-mode-dialog');
      await t.tap(find.byKey(const ValueKey('updates-mode-1')));
      await settle(t, 4);
      expect(c.mode, UpdateMode.notify);
      expect(await t.runAsync(() => prefs.read(UpdatePrefs.mode)), 'notify');
      expect(find.text(ru.updatesModeNotify), findsOneWidget);
      // SUB-008: no channel switch before Kinolune+ (M13).
      expect(find.byKey(const ValueKey('updates-channel')), findsNothing);
    });

    testWidgets('About: the channel switch after M13 with beta_channel', (
      t,
    ) async {
      debugKinolunePlusLaunched = true;
      addTearDown(() => debugKinolunePlusLaunched = null);
      setSurface(t, const Size(1280, 900));
      final c = controller(_Installer(), betaEntitled: true);
      await t.runAsync(c.start);
      final s = await demoServices(updates: c);
      s.locale.value = const Locale('ru');
      await t.pumpWidget(
        testApp(s, formFactor: FormFactor.desktop, section: Section.settings),
      );
      await settle(t);
      // DSN-029: in the «about» group of Settings.
      await openSettingsGroup(t, 'about');
      final about = find.text(ru.settingsAboutApp(kAppName));
      await t.ensureVisible(about);
      await t.tap(about);
      await settle(t, 8);
      final channel = find.byKey(const ValueKey('updates-channel'));
      await t.ensureVisible(channel);
      await settle(t, 4);
      expect(find.text(ru.updatesChannel), findsOneWidget);
      expect(find.text(ru.updatesChannelBeta), findsOneWidget);
    });
  }, skip: !AppFlavor.selfUpdate);
}

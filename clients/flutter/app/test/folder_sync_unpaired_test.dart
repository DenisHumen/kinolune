// SPDX-License-Identifier: MPL-2.0
//
// UI-064: since BUG-040 the shared folder carries only signed operations of
// the device family; a device in no family gets the folder status
// `unpaired`. «Устройства» says so in plain words with «Подключить к
// семье» (scrolls to joining and focuses the code), not as a red error;
// once the device joins, the next round runs at once and the line goes.
// «Состояние» shows the same as a yellow line that opens «Устройства».

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/diagnostics/health_screen.dart';
import 'package:kinolune/errors/friendly_errors.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

Future<void> _openDevices(WidgetTester t, AppLocalizations l) async {
  // DSN-029: in the «devices» group of Settings.
  await openSettingsGroup(t, 'devices');
  await t.ensureVisible(find.text(l.devicesTitle).last);
  await settle(t, 4);
  await t.tap(find.text(l.devicesTitle).last);
  await settle(t, 10);
}

void main() {
  setUpAll(loadAppFonts);

  for (final lang in ['ru', 'en', 'uk']) {
    testWidgets('$lang: unpaired folder says why, «Подключить к семье» '
        'shows joining, pairing starts the folder', (t) async {
      final l = lookupAppLocalizations(Locale(lang));
      setSurface(t, const Size(1280, 1400));
      final lan = FakeSyncLan();
      final pc = FakeDeviceSync(id: 'pc', name: 'PC', lan: lan);
      final tv = FakeDeviceSync(
        id: 'tv',
        name: 'TV',
        kind: SyncDeviceKind.tv,
        lan: lan,
      );
      final services = await demoServices(sync: pc);
      await services.setLocale(Locale(lang));
      final folder = (await services.sourceManager.list()).firstWhere(
        (s) => s.type.folderSyncable,
      );
      pc.folder = FolderSyncState(
        mode: FolderSyncMode.manual,
        sourceId: folder.id,
        error: FolderSyncError.unpaired,
      );
      await t.pumpWidget(testApp(services, section: Section.settings));
      await settle(t);
      await _openDevices(t, l);

      final status = find.byKey(const ValueKey('devices-folder-unpaired'));
      await t.ensureVisible(status);
      await settle(t, 4);
      expect(find.text(l.ui064FolderUnpaired), findsOneWidget);
      // Nothing is synced yet: no «just now», nothing to start (BUG-480).
      expect(find.textContaining(l.devicesFolderOnlyThisDevice), findsNothing);
      expect(find.byKey(const ValueKey('devices-folder-now')), findsNothing);
      // Not a failure: no red error line.
      expect(find.byKey(const ValueKey('devices-folder-error')), findsNothing);

      // «Подключить к семье»: the code field of «join» gets the focus.
      final pair = find.byKey(const ValueKey('devices-folder-pair'));
      expect(
        find.descendant(of: pair, matching: find.text(l.ui064FolderPair)),
        findsOneWidget,
      );
      await t.tap(pair);
      await settle(t, 6);
      final code = find.byKey(const ValueKey('devices-code'));
      final editable = find.descendant(
        of: code,
        matching: find.byType(EditableText),
      );
      expect(t.widget<EditableText>(editable).focusNode.hasFocus, isTrue);

      // The TV shows a code, the PC types it: one family, the folder runs.
      final invite = await tv.invite();
      await t.enterText(code, invite.code);
      await t.tap(find.text(l.devicesConnect));
      await settle(t, 10);
      expect(pc.paired, isTrue);
      expect(pc.folder.error, isNull);
      expect(
        find.byKey(const ValueKey('devices-folder-unpaired')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('devices-folder-pair')), findsNothing);
      expect(t.takeException(), isNull);
    });

    test('$lang: Health shows unpaired as a yellow line with the action', () {
      final l = lookupAppLocalizations(Locale(lang));
      final item = syncHealth(
        l,
        available: true,
        paired: false,
        folder: const FolderSyncState(
          mode: FolderSyncMode.manual,
          sourceId: '1',
          error: FolderSyncError.unpaired,
        ),
        now: DateTime(2026, 12, 2),
      );
      expect(item.level, HealthLevel.warning);
      expect(item.status, l.ui064FolderUnpaired);
      expect(item.text, l.ui064FolderUnpairedHint);
      expect(item.fix, ErrorFix.openSync);
      expect(item.fixLabel, l.ui064FolderPair);
    });
  }

  testWidgets('phone: the unpaired panel fits without overflow', (t) async {
    final l = lookupAppLocalizations(const Locale('ru'));
    setSurface(t, const Size(390, 844), dpr: 2);
    final pc = FakeDeviceSync(id: 'pc', name: 'PC');
    final services = await demoServices(sync: pc);
    await services.setLocale(const Locale('ru'));
    final folder = (await services.sourceManager.list()).firstWhere(
      (s) => s.type.folderSyncable,
    );
    pc.folder = FolderSyncState(
      mode: FolderSyncMode.auto,
      sourceId: folder.id,
      error: FolderSyncError.unpaired,
    );
    await t.pumpWidget(
      testApp(
        services,
        section: Section.settings,
        formFactor: FormFactor.phone,
      ),
    );
    await settle(t);
    await _openDevices(t, l);
    final pair = find.byKey(const ValueKey('devices-folder-pair'));
    await t.ensureVisible(pair);
    await settle(t, 4);
    expect(pair, findsOneWidget);
    expect(t.takeException(), isNull);
  });
}

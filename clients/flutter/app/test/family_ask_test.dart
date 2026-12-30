// SPDX-License-Identifier: MPL-2.0
//
// SRV-029: after a sign-in with the password the other devices of the
// person are let in only when they say so: a new password may be there to
// keep a lost device out. The switch is under «Дополнительно». A server
// that came with sync is looked at again until its films are there.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/screens/server_remote_section.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/remote_access.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_remote_access.dart';
import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);

  final l = lookupAppLocalizations(const Locale('en'));
  late FakeRemoteAccess remote;

  Future<BuildContext> open(WidgetTester t, FamilyAccess? family) async {
    final prefs = MemoryPreferences();
    await prefs.write(Preferences.onboardingDone, 'true');
    remote = FakeRemoteAccess()..others = family;
    final services = await demoServices(
      preferences: prefs,
      sync: FakeDeviceSync.demo(),
    );
    services.remoteAccess = remote;
    setSurface(t, const Size(390, 844));
    await t.pumpWidget(testApp(services));
    await settle(t);
    return t.element(find.byType(AppShell));
  }

  Finder key(String k) => find.byKey(ValueKey(k));

  for (final yes in [true, false]) {
    testWidgets('asked: ${yes ? 'let in' : 'not now'}', (t) async {
      final at = await open(t, (allowed: false, canChange: true));
      unawaited(askFamilyIn(at, '7'));
      await settle(t);
      expect(find.text(l.serverFamilyAsk), findsOneWidget);
      expect(find.text(l.serverFamilyLost), findsOneWidget);
      expect(remote.calls, isEmpty, reason: 'nothing before the answer');
      await t.tap(key(yes ? 'server-family-yes' : 'server-family-no'));
      await settle(t);
      expect(remote.calls, [if (yes) 'letFamilyIn 7']);
    });
  }

  for (final (what, family) in [
    ('they are in already', (allowed: true, canChange: true)),
    ('without the password', (allowed: false, canChange: false)),
    ('no family there', null),
  ]) {
    testWidgets('not asked: $what', (t) async {
      final at = await open(t, family);
      unawaited(askFamilyIn(at, '7'));
      await settle(t);
      expect(key('server-family-ask'), findsNothing);
    });
  }

  testWidgets('the switch takes it back', (t) async {
    final at = await open(t, (allowed: true, canChange: true));
    unawaited(
      Navigator.of(at).push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            body: ServerFamilySwitch(link: remote, sourceId: '7'),
          ),
        ),
      ),
    );
    await settle(t);
    expect(find.text(l.serverFamilyTitle), findsOneWidget);
    await t.tap(key('server-family-switch'));
    await settle(t);
    expect(remote.calls, ['keepFamilyOut 7']);
  });

  testWidgets('a server that came with sync before its folders is looked at '
      'until the films are there', (t) async {
    final looks = AppServices.arrivedLooks;
    addTearDown(() => AppServices.arrivedLooks = looks);
    AppServices.arrivedLooks = List.filled(5, const Duration(seconds: 65));
    final lib = _Library();
    final manager = FakeSourceManager(lib);
    final sync = FakeDeviceSync.demo();
    await t.runAsync(() async {});
    final services = await demoServices(
      library: lib,
      sourceManager: (_) => manager,
      sync: sync,
    );
    final source = await manager.create(
      const SourceDraft(
        type: SourceType.kinolune,
        name: 'Home',
        address: 'https://192.168.1.50:8487',
        username: 'Alex',
        sync: SourceSyncMode.settings,
      ),
    );
    lib.answers = [0, 0, 5, 5];
    await services.arrivedForTest();
    await t.pump(const Duration(seconds: 1));
    expect(lib.scans.where((s) => s == source.id), hasLength(1));
    for (final n in [2, 3, 4, 4, 4]) {
      await t.pump(const Duration(seconds: 66));
      await t.pump(const Duration(seconds: 1));
      expect(lib.scans.where((s) => s == source.id), hasLength(n));
    }
  });
}

/// Finds the next of [answers] in every scan.
class _Library extends FakeLibrary {
  _Library() : super(scanStepDelay: Duration.zero);

  List<int> answers = const [];
  final scans = <String?>[];

  @override
  Stream<ScanProgress> scan({String? sourceId}) async* {
    scans.add(sourceId);
    final found = answers.isEmpty ? 0 : answers.first;
    if (answers.isNotEmpty) answers = answers.sublist(1);
    yield ScanProgress(phase: ScanPhase.done, filesFound: found);
  }
}

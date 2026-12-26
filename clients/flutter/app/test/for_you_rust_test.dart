// SPDX-License-Identifier: MPL-2.0
//
// DSN-018 on the real core: switched off, not even a file appears; each
// profile has a journal of its own; a child cannot clear it without the
// parent PIN. What the row holds is tested in core/crates/pa-catalog.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/image_cache_control.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:material_ui/material_ui.dart' show DateUtils;
import 'package:pa_player/testing.dart';

import 'support/native_library.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  late RustLibrary lib;
  late AppServices s;
  late List<LibraryItem> movies;
  // The journal forgets by the real clock. At noon: ten minutes late in the
  // evening are somebody who fell asleep.
  var now = DateUtils.dateOnly(DateTime.now())
      .subtract(const Duration(days: 10))
      .add(const Duration(hours: 12));

  setUpAll(
    () =>
        RustLibrary.ensureInitialized(externalLibrary: openBuiltCoreLibrary()),
  );

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('kinolune_dsn018_');
    for (var i = 0; i < 3; i++) {
      File('${tmp.path}/media/Film $i (200$i)/Film.$i.200$i.mkv')
        ..createSync(recursive: true)
        ..writeAsBytesSync(List.generate(150000, (b) => (b * 31 + i) & 0xff));
    }
    lib = await RustLibrary.open('${tmp.path}/db/core.db');
    await lib.addSource(
      MediaSource(
        id: '',
        kind: SourceKind.localFolder,
        name: 'Media',
        path: '${tmp.path}/media',
      ),
    );
    await lib.scan().toList();
    movies = await lib.movies().first;
    s = AppServices(
      library: lib,
      secureStore: MemorySecureStore(),
      preferences: MemoryPreferences()
        ..values[Preferences.onboardingDone] = 'true'
        ..values[Preferences.profilesPickerOnStart] = 'false',
      playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
      sourceManager: FakeSourceManager(lib),
      sync: FakeDeviceSync.demo(),
      clock: () => now,
      imageCache: demoImageCache(),
    );
    await s.init();
  });

  tearDown(() async {
    s.dispose();
    await lib.close();
    // A row that was being counted holds the file a moment longer.
    for (var i = 0; ; i++) {
      try {
        return tmp.deleteSync(recursive: true);
      } on FileSystemException {
        if (i == 50) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  });

  bool file() => File('${tmp.path}/db/taste/taste.db').existsSync();

  /// Ten minutes of [item], a report a minute.
  Future<void> watch(LibraryItem item) async {
    final r = s.forYou.recorder();
    for (var m = 0; m <= 10; m++) {
      r.report(item.id, m * 60000, 5400000);
      now = now.add(const Duration(minutes: 1));
    }
    await r.close();
  }

  test('switched off nothing is written', () async {
    await s.setRecommendationsEnabled(false);
    await watch(movies.first);
    await s.forYou.seen([movies.first.id]);
    await s.forYou.refresh();
    expect(s.forYou.row.items, isEmpty);
    expect(file(), isFalse);

    await s.setRecommendationsEnabled(true);
    await watch(movies.first);
    expect(file(), isTrue);
    expect((await s.forYou.state()).viewings, 1);
    // Off again: what was kept stays, nothing is added.
    await s.setRecommendationsEnabled(false);
    await watch(movies.last);
    expect((await s.forYou.state()).viewings, 1);
  });

  test('a child has a journal of its own, the parent the key to it', () async {
    final parent = await lib.activeProfile();
    await lib.setProfilePin(parent.id, '2468');
    await lib.createProfile(const ProfileSettings.kid(name: 'Mia'));
    await s.profileControl.refresh();
    await watch(movies.first);
    expect((await s.forYou.state()).viewings, 1);

    final mia = s.profileControl.all.firstWhere((p) => p.isKid);
    await s.profileControl.switchTo(mia);
    expect((await s.forYou.state()).viewings, 0);
    await expectLater(s.forYou.clear(), throwsA(isA<ProfileAccessDenied>()));
    await s.profileControl.unlockSettings('2468');
    await s.forYou.clear();

    await s.profileControl.switchTo(
      s.profileControl.all.firstWhere((p) => !p.isKid),
      pin: '2468',
    );
    expect((await s.forYou.state()).viewings, 1);
  });
}

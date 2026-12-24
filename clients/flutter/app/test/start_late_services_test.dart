// SPDX-License-Identifier: MPL-2.0
//
// UI-076: a service that answers after its deadline gets what stands on it
// too, whichever of the two was late.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/sources/remote_access.dart';
import 'package:kinolune/start/app_start.dart';
import 'package:kinolune/start/follow_services.dart';
import 'package:kinolune/start/join_services.dart';
import 'package:kinolune/start/start_device.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/twitch/core_twitch_backend.dart';
import 'package:kinolune/twitch/twitch_auth_sync.dart';
import 'package:pa_core/pa_core.dart' show CoreSources;
import 'package:pa_design/pa_design.dart' show PaPerformanceProfile;

import 'support/native_library.dart';

/// The real one asks the keychain of this computer.
class _Sync extends FakeDeviceSync implements CoreDeviceSync {
  _Sync() : super(id: 'me', name: 'Desk');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Sources implements CoreSources {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the family’s Twitch sign-in', () {
    late Directory dir;
    late RustLibrary library;
    late AppStart start;
    late CoreTwitchBackend twitch;

    setUp(() async {
      await RustLibrary.ensureInitialized(
        externalLibrary: openBuiltCoreLibrary(),
      );
      dir = Directory.systemTemp.createTempSync('kinolune_late_');
      final db = '${dir.path}/library.db';
      library = await RustLibrary.open(db, secretsDir: '${dir.path}/secrets');
      start = AppStart(
        device: StartDevice(
          formFactor: FormFactor.desktop,
          performance: PaPerformanceProfile.full,
          dataDir: dir.path,
        ),
        library: library,
        preferences: MemoryPreferences(),
        secureStore: MemorySecureStore(),
        onRustCore: true,
        system: false,
      );
      // Without a client id it has no sign-in, and asks for no secrets.
      twitch = await CoreTwitchBackend.open(dbPath: db, dataDir: dir.path);
    });
    tearDown(() async {
      twitchAuthSync.value?.dispose();
      twitchAuthSync.value = null;
      await library.close();
      try {
        dir.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows: the library may still be open.
      }
    });

    test('comes with a device sync later than Twitch', () async {
      start.sync.giveUp();
      start.twitch.attach(twitch);
      await twitchFamilySignIn(start, library, twitch);
      expect(twitchAuthSync.value, isNull);
      await deviceSyncThere(start, library, _Sync());
      final there = twitchAuthSync.value;
      expect(there, isNotNull);
      // Twitch may be late as well: opened once.
      await twitchFamilySignIn(start, library, twitch);
      expect(twitchAuthSync.value, same(there));
    });

    test('comes with a Twitch later than device sync', () async {
      await deviceSyncThere(start, library, _Sync());
      expect(twitchAuthSync.value, isNull);
      start.twitch.attach(twitch);
      await twitchFamilySignIn(start, library, twitch);
      expect(twitchAuthSync.value, isNotNull);
    });
  });

  test('a late own server gets our relay, once', () async {
    final library = FakeLibrary.demo();
    final s = AppServices(
      library: library,
      secureStore: MemorySecureStore(),
      preferences: MemoryPreferences(),
      sourceManager: FakeSourceManager(library),
    );
    // Nothing to follow yet.
    followOwnServer(s, account: true);
    final link = CoreRemoteAccessLink(_Sources());
    s.join((s) => s.remoteAccess = link);
    followOwnServer(s, account: false);
    expect(link.onPlusServer, isNull);
    followOwnServer(s, account: true);
    final asks = link.onPlusServer;
    expect(asks, isNotNull);
    followOwnServer(s, account: true);
    expect(link.onPlusServer, same(asks));
  });
}

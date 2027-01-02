// SPDX-License-Identifier: MPL-2.0
//
// BUG-683: Home without films says what is the matter with the folder that
// was added, not «show a folder» once more. BUG-792: and that the library is
// on its way from the other devices.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_source_files.dart';
import 'package:kinolune/files/files_controller.dart';
import 'package:kinolune/files/library_upload.dart';
import 'package:kinolune/account/account_backend.dart' show AccountException;
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/image_cache_control.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/availability.dart';
import 'package:kinolune/sources/discovery.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/sync/cloud_sync_controller.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

final _en = lookupAppLocalizations(const Locale('en'));

/// A folder whose scan tells only what the test says.
class _Folder extends FakeLibrary {
  _Folder() : super(scanStepDelay: Duration.zero);

  final events = StreamController<ScanProgress>.broadcast();

  @override
  Stream<ScanProgress> scan({String? sourceId}) => events.stream;
}

Future<(AppServices, _Folder)> _open(
  WidgetTester t, {
  FormFactor ff = FormFactor.phone,
  Size size = const Size(390, 844),
  List<String> names = const ['NAS'],
  Section section = Section.home,
  DeviceSync? sync,
  FakeSourceFiles? files,
  AvailabilityService? availability,
}) async {
  final library = _Folder();
  final s = AppServices(
    library: library,
    secureStore: MemorySecureStore(),
    preferences: MemoryPreferences()
      ..values[Preferences.onboardingDone] = 'true',
    playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    sourceManager: FakeSourceManager(library, numericIds: files != null),
    files: files,
    discovery: const StaticSourceDiscovery([]),
    sync: sync ?? FakeDeviceSync.demo(),
    availability: availability,
    clock: () => demoNow,
    imageCache: demoImageCache(),
  );
  await s.init();
  for (final n in names) {
    await s.createSource(
      SourceDraft(type: SourceType.smb, name: n, address: 'smb://$n/media'),
    );
  }
  setSurface(t, size);
  await t.pumpWidget(testApp(s, formFactor: ff, section: section));
  await settle(t);
  return (s, library);
}

/// The cloud of a device whose account has just answered [step]; its first
/// round waits for [round].
Future<(FakeDeviceSync, CloudSyncController)> _joined(
  Completer<String> round, {
  AccountStep step = AccountStep.joined,
}) async {
  final sync = FakeDeviceSync.demo()
    ..cloud = const CloudSyncState(enabled: true)
    ..accountSteps = [step];
  var tokens = 0;
  final cloud = CloudSyncController(
    sync: sync,
    accountId: () => 'acc-1',
    // The first one is for the step, the next for the round.
    syncToken: () => tokens++ == 0 ? Future.value('svc') : round.future,
    baseUrl: () => Uri.parse('https://api.example.org'),
  );
  await cloud.load();
  expect(cloud.step, step);
  expect(cloud.busy, isTrue);
  cloudSyncOfApp.value = cloud;
  addTearDown(() => cloudSyncOfApp.value = null);
  return (sync, cloud);
}

Future<void> _close(WidgetTester t, CloudSyncController cloud) async {
  cloudSyncOfApp.value = null;
  await t.pumpWidget(const SizedBox());
  cloud.dispose();
}

/// One scan of everything; it ends with [last].
Future<void> _scan(
  WidgetTester t,
  AppServices s,
  _Folder library,
  ScanProgress last,
) async {
  unawaited(s.scan(sourceId: s.managedSources.first.id));
  await settle(t, 3);
  expect(find.text(_en.homeEmptySearching), findsOneWidget);
  library.events.add(last);
  await library.events.close();
  await settle(t);
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('before the first look nothing is claimed', (t) async {
    await _open(t);
    expect(find.text(_en.homeEmptyTitle), findsOneWidget);
  });

  for (final (ff, size) in [
    (FormFactor.phone, const Size(390, 844)),
    (FormFactor.desktop, const Size(1280, 800)),
  ]) {
    testWidgets('$ff: a server that does not open: which one, why, and the way '
        'to it', (t) async {
      final (s, library) = await _open(t, ff: ff, size: size);
      await _scan(
        t,
        s,
        library,
        const ScanProgress(
          phase: ScanPhase.done,
          error: 'authentication failed',
        ),
      );
      expect(find.text(_en.homeEmptyTitle), findsNothing);
      expect(find.text(_en.homeEmptyTrouble('NAS')), findsOneWidget);
      expect(find.text(_en.sourcesErrorAuth), findsOneWidget);
      await capture(t, 'home-empty-trouble-${ff.name}');
      await t.tap(find.byKey(const ValueKey('home-open-sources')));
      await settle(t);
      expect(
        find.byKey(ValueKey('source-browse-${s.managedSources.single.id}')),
        findsOneWidget,
      );
    });
  }

  for (final (ff, size) in [
    (FormFactor.phone, const Size(390, 844)),
    (FormFactor.desktop, const Size(1280, 800)),
    (FormFactor.tv, const Size(960, 540)),
  ]) {
    testWidgets('$ff: what the monitor sees is said at once, and the reason is '
        'the one of now', (t) async {
      final monitor = FakeAvailability();
      final (s, library) = await _open(
        t,
        ff: ff,
        size: size,
        availability: monitor,
      );
      void sees(Availability status, [String? reason]) => monitor.targets = [
        TargetAvailability(
          id: 'source:${s.managedSources.single.id}',
          kind: 'smb',
          name: 'NAS',
          status: status,
          reason: reason,
        ),
      ];
      await _scan(t, s, library, const ScanProgress(phase: ScanPhase.done));
      expect(find.text(_en.homeEmptyNothing('NAS')), findsOneWidget);

      // The password was changed on the server.
      sees(Availability.noAccess, 'authentication failed: smb');
      await settle(t);
      expect(find.text(_en.homeEmptyTrouble('NAS')), findsOneWidget);
      expect(find.text(_en.availabilityReasonPassword), findsOneWidget);
      // The server was switched off.
      for (final (reason, said) in [
        ('host not found: smb', _en.availabilityReasonHostNotFound),
        ('timed out', _en.availabilityReasonTimeout),
        ('source unavailable: smb', _en.sourcesErrorUnreachable),
        // A disk that was taken out.
        ('not found: /media/disk', _en.sourcesErrorPathNotFound),
      ]) {
        sees(Availability.unavailable, reason);
        await settle(t);
        expect(find.text(said), findsOneWidget, reason: reason);
      }
      // And is there again.
      sees(Availability.available);
      await settle(t);
      expect(find.text(_en.homeEmptyTrouble('NAS')), findsNothing);
      expect(find.text(_en.homeEmptyNothing('NAS')), findsOneWidget);
    });
  }

  testWidgets('an old refusal is not repeated once the server lets in', (
    t,
  ) async {
    final monitor = FakeAvailability();
    final (s, library) = await _open(t, availability: monitor);
    await _scan(
      t,
      s,
      library,
      const ScanProgress(phase: ScanPhase.done, error: 'authentication failed'),
    );
    expect(find.text(_en.homeEmptyTrouble('NAS')), findsOneWidget);
    monitor.targets = [
      TargetAvailability(
        id: 'source:${s.managedSources.single.id}',
        kind: 'smb',
        name: 'NAS',
        status: Availability.available,
      ),
    ];
    await settle(t);
    expect(find.text(_en.homeEmptyTrouble('NAS')), findsNothing);
  });

  testWidgets('a folder without films: its name and what to do', (t) async {
    final (s, library) = await _open(t);
    await _scan(t, s, library, const ScanProgress(phase: ScanPhase.done));
    expect(find.text(_en.homeEmptyNothing('NAS')), findsOneWidget);
    expect(find.text(_en.homeEmptyNothingHint), findsOneWidget);
    expect(find.byKey(const ValueKey('home-open-sources')), findsNothing);
    await capture(t, 'home-empty-nothing');
  });

  // SRV-037: «Put movies into it» has a button that does it.
  for (final (ff, size) in [
    (FormFactor.phone, const Size(390, 844)),
    (FormFactor.desktop, const Size(1280, 800)),
  ]) {
    testWidgets('$ff: films go into the empty folder right from Home', (
      t,
    ) async {
      final files = FakeSourceFiles();
      final (s, library) = await _open(t, ff: ff, size: size, files: files);
      await _scan(t, s, library, const ScanProgress(phase: ScanPhase.done));
      expect(find.text(_en.homeAddSource), findsOneWidget);
      expect(find.text(_en.homeAddOther), findsOneWidget);
      expect(find.byKey(const ValueKey('home-find-sources')), findsNothing);
      await capture(t, 'home-empty-send-${ff.name}');
      addTearDown(() => pickLibrary = systemPickLibrary);
      var asked = 0;
      pickLibrary = ({required folder, title}) async {
        asked++;
        return const [UploadRequest('/phone/Dune.2021.mkv')];
      };
      final hold = files.holdUploads = Completer<void>();
      await t.tap(find.byKey(const ValueKey('home-send-films')));
      await settle(t);
      await t.tap(find.byKey(const ValueKey('library-upload-files')));
      await settle(t);
      expect(asked, 1);
      // And the page says so until the film is in.
      expect(find.text(_en.homeEmptySending), findsOneWidget);
      expect(find.textContaining('Dune.2021.mkv'), findsOneWidget);
      expect(find.byKey(const ValueKey('home-send-films')), findsNothing);
      await settle(t, 40);
      await capture(t, 'home-empty-sent-${ff.name}');
      hold.complete();
      await settle(t);
      expect(find.text(_en.homeEmptySending), findsNothing);
    });
  }

  testWidgets('a folder that cannot be written is only shown another', (
    t,
  ) async {
    final files = FakeSourceFiles(readOnly: {for (var i = 0; i < 300; i++) i});
    final (s, library) = await _open(t, files: files);
    await _scan(t, s, library, const ScanProgress(phase: ScanPhase.done));
    expect(find.byKey(const ValueKey('home-send-films')), findsNothing);
    expect(find.text(_en.homeAddSource), findsOneWidget);
  });

  testWidgets('the library says that the films are on their way (BUG-719)', (
    t,
  ) async {
    final (s, library) = await _open(t, section: Section.movies);
    expect(find.text(_en.libraryNoMovies), findsOneWidget);
    unawaited(s.scan(sourceId: s.managedSources.single.id));
    await settle(t, 3);
    expect(find.text(_en.homeEmptySearching), findsOneWidget);
    expect(find.text(_en.libraryNoMovies), findsNothing);
    expect(find.byKey(const ValueKey('library-find-sources')), findsNothing);
    library.events.add(
      const ScanProgress(phase: ScanPhase.done, error: 'authentication failed'),
    );
    await library.events.close();
    await settle(t);
    expect(find.text(_en.homeEmptyTrouble('NAS')), findsOneWidget);
  });

  group('joined the other devices, nothing came yet (BUG-792)', () {
    for (final (ff, size) in [
      (FormFactor.phone, const Size(390, 844)),
      (FormFactor.desktop, const Size(1280, 800)),
      (FormFactor.tv, const Size(960, 540)),
    ]) {
      testWidgets('$ff: the library is on its way, until the first round has '
          'brought nothing', (t) async {
        final round = Completer<String>();
        final (sync, cloud) = await _joined(round);
        await _open(t, ff: ff, size: size, names: const [], sync: sync);
        final usual = ff == FormFactor.tv
            ? _en.tvEmptyTitle
            : _en.homeEmptyTitle;
        expect(find.text(_en.homeEmptySearching), findsOneWidget);
        expect(find.text(_en.findDevicesDoneHint), findsOneWidget);
        expect(find.text(usual), findsNothing);
        expect(find.text(_en.homeEmptyMessage), findsNothing);
        expect(find.byKey(const ValueKey('home-try-demo')), findsNothing);
        expect(find.byKey(const ValueKey('home-add-source')), findsOneWidget);

        round.complete('svc');
        await settle(t, 2);
        await settle(t);
        expect(cloud.state.lastSync, isNotNull);
        expect(find.text(_en.homeEmptySearching), findsNothing);
        expect(find.text(usual), findsOneWidget);
        await _close(t, cloud);
      });
    }

    testWidgets('a round that fails: it will be tried again', (t) async {
      final round = Completer<String>();
      final (sync, cloud) = await _joined(round);
      await _open(t, names: const [], sync: sync);
      round.completeError(const AccountException('network'));
      await settle(t, 2);
      await settle(t);
      expect(cloud.blocked, 'network');
      expect(find.text(_en.homeEmptySearching), findsOneWidget);
      expect(find.text(_en.accountCloudSyncFailed), findsOneWidget);
      expect(find.text(_en.homeEmptyMessage), findsNothing);
      await _close(t, cloud);
    });

    testWidgets('the library says the same', (t) async {
      final (sync, cloud) = await _joined(Completer<String>());
      await _open(t, names: const [], sync: sync, section: Section.movies);
      expect(find.text(_en.homeEmptySearching), findsOneWidget);
      expect(find.text(_en.findDevicesDoneHint), findsOneWidget);
      expect(find.text(_en.libraryNoMovies), findsNothing);
      await _close(t, cloud);
    });

    testWidgets('the first device of an account waits for nobody', (t) async {
      final (sync, cloud) = await _joined(
        Completer<String>(),
        step: AccountStep.created,
      );
      await _open(t, names: const [], sync: sync);
      expect(find.text(_en.homeEmptyTitle), findsOneWidget);
      expect(find.text(_en.homeEmptySearching), findsNothing);
      await _close(t, cloud);
    });
  });
}

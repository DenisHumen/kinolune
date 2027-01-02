// SPDX-License-Identifier: MPL-2.0
//
// UI-042 (was UI-004): the first run in three steps — hello and language;
// what was found on the network with a one-tap «Добавить» (NET-020), a
// folder on this device and an address; done, with optional pairing
// (UI-019). Shown only on the first start, skippable, opened again from
// the empty library, Sources and Settings. A found DLNA server or a guest
// SMB folder is added without a single question and fills home; SMB with
// a password still asks for the login.

import 'dart:async';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/fakes/fake_smb_server.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/add_source_dialog.dart';
import 'package:kinolune/screens/devices_screen.dart';
import 'package:kinolune/screens/home_screen.dart';
import 'package:kinolune/screens/onboarding_screen.dart';
import 'package:kinolune/screens/sources_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/sync/cloud_sync_controller.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/services/image_cache_control.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/discovery.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/sources/source_text.dart';
import 'package:kinolune/widgets/kinolune_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/sign_in_backend.dart';
import 'support/test_app.dart';

final en = lookupAppLocalizations(const Locale('en'));
final ru = lookupAppLocalizations(const Locale('ru'));

const _dlna = DiscoveredSource(
  type: SourceType.dlna,
  name: 'Living-room TV box',
  host: '192.168.1.40',
  port: 8200,
  url: 'http://192.168.1.40:8200/rootDesc.xml',
  stableName: 'uuid:4d696e69-444c-164e-9d41-b827eb000001',
);

const _smb = DiscoveredSource(
  type: SourceType.smb,
  name: 'Study PC',
  host: '192.168.1.31',
  url: 'smb://192.168.1.31/',
  stableName: 'STUDY-PC',
);

/// Empty services over [prefs]; LAN discovery from [discovery] (the demo
/// WebDAV share and SMB server by default).
/// A server that lets nobody in, as the core tells it: an error while
/// connecting, then a last update without one.
class _RefusedLibrary extends FakeLibrary {
  _RefusedLibrary() : super(scanStepDelay: Duration.zero);

  static const password =
      'NAS: authentication failed: /: the server requires a user name '
      'and password';
  static String refusal = password;

  /// The login is right now.
  bool letsIn = false;

  /// Scans of source [heldId] wait for [held].
  String? heldId;
  final held = Completer<void>();

  @override
  Stream<ScanProgress> scan({String? sourceId}) async* {
    if (sourceId != null && sourceId == heldId) await held.future;
    if (letsIn) {
      yield* super.scan(sourceId: sourceId);
      return;
    }
    yield ScanProgress(
      phase: ScanPhase.connecting,
      sourceId: sourceId,
      error: refusal,
    );
    yield ScanProgress(phase: ScanPhase.done, sourceId: sourceId);
  }
}

Future<AppServices> _services({
  Preferences? prefs,
  SourceDiscovery discovery = demoDiscovery,
  List<FakeSmbServer>? smb,
  FakeLibrary? library,
  // Nobody else has Kinolune yet.
  DeviceSync? sync,
  LibraryProfiles? profiles,
}) async {
  final lib = library ?? FakeLibrary(scanStepDelay: Duration.zero);
  final manager = FakeSourceManager(lib);
  if (smb != null) manager.smbServers = smb;
  final s = AppServices(
    library: lib,
    secureStore: MemorySecureStore(),
    preferences: prefs ?? MemoryPreferences(),
    playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    sourceManager: manager,
    discovery: discovery,
    sync: sync ?? FakeDeviceSync(id: 'knew', name: 'New one'),
    profileStore: profiles,
    clock: () => demoNow,
    imageCache: demoImageCache(),
  );
  await s.init();
  return s;
}

/// [text] inside the «Нашли» row of source [id] (`type-host`).
Finder _rowSays(String id, String text) => find.descendant(
  of: find.byKey(ValueKey('onboarding-found-$id')),
  matching: find.text(text),
);

FakeSourceManager _manager(AppServices s) =>
    s.sourceManager as FakeSourceManager;

Future<void> _next(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('onboarding-next')));
  await settle(tester, 6);
}

Future<void> _start(
  WidgetTester tester,
  AppServices services, {
  FormFactor formFactor = FormFactor.desktop,
  Size size = const Size(1280, 900),
}) async {
  setSurface(tester, size);
  await tester.pumpWidget(testApp(services, formFactor: formFactor));
  await settle(tester);
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('first start: the setup in three steps, not the shell', (
    tester,
  ) async {
    final services = await _services();
    expect(services.onboardingPending, isTrue);
    await _start(tester, services);
    expect(find.byType(OnboardingScreen), findsOneWidget);
    expect(find.byType(AppShell), findsNothing);
    expect(find.text(en.onboardingStep(1, 3)), findsOneWidget);
    expect(find.text(en.onboardingTryDemo), findsOneWidget);
    expect(find.byKey(const ValueKey('onboarding-back')), findsNothing);
  });

  testWidgets('let in by the own devices and closed before «Watch»: the next '
      'start does not ask again (BUG-715)', (tester) async {
    final prefs = MemoryPreferences();
    final sync = FakeDeviceSync(id: 'knew', name: 'New one');
    final services = await _services(prefs: prefs, sync: sync);
    await _start(tester, services);
    expect(prefs.values[Preferences.onboardingDone], isNull);
    await sync.connectServer(
      address: 'https://192.168.1.50:8487',
      serverId: 'nas',
      code: '123456',
    );
    await settle(tester, 6);
    expect(find.byType(OnboardingScreen), findsOneWidget);
    expect(prefs.values[Preferences.onboardingDone], 'true');
    expect((await _services(prefs: prefs)).onboardingPending, isFalse);
  });

  testWidgets('let in by the account after a restart: the setup goes away '
      '(BUG-721)', (tester) async {
    final sync = FakeDeviceSync(id: 'knew', name: 'New one')
      ..accountSteps = [AccountStep.waiting, AccountStep.joined];
    final services = await _services(sync: sync);
    final cloud = CloudSyncController(
      sync: sync,
      accountId: () => 'acc-1',
      syncToken: () async => 'svc',
      baseUrl: () => Uri.parse('https://api.example.org'),
      preferences: MemoryPreferences(),
    );
    cloudSyncOfApp.value = cloud;
    addTearDown(() {
      cloudSyncOfApp.value = null;
      cloud.dispose();
    });
    await _start(tester, services);
    await cloud.byItself();
    await settle(tester);
    expect(cloud.step, AccountStep.waiting);
    expect(find.byType(OnboardingScreen), findsOneWidget);
    await cloud.byItself();
    await settle(tester);
    expect(cloud.step, AccountStep.joined);
    expect(find.byType(OnboardingScreen), findsNothing);
    expect(services.onboardingPending, isFalse);
  });

  CloudSyncController cloudOf(FakeDeviceSync sync) {
    final cloud = CloudSyncController(
      sync: sync,
      accountId: () => 'acc-1',
      syncToken: () async => 'svc',
      baseUrl: () => Uri.parse('https://api.example.org'),
      preferences: MemoryPreferences(),
    );
    cloudSyncOfApp.value = cloud;
    addTearDown(() {
      cloudSyncOfApp.value = null;
      cloud.dispose();
    });
    return cloud;
  }

  testWidgets('let in by the account, the other people come later: who is '
      'watching (BUG-795)', (tester) async {
    final sync = FakeDeviceSync(id: 'knew', name: 'New one')
      ..accountSteps = [AccountStep.joined];
    final store = FakeProfiles();
    final services = await _services(sync: sync, profiles: store);
    final cloud = cloudOf(sync);
    await _start(tester, services);
    await cloud.byItself();
    await settle(tester);
    final picker = find.byKey(const ValueKey('profile-picker-start'));
    expect(find.byType(OnboardingScreen), findsNothing);
    expect(picker, findsNothing);
    await store.createProfile(const ProfileSettings(name: 'Sam'));
    await services.arrivedForTest();
    await settle(tester);
    expect(picker, findsOneWidget);
  });

  testWidgets('opened again after joining, the setup stays (BUG-796)', (
    tester,
  ) async {
    final sync = FakeDeviceSync(id: 'knew', name: 'New one')
      ..accountSteps = [AccountStep.joined];
    final services = await _services(
      prefs: MemoryPreferences()..values[Preferences.onboardingDone] = 'true',
      sync: sync,
    );
    final cloud = cloudOf(sync);
    await cloud.byItself();
    expect(cloud.step, AccountStep.joined);
    await _start(tester, services);
    final setup = find.byType(OnboardingScreen);
    await tester.tap(find.byKey(const ValueKey('home-find-sources')));
    await settle(tester);
    expect(setup, findsOneWidget);
    // The controller tells its listeners something else.
    cloud.later();
    await settle(tester);
    expect(cloud.step, AccountStep.joined);
    expect(setup, findsOneWidget);

    tester.widget<OnboardingScreen>(setup).onFinish();
    await settle(tester);
    expect(setup, findsNothing);
    unawaited(openOnboarding(tester.element(find.byType(AppShell))));
    await settle(tester);
    expect(setup, findsOneWidget);
  });

  testWidgets('joined while it is open again: the setup goes away (BUG-796)', (
    tester,
  ) async {
    final sync = FakeDeviceSync(id: 'knew', name: 'New one')
      ..accountSteps = [AccountStep.waiting, AccountStep.joined];
    final services = await _services(
      prefs: MemoryPreferences()..values[Preferences.onboardingDone] = 'true',
      sync: sync,
    );
    final cloud = cloudOf(sync);
    await _start(tester, services);
    await cloud.byItself();
    expect(cloud.step, AccountStep.waiting);
    unawaited(openOnboarding(tester.element(find.byType(AppShell))));
    await settle(tester);
    expect(find.byType(OnboardingScreen), findsOneWidget);
    await cloud.byItself();
    await settle(tester);
    expect(cloud.step, AccountStep.joined);
    expect(find.byType(OnboardingScreen), findsNothing);
  });

  group('an iPhone that was signed in before the app was taken off', () {
    setUp(() => AppServices.identityOutlivesApp = true);
    tearDown(() => AppServices.identityOutlivesApp = false);

    Future<AppServices> first(DeviceSync sync, MemoryPreferences prefs) async {
      final lib = FakeLibrary(scanStepDelay: Duration.zero);
      final s = AppServices(
        library: lib,
        secureStore: MemorySecureStore(),
        preferences: prefs,
        playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
        sourceManager: FakeSourceManager(lib),
        discovery: demoDiscovery,
        sync: sync,
        clock: () => demoNow,
        imageCache: demoImageCache(),
      );
      await s.initFirst();
      return s;
    }

    testWidgets('no setup at all (BUG-718)', (t) async {
      final prefs = MemoryPreferences();
      final services = await first(FakeDeviceSync.demo(), prefs);
      await _start(t, services);
      expect(find.byKey(const ValueKey('setup-unsure')), findsOneWidget);
      expect(find.byType(OnboardingScreen), findsNothing);
      await services.initRest();
      await settle(t);
      expect(find.byType(OnboardingScreen), findsNothing);
      expect(find.byType(AppShell), findsOneWidget);
      expect(prefs.values[Preferences.onboardingDone], 'true');
      expect(services.firstRun, isTrue);
      await t.pumpWidget(const SizedBox());
      services.dispose();
    });

    testWidgets('nobody of its own there: the setup', (t) async {
      final services = await first(
        FakeDeviceSync(id: 'knew', name: 'New one'),
        MemoryPreferences(),
      );
      await _start(t, services);
      await services.initRest();
      await settle(t);
      expect(find.byType(OnboardingScreen), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      services.dispose();
    });
  });

  testWidgets('Skip ends the setup and it is not shown again', (tester) async {
    final prefs = MemoryPreferences();
    final services = await _services(prefs: prefs);
    await _start(tester, services);
    await _next(tester);
    await tester.tap(find.byKey(const ValueKey('onboarding-skip')));
    await settle(tester);
    expect(find.byType(AppShell), findsOneWidget);
    expect(prefs.values[Preferences.onboardingDone], 'true');
    // Next start, still without sources: straight to the (empty) library.
    final again = await _services(prefs: prefs);
    expect(again.onboardingPending, isFalse);
  });

  test('an install that already has sources skips the setup', () async {
    final services = await demoServices();
    expect(services.sources, isNotEmpty);
    expect(services.onboardingPending, isFalse);
  });

  testWidgets('the language applies at once and is kept', (tester) async {
    final prefs = MemoryPreferences();
    final services = await _services(prefs: prefs);
    await _start(tester, services);
    await tester.tap(find.byKey(const ValueKey('onboarding-language')));
    await settle(tester, 6);
    await tester.tap(find.byKey(const ValueKey('onboarding-language-ru')));
    await settle(tester, 4);
    expect(services.locale.value, const Locale('ru'));
    expect(prefs.values[Preferences.locale], 'ru');
    expect(find.text(ru.onboardingStart), findsOneWidget);
    expect(find.text(ru.onboardingStep(1, 3)), findsOneWidget);
  });

  testWidgets('done when: a fresh install finds a server, one tap on Add, '
      'and home fills without a single question', (tester) async {
    final prefs = MemoryPreferences();
    final services = await _services(
      prefs: prefs,
      discovery: const StaticSourceDiscovery([_dlna]),
    );
    await _start(tester, services);
    await _next(tester);
    expect(find.text(en.onboardingFindTitle), findsOneWidget);
    expect(find.text(en.onboardingFindFound), findsOneWidget);
    expect(find.text('Living-room TV box'), findsOneWidget);
    // Never a question about what the folder holds (ADR-0099).
    expect(find.textContaining('content'), findsNothing);

    await tester.tap(
      find.byKey(const ValueKey('onboarding-add-dlna-192.168.1.40')),
    );
    await settle(tester, 2);
    // No form, no dialog: added as it was found.
    expect(find.byType(Dialog), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
    final added = services.managedSources.single;
    expect(added.type, SourceType.dlna);
    expect(added.address, 'http://192.168.1.40:8200/rootDesc.xml');
    expect(added.lanName, 'uuid:4d696e69-444c-164e-9d41-b827eb000001');
    expect(_manager(services).drafts.single.password, isNull);
    await settle(tester, 20);
    // The row says so; the scan runs at once.
    expect(
      _rowSays('dlna-192.168.1.40', en.onboardingFindAdded),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey('onboarding-added-${added.id}')),
      findsOneWidget,
    );
    expect(services.scanProgress?.isDone, isTrue);

    await _next(tester);
    expect(find.text(en.onboardingStep(3, 3)), findsOneWidget);
    expect(find.text(en.onboardingDoneTitle), findsOneWidget);
    expect(
      find.byKey(const ValueKey('onboarding-scan-status')),
      findsOneWidget,
    );
    await tester.tap(find.text(en.onboardingOpenHome));
    await settle(tester, 10);
    expect(find.byType(AppShell), findsOneWidget);
    expect(prefs.values[Preferences.onboardingDone], 'true');
    expect(find.text(en.homeEmptyTitle), findsNothing);
    await scrollHomeTo(tester, find.text('Recently Added'));
    expect(find.text('Recently Added'), findsOneWidget);
  });

  testWidgets('SMB with a guest folder is added in one tap', (tester) async {
    final services = await _services(
      discovery: const StaticSourceDiscovery([_smb]),
      smb: [FakeSmbServer(address: '192.168.1.31')],
    );
    await _start(tester, services);
    await _next(tester);
    await tester.tap(
      find.byKey(const ValueKey('onboarding-add-smb-192.168.1.31')),
    );
    await settle(tester, 6);
    expect(find.byType(Dialog), findsNothing);
    final added = services.managedSources.single;
    expect(added.type, SourceType.smb);
    expect(added.address, 'smb://192.168.1.31/public');
    expect(added.username, isNull);
    expect(added.lanName, 'STUDY-PC');
  });

  testWidgets('SMB with a password still asks for the login', (tester) async {
    final services = await _services(
      discovery: const StaticSourceDiscovery([_smb]),
      smb: [FakeSmbServer(address: '192.168.1.31', guestShares: const {})],
    );
    await _start(tester, services);
    await _next(tester);
    await tester.tap(
      find.byKey(const ValueKey('onboarding-add-smb-192.168.1.31')),
    );
    await settle(tester, 6);
    // The UI-028 flow at its sign-in step, the server already filled in.
    expect(find.byKey(const ValueKey('smb-user')), findsOneWidget);
    expect(services.managedSources, isEmpty);
    await tester.enterText(find.byKey(const ValueKey('smb-user')), 'alex');
    await tester.enterText(
      find.byKey(const ValueKey('smb-password')),
      'secret',
    );
    await tester.tap(find.byKey(const ValueKey('smb-connect')));
    await settle(tester, 6);
    await tester.tap(find.byKey(const ValueKey('smb-share-Media')));
    await settle(tester, 6);
    await tester.tap(find.byKey(const ValueKey('smb-use-folder')));
    await settle(tester, 10);
    final added = services.managedSources.single;
    expect(added.address, 'smb://192.168.1.31/Media');
    expect(added.username, 'alex');
    expect(find.byType(OnboardingScreen), findsOneWidget);
    expect(
      _rowSays('smb-192.168.1.31', en.onboardingFindAdded),
      findsOneWidget,
    );
  });

  testWidgets('a WebDAV share opens its form prefilled; the login is the '
      'only question', (tester) async {
    final services = await _services();
    await _start(tester, services);
    await _next(tester);
    await tester.tap(
      find.byKey(const ValueKey('onboarding-add-webdav-192.168.1.20')),
    );
    await settle(tester, 4);
    final url = tester
        .widget<TextField>(find.byKey(const ValueKey('source-url')))
        .controller!
        .text;
    expect(url, 'http://192.168.1.20:8080/dav/');
    await tester.enterText(find.byKey(const ValueKey('source-user')), 'viewer');
    await tester.enterText(
      find.byKey(const ValueKey('source-password')),
      'secret',
    );
    await tester.tap(find.byKey(const ValueKey('source-submit')));
    await settle(tester, 20);
    final added = services.managedSources.single;
    expect(added.type, SourceType.webdav);
    expect(added.hasPassword, isTrue);
    expect(services.scanProgress?.isDone, isTrue);
    expect(
      find.byKey(ValueKey('onboarding-added-${added.id}')),
      findsOneWidget,
    );
  });

  testWidgets('a server that refuses the login is not «up to date» '
      '(BUG-230)', (tester) async {
    final services = await _services(library: _RefusedLibrary());
    await _start(tester, services);
    await _next(tester);
    await tester.tap(
      find.byKey(const ValueKey('onboarding-add-webdav-192.168.1.20')),
    );
    await settle(tester, 4);
    await tester.tap(find.byKey(const ValueKey('source-submit')));
    await settle(tester, 20);
    final added = services.managedSources.single;
    expect(services.scanProgress?.error, contains('authentication failed'));
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('onboarding-scan-status')))
          .data,
      en.sourcesErrorAuth,
    );
    expect(
      find.byKey(ValueKey('onboarding-failed-${added.id}')),
      findsOneWidget,
    );
  });

  testWidgets('a found source that failed is corrected in place (BUG-405)', (
    tester,
  ) async {
    final library = _RefusedLibrary();
    final services = await _services(library: library);
    await _start(tester, services);
    await _next(tester);
    final button = find.byKey(
      const ValueKey('onboarding-add-webdav-192.168.1.20'),
    );
    await tester.tap(button);
    await settle(tester, 4);
    await tester.enterText(find.byKey(const ValueKey('source-user')), 'viewer');
    await tester.enterText(
      find.byKey(const ValueKey('source-password')),
      'wrong',
    );
    await tester.tap(find.byKey(const ValueKey('source-submit')));
    await settle(tester, 20);
    final id = services.managedSources.single.id;
    expect(_rowSays('webdav-192.168.1.20', en.errorFix), findsOneWidget);
    expect(
      _rowSays('webdav-192.168.1.20', en.onboardingFindAdded),
      findsNothing,
    );

    // Closed without a change: it can still be corrected.
    await tester.tap(button);
    await settle(tester, 6);
    String typed(String key) =>
        tester.widget<TextField>(find.byKey(ValueKey(key))).controller!.text;
    expect(find.text(en.sourcesEditTitle), findsOneWidget);
    expect(typed('source-url'), 'http://192.168.1.20:8080/dav/');
    expect(typed('source-user'), 'viewer');
    await tester.tap(find.text(en.commonCancel).last);
    await settle(tester, 6);
    expect(_rowSays('webdav-192.168.1.20', en.errorFix), findsOneWidget);

    await tester.tap(button);
    await settle(tester, 6);
    await tester.enterText(
      find.byKey(const ValueKey('source-password')),
      'secret',
    );
    library.letsIn = true;
    await tester.tap(find.byKey(const ValueKey('source-submit')));
    await settle(tester, 20);
    // The same source, read again at once.
    expect(services.managedSources.single.id, id);
    expect(services.scanProgress?.error, isNull);
    expect(
      _rowSays('webdav-192.168.1.20', en.onboardingFindAdded),
      findsOneWidget,
    );
    expect(find.byKey(ValueKey('onboarding-failed-$id')), findsNothing);
  });

  for (final ff in [FormFactor.desktop, FormFactor.tv]) {
    testWidgets('${ff.name}: a told source that failed is corrected too '
        '(BUG-405)', (tester) async {
      final library = _RefusedLibrary();
      final services = await _services(
        library: library,
        discovery: const StaticSourceDiscovery([]),
      );
      final added = await services.createSource(
        const SourceDraft(
          type: SourceType.webdav,
          name: 'NAS',
          address: 'http://192.168.1.20:8080/dav/',
        ),
      );
      await services.scan(sourceId: added.id);
      await _start(tester, services, formFactor: ff);
      await _next(tester);
      final fix = find.byKey(ValueKey('onboarding-fix-${added.id}'));
      expect(fix, findsOneWidget);
      library.letsIn = true;
      await tester.tap(fix);
      await settle(tester, 6);
      expect(find.text(en.sourcesEditTitle), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('source-submit')));
      await settle(tester, 20);
      // The remote is not left on a button that went away.
      if (ff == FormFactor.tv) {
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'onboarding-next',
        );
      }
      expect(fix, findsNothing);
      expect(
        find.byKey(ValueKey('onboarding-failed-${added.id}')),
        findsNothing,
      );
    });
  }

  // The old failure is not told of a source that was corrected, also when no
  // scan starts at once.
  for (final waits in [false, true]) {
    testWidgets('a corrected source is not said to have failed '
        '${waits ? 'while another is scanned' : 'when it is not scanned'} '
        '(BUG-405)', (tester) async {
      final library = _RefusedLibrary();
      final services = await _services(
        library: library,
        discovery: const StaticSourceDiscovery([]),
      );
      Future<String> add(int host) async => (await services.createSource(
        SourceDraft(
          type: SourceType.webdav,
          name: 'NAS $host',
          address: 'http://192.168.1.$host:8080/dav/',
        ),
      )).id;
      final id = await add(20);
      final other = await add(21);
      await services.scan(sourceId: id);
      await _start(tester, services);
      await _next(tester);
      final fix = find.byKey(ValueKey('onboarding-fix-$id'));
      final mark = find.byKey(ValueKey('onboarding-failed-$id'));
      final refused = find.text(
        sourceErrorText(en, SourceErrorCode.authFailed),
      );
      expect(fix, findsOneWidget);
      expect(mark, findsOneWidget);
      expect(refused, findsOneWidget);
      library.letsIn = true;
      if (waits) {
        library.heldId = other;
        unawaited(services.scan(sourceId: other));
        await settle(tester, 2);
      }

      await tester.tap(fix);
      await settle(tester, 6);
      if (!waits) {
        final into = find.byKey(const ValueKey('source-scan-into-library'));
        await tester.ensureVisible(into);
        await settle(tester, 2);
        await tester.tap(into);
        await settle(tester, 2);
      }
      await tester.tap(find.byKey(const ValueKey('source-submit')));
      await settle(tester, 20);
      expect(find.text(en.sourcesEditTitle), findsNothing);
      expect(services.managedSource(id)!.scanIntoLibrary, waits);
      expect(services.scanning, waits);
      expect(services.sessionScans[id], isNull);
      expect(fix, findsNothing);
      expect(mark, findsNothing);
      expect(refused, findsNothing);

      if (!waits) return;
      // Its turn comes after the other one.
      library.held.complete();
      await settle(tester, 20);
      expect(services.sessionScans[id], isNotNull);
      expect(services.sessionScans[id]!.error, isNull);
      expect(fix, findsNothing);
    });
  }

  testWidgets('a folder on this device and an address open the add flow', (
    tester,
  ) async {
    final services = await _services();
    await _start(tester, services);
    await _next(tester);
    await tester.tap(find.byKey(const ValueKey('onboarding-local')));
    await settle(tester, 4);
    expect(find.text(en.addSourceFolder), findsOneWidget);
    await tester.tap(find.text(en.commonCancel).last);
    await settle(tester, 4);
    await tester.tap(find.byKey(const ValueKey('onboarding-address')));
    await settle(tester, 4);
    // The kind chooser of «Добавить источник» (UI-005).
    expect(find.text(en.addSourceTitle), findsOneWidget);
    expect(find.text(en.sourcesPlaceWhere), findsOneWidget);
  });

  testWidgets('nothing found: a plain line, the other two ways stay', (
    tester,
  ) async {
    final services = await _services(
      discovery: const StaticSourceDiscovery([]),
    );
    await _start(tester, services);
    await _next(tester);
    expect(find.text(en.onboardingFindNone), findsOneWidget);
    expect(find.byKey(const ValueKey('onboarding-local')), findsOneWidget);
    expect(find.byKey(const ValueKey('onboarding-address')), findsOneWidget);
    await _next(tester);
    // Nothing added: the last step says it can wait.
    expect(find.text(en.onboardingDoneLaterTitle), findsOneWidget);
  });

  testWidgets('a source added by its address: nothing says «nothing found» '
      'over it (PKG-013)', (tester) async {
    final services = await _services(
      discovery: const StaticSourceDiscovery([]),
    );
    await _start(tester, services);
    await _next(tester);
    expect(find.text(en.onboardingFindNone), findsOneWidget);
    await services.addSource(
      const MediaSource(
        id: 'mine',
        name: 'My films',
        kind: SourceKind.localFolder,
        path: '/films',
      ),
    );
    await settle(tester, 6);
    expect(find.text('My films'), findsOneWidget);
    expect(find.byKey(const ValueKey('onboarding-searching')), findsNothing);
  });

  testWidgets('pairing is offered on the last step', (tester) async {
    final services = await _services();
    await _start(tester, services);
    await _next(tester);
    await _next(tester);
    expect(find.text(en.onboardingDevicesTitle('Kinolune')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('onboarding-pair')));
    await settle(tester, 6);
    expect(find.byType(DevicesScreen), findsOneWidget);
    await tester.tap(find.byIcon(Icons.arrow_back_rounded).last);
    await settle(tester, 6);
    expect(find.byType(OnboardingScreen), findsOneWidget);
  });

  testWidgets('signed in, the last step does not offer pairing', (t) async {
    final account = AccountController(
      backend: SignInBackend()..done = true,
      store: MemorySecureStore(),
      entitlements: MemoryEntitlements(),
    );
    await t.runAsync(
      () => account.signIn(AccountProvider.google, (_) async => true),
    );
    while (account.phase != AccountPhase.signedIn) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
    }
    final services = await _services();
    await _start(t, services);
    await _next(t);
    debugKinolunePlusLaunched = true;
    addTearDown(() => debugKinolunePlusLaunched = null);
    debugSharedAccount = account;
    addTearDown(() => debugSharedAccount = null);
    await _next(t);
    expect(find.byKey(const ValueKey('onboarding-account')), findsOneWidget);
    expect(find.byKey(const ValueKey('onboarding-pair')), findsNothing);
  });

  group('let into the family on the first step (BUG-700)', () {
    Future<(AppServices, _RefusedLibrary, String)> join(WidgetTester t) async {
      final looks = AppServices.arrivedLooks;
      addTearDown(() => AppServices.arrivedLooks = looks);
      AppServices.arrivedLooks = List.filled(5, const Duration(seconds: 65));
      final library = _RefusedLibrary();
      final services = await _services(
        library: library,
        sync: FakeDeviceSync.demo(),
      );
      final server = await _manager(services).create(
        const SourceDraft(
          type: SourceType.kinolune,
          name: 'Home server',
          address: 'https://192.168.1.50:8487',
          username: 'Alex',
          sync: SourceSyncMode.settings,
        ),
      );
      await _start(t, services);
      await services.arrivedForTest();
      await settle(t, 6);
      return (services, library, server.id);
    }

    String status(WidgetTester t) => t
        .widget<Text>(find.byKey(const ValueKey('onboarding-scan-status')))
        .data!;

    testWidgets('no demo and no question about other devices', (t) async {
      final (services, _, _) = await join(t);
      expect(services.sync.paired, isTrue);
      expect(find.text(en.onboardingTryDemo), findsNothing);
      await _next(t);
      await _next(t);
      expect(find.text(en.onboardingDevicesTitle('Kinolune')), findsNothing);
      expect(find.text(en.devicesTitle), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      services.dispose();
    });

    testWidgets('the own server lets it in a minute later: said so, no error', (
      t,
    ) async {
      final (services, library, id) = await join(t);
      expect(services.sessionScans[id]?.error, isNotNull);
      expect(services.waitsToBeLetIn(id), isTrue);
      expect(services.scanErrorOf(id), isNull);
      await _next(t);
      expect(find.byKey(ValueKey('onboarding-failed-$id')), findsNothing);
      await _next(t);
      expect(status(t), en.onboardingServerLetsIn);
      library.letsIn = true;
      await t.pump(const Duration(seconds: 66));
      await settle(t, 10);
      expect(services.sessionScans[id]?.error, isNull);
      expect(status(t), isNot(en.onboardingServerLetsIn));
      await t.pumpWidget(const SizedBox());
      services.dispose();
    });

    testWidgets('too old to let it in: no promise, the sign-in (BUG-717)', (
      t,
    ) async {
      _RefusedLibrary.refusal =
          'sign-in needed: the server is too old to let this device in';
      addTearDown(() => _RefusedLibrary.refusal = _RefusedLibrary.password);
      final (services, _, id) = await join(t);
      expect(services.waitsToBeLetIn(id), isFalse);
      await _next(t);
      await _next(t);
      expect(status(t), en.sourcesErrorServerOld);
      await t.pumpWidget(const SizedBox());
      services.dispose();
    });

    testWidgets('refused twice more it is an error with a name', (t) async {
      final (services, _, id) = await join(t);
      await _next(t);
      await _next(t);
      for (var i = 0; i < 3; i++) {
        await t.pump(const Duration(seconds: 66));
        await settle(t, 6);
      }
      expect(services.waitsToBeLetIn(id), isFalse);
      expect(services.scanErrorOf(id), isNotNull);
      expect(status(t), en.sourcesErrorAuth);
      // One of two is told by its name.
      await services.addSource(
        const MediaSource(
          id: 'mine',
          name: 'My films',
          kind: SourceKind.localFolder,
          path: '/films',
        ),
      );
      await settle(t, 6);
      expect(status(t), 'Home server: ${en.sourcesErrorAuth}');
      await t.pumpWidget(const SizedBox());
      services.dispose();
    });
  });

  testWidgets('Back returns to the previous step', (tester) async {
    final services = await _services();
    await _start(tester, services);
    await _next(tester);
    await _next(tester);
    await tester.tap(find.byKey(const ValueKey('onboarding-back')));
    await settle(tester, 4);
    expect(find.text(en.onboardingFindTitle), findsOneWidget);
  });

  // BUG-665: after a look at the corner the remote went back there with every
  // step, and OK on «Skip» left the setup.
  testWidgets('TV: a new step has the remote on its own action', (
    tester,
  ) async {
    final services = await _services(
      discovery: const StaticSourceDiscovery([_dlna]),
    );
    await _start(
      tester,
      services,
      formFactor: FormFactor.tv,
      size: const Size(960, 540),
    );
    bool on(Key key) {
      final ctx = FocusManager.instance.primaryFocus?.context;
      var hit = ctx?.widget.key == key;
      ctx?.visitAncestorElements((e) {
        hit = hit || e.widget.key == key;
        return !hit;
      });
      return hit;
    }

    const skip = ValueKey('onboarding-skip');
    const next = ValueKey('onboarding-next');
    Future<void> toSkip() async {
      for (var i = 0; i < 6 && !on(skip); i++) {
        await pressKey(tester, LogicalKeyboardKey.arrowUp);
        await pressKey(tester, LogicalKeyboardKey.arrowRight);
      }
      expect(on(skip), isTrue, reason: 'the remote does not reach «Skip»');
    }

    await toSkip();
    for (var i = 0; i < 6 && !on(next); i++) {
      await pressKey(tester, LogicalKeyboardKey.arrowDown);
      await pressKey(tester, LogicalKeyboardKey.arrowLeft);
    }
    expect(on(next), isTrue);
    await pressKey(tester, LogicalKeyboardKey.select);
    await settle(tester, 6);
    expect(find.text(en.onboardingFindTitle), findsOneWidget);
    expect(on(const ValueKey('onboarding-add-dlna-192.168.1.40')), isTrue);

    await toSkip();
    await tester.binding.handlePopRoute();
    await settle(tester, 6);
    expect(find.text(en.onboardingFindTitle), findsNothing);
    expect(on(next), isTrue);
  });

  testWidgets('TV: «Добавить» has the remote, OK adds, then on to «Далее»', (
    tester,
  ) async {
    final services = await _services(
      discovery: const StaticSourceDiscovery([_dlna]),
    );
    await _start(
      tester,
      services,
      formFactor: FormFactor.tv,
      size: const Size(960, 540),
    );
    await pressKey(tester, LogicalKeyboardKey.select);
    await settle(tester, 6);
    expect(find.text(en.onboardingFindTitle), findsOneWidget);
    final add = find.byKey(const ValueKey('onboarding-add-dlna-192.168.1.40'));
    final next = find.byKey(const ValueKey('onboarding-next'));
    bool focused(Finder f) {
      final ctx = FocusManager.instance.primaryFocus?.context;
      if (ctx == null || f.evaluate().isEmpty) return false;
      final el = f.evaluate().single;
      if (ctx == el) return true;
      var hit = false;
      ctx.visitAncestorElements((e) {
        hit = e == el;
        return !hit;
      });
      return hit;
    }

    // The first «Добавить» takes the remote's focus: one OK adds.
    expect(focused(add), isTrue, reason: 'focus is not on «Добавить»');
    await pressKey(tester, LogicalKeyboardKey.select);
    await settle(tester, 10);
    expect(services.managedSources.single.type, SourceType.dlna);
    expect(
      _rowSays('dlna-192.168.1.40', en.onboardingFindAdded),
      findsOneWidget,
    );
    // «Добавлено» does nothing more: the remote goes on to «Далее» (DSN-054).
    expect(focused(next), isTrue, reason: 'the remote stayed on «Добавлено»');
    await pressKey(tester, LogicalKeyboardKey.select);
    await settle(tester, 6);
    expect(find.text(en.onboardingDoneTitle), findsOneWidget);
  });

  testWidgets('the empty home opens the setup at what was found', (
    tester,
  ) async {
    setSurface(tester, const Size(1280, 900));
    final prefs = MemoryPreferences()
      ..values[Preferences.onboardingDone] = 'true';
    final services = await _services(prefs: prefs);
    await tester.pumpWidget(testApp(services));
    await settle(tester);
    expect(find.byType(HomeScreen), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('home-find-sources')));
    await settle(tester, 6);
    expect(find.byType(OnboardingScreen), findsOneWidget);
    // A page of its own, not a step of the setup (BUG-449).
    expect(find.text(en.onboardingStep(2, 3)), findsNothing);
    expect(find.text('Living-room NAS'), findsOneWidget);
    // No demo from here; «Done» returns to the library.
    await tester.tap(find.text(en.commonDone));
    await settle(tester, 6);
    expect(find.byType(OnboardingScreen), findsNothing);
    expect(find.byType(HomeScreen), findsOneWidget);
  });

  testWidgets('Sources: «Найти в сети» opens the setup too', (tester) async {
    setSurface(tester, const Size(1280, 900));
    final services = await demoServices(discovery: demoDiscovery);
    await tester.pumpWidget(testApp(services, section: Section.settings));
    await settle(tester);
    await tester.ensureVisible(find.text(en.sourcesManage));
    await settle(tester, 2);
    await tester.tap(find.text(en.sourcesManage));
    await settle(tester, 8);
    expect(find.byType(SourcesScreen), findsOneWidget);
    final button = find.byKey(const ValueKey('sources-find'));
    await tester.ensureVisible(button);
    await settle(tester, 2);
    await tester.tap(button);
    await settle(tester, 6);
    expect(find.text(en.onboardingFindTitle), findsOneWidget);
    expect(find.text('Living-room NAS'), findsOneWidget);
  });

  testWidgets('Settings opens the setup again; Skip returns to Settings', (
    tester,
  ) async {
    setSurface(tester, const Size(1280, 900));
    final services = await demoServices();
    await tester.pumpWidget(testApp(services, section: Section.settings));
    await settle(tester);
    final tile = find.byKey(const ValueKey('settings-onboarding'));
    // DSN-029: in the «about» group of Settings.
    await openSettingsGroup(tester, 'about');
    await tester.ensureVisible(tile);
    await settle(tester, 4);
    await tester.tap(tile);
    await settle(tester, 6);
    expect(find.byType(OnboardingScreen), findsOneWidget);
    // No demo from here: the user has a library.
    expect(find.text(en.onboardingTryDemo), findsNothing);
    await tester.tap(find.byKey(const ValueKey('onboarding-skip')));
    await settle(tester, 6);
    expect(find.byType(OnboardingScreen), findsNothing);
    expect(find.text(en.settingsOnboarding), findsOneWidget);
  });

  // With KINOLUNE_SCREENSHOTS_DIR set the frames are written there:
  //   KINOLUNE_SCREENSHOTS_DIR=$PWD/../../../docs/screenshots/progress/ui-042 \
  //     flutter test test/onboarding_test.dart --plain-name screenshots
  for (final (name, ff, size, dpr) in [
    ('phone', FormFactor.phone, const Size(390, 844), 2.0),
    ('desktop', FormFactor.desktop, const Size(1280, 800), 1.0),
    ('tv', FormFactor.tv, const Size(960, 540), 2.0),
  ]) {
    testWidgets('screenshots $name: found, added, done, home', (t) async {
      setSurface(t, size, dpr: dpr);
      final services = await _services(
        discovery: const StaticSourceDiscovery([
          _dlna,
          _smb,
          DiscoveredSource(
            type: SourceType.jellyfin,
            name: 'Jellyfin',
            host: '192.168.1.20',
            port: 8096,
            url: 'http://192.168.1.20:8096',
          ),
        ]),
        smb: [FakeSmbServer(address: '192.168.1.31', guestShares: const {})],
      );
      await services.setLocale(const Locale('ru'));
      await t.pumpWidget(testApp(services, formFactor: ff));
      await settle(t);
      await capture(t, '01-welcome-$name');
      await _next(t);
      await capture(t, '02-found-$name');
      final add = find.byKey(
        const ValueKey('onboarding-add-dlna-192.168.1.40'),
      );
      await t.ensureVisible(add);
      await settle(t, 2);
      await t.tap(add);
      await settle(t, 20);
      expect(services.managedSources.single.type, SourceType.dlna);
      await capture(t, '03-added-$name');
      await _next(t);
      await capture(t, '04-done-$name');
      await t.tap(find.byKey(const ValueKey('onboarding-next')));
      await settle(t, 10);
      expect(find.text(ru.homeEmptyTitle), findsNothing);
      await capture(t, '05-home-$name');
    });
  }

  group('quickSourceDraft', () {
    Future<SourceDraft?> draft(FakeSmbServer server, DiscoveredSource d) {
      final m = FakeSourceManager(FakeLibrary(scanStepDelay: Duration.zero))
        ..smbServers = [server];
      return quickSourceDraft(m, d);
    }

    test('several guest folders: the user picks, nothing is guessed', () async {
      final server = FakeSmbServer(
        address: '192.168.1.31',
        guestShares: const {'public', 'Media'},
      );
      expect(await draft(server, _smb), isNull);
    });

    test('hidden shares like IPC\$ do not count', () async {
      final server = FakeSmbServer(
        address: '192.168.1.31',
        shares: const {
          'IPC\$': [],
          'films': ['a.mkv'],
        },
        guestShares: const {'IPC\$', 'films'},
      );
      final d = await draft(server, _smb);
      expect(d?.address, 'smb://192.168.1.31/films');
    });

    test('Plex, Jellyfin, Emby and WebDAV always open their form', () async {
      final m = FakeSourceManager(FakeLibrary(scanStepDelay: Duration.zero));
      for (final t in [
        SourceType.plex,
        SourceType.jellyfin,
        SourceType.emby,
        SourceType.webdav,
      ]) {
        final d = DiscoveredSource(type: t, name: 'x', host: '192.168.1.50');
        expect(await quickSourceDraft(m, d), isNull, reason: t.name);
      }
    });
  });
}

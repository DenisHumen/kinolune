// SPDX-License-Identifier: MPL-2.0
//
// SRV-021 in the app: a Kinolune server without an owner is found on the
// network and set up without a browser — owner (with the server's setup
// code; this device is signed in as a source at once), two folders picked
// on the server with a type each, the scan with live progress, then the
// library. On phone, desktop and TV, in ru, en and uk. Also: the home
// notice, «Добавить этот сервер» for a server that is set up, and
// «Настройки → Сервер» (folders, add, remove, rescan).

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/app_links.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/platform/notice_agent.dart';
import 'package:kinolune/screens/home_screen.dart';
import 'package:kinolune/screens/onboarding_screen.dart';
import 'package:kinolune/screens/server_manage_screen.dart';
import 'package:kinolune/screens/server_setup_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/image_cache_control.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/discovery.dart';
import 'package:kinolune/sources/kinolune_link.dart';
import 'package:kinolune/sources/server_admin.dart';
import 'package:kinolune/sources/server_notice.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/widgets/closed_folder_help.dart';
import 'package:kinolune/twitch/twitch_archive.dart' show TwitchRecordRule;
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

const _fp =
    'sha256:00aa000000000000000000000000000000000000000000000000000000000001';
const _code = 'K7QM-2XPA-9RTD-4HWE';
const _address = 'https://192.168.1.50:8487';

const _newServer = DiscoveredServer(
  name: 'Living room',
  host: '192.168.1.50',
  port: 8487,
  id: 'srv-1',
  fingerprint: _fp,
  needsSetup: true,
);

class FakeSession implements ServerSession {
  FakeSession(this.user);

  @override
  final String user;

  @override
  String get address => _address;

  @override
  Future<String> serverId() async => 'srv-1';

  @override
  Future<String> syncInvite() async => 'one-time';

  final calls = <String>[];
  final libs = <ServerLibrary>[];
  final _events = StreamController<ServerEvent>.broadcast();
  int listeners = 0;
  var _next = 1;

  static const _tree = {
    '/media': ['Movies', 'Music', 'Shows'],
    '/media/Movies': <String>[],
    '/media/Music': <String>[],
    '/media/Shows': <String>[],
  };

  // Not Kinolune OS (DIST-035: server_os_test.dart).
  @override
  Future<ServerOsUpdate?> osUpdate() async => null;

  @override
  Future<ServerOsUpdate> osUpdateDo(ServerOsAction action) =>
      throw UnimplementedError();

  @override
  Future<ServerOsUpdate> setOsUpdate({
    String? channel,
    String? auto,
    String? window,
  }) => throw UnimplementedError();

  // No Twitch either (SRV-016: server_twitch_test.dart).
  @override
  Future<ServerTwitch?> twitch() async => null;

  @override
  Future<ServerTwitchLogin> startTwitchLogin() => throw UnimplementedError();

  @override
  Future<void> twitchSignOut() => throw UnimplementedError();

  @override
  Future<List<ServerTwitchRule>> twitchRules() async => const [];

  @override
  Future<ServerTwitchRule> setTwitchRule(
    String login, {
    TwitchRecordRule? rule,
  }) => throw UnimplementedError();

  @override
  Future<void> removeTwitchRule(String userId) => throw UnimplementedError();

  @override
  Future<ServerFolderRoots> roots() async => rootsAnswer;

  ServerFolderRoots rootsAnswer = const ServerFolderRoots([
    ServerFolder(name: 'media', path: '/media'),
  ]);

  /// SRV-028: folders the server has no rights to read.
  final closed = <String>{};

  static ServerFolder closedFolder(String name, String path) => ServerFolder(
    name: name,
    path: path,
    closed: true,
    openCommand: "sudo setfacl -m u:10001:rx '$path'",
  );

  @override
  Future<ServerFolderListing> folders(String path) async {
    calls.add('folders $path');
    if (closed.contains(path)) {
      throw const ServerAdminException(ServerErrorCode.forbidden, 'closed');
    }
    if (path == '/') {
      return const ServerFolderListing(
        path: '/',
        folders: [ServerFolder(name: 'media', path: '/media')],
      );
    }
    final sub = _tree[path];
    if (sub == null) {
      throw const ServerAdminException(ServerErrorCode.forbidden, 'outside');
    }
    return ServerFolderListing(
      path: path,
      parent: path == '/media' ? null : '/media',
      folders: [for (final n in sub) ServerFolder(name: n, path: '$path/$n')],
    );
  }

  /// The server does not answer.
  bool away = false;

  @override
  Future<ServerStatus> status() async => away
      ? throw const ServerAdminException(ServerErrorCode.network, 'away')
      : ServerStatus(libraries: [...libs]);

  /// An event of the server, as if it had sent it.
  void send(ServerEvent e) => _events.add(e);

  @override
  Future<ServerLibrary> addLibrary({
    required String name,
    required String path,
    required ServerFolderKind kind,
  }) async {
    calls.add('add $name $path ${kind.content}');
    final id = _next++;
    final lib = ServerLibrary(
      id: id,
      name: name,
      path: path,
      content: kind.content,
    );
    libs.add(lib);
    // The server scans at once: progress, then the end.
    Timer(const Duration(milliseconds: 150), () {
      _events.add(
        ServerEvent(
          ServerEventKind.scan,
          libraryId: id,
          step: 'probing',
          filesFound: 2,
          progress: .5,
        ),
      );
    });
    Timer(const Duration(milliseconds: 400), () {
      libs[libs.indexWhere((l) => l.id == id)] = ServerLibrary(
        id: id,
        name: name,
        path: path,
        content: kind.content,
        files: 3,
        lastScanMs: 1,
      );
      _events.add(ServerEvent(ServerEventKind.updated, libraryId: id));
    });
    return lib;
  }

  @override
  Future<void> removeLibrary(int id) async {
    calls.add('remove $id');
    libs.removeWhere((l) => l.id == id);
  }

  @override
  Future<void> rescan([int? id]) async => calls.add('rescan ${id ?? 'all'}');

  @override
  Stream<ServerEvent> events() {
    listeners++;
    return _events.stream;
  }

  /// UI-064: null — a server without AniDB (older than API 1.9).
  ServerAnidb? anidbState;

  @override
  Future<ServerAnidb?> anidb() async => anidbState;

  @override
  Future<ServerAnidb> setAnidb({
    required String username,
    required String password,
  }) async {
    calls.add('anidb set $username');
    return anidbState = ServerAnidb(enabled: true, username: username);
  }

  @override
  Future<void> removeAnidb() async {
    calls.add('anidb remove');
    anidbState = const ServerAnidb();
  }

  @override
  Future<void> signOut() async => calls.add('signOut');
}

class FakeSetupLink implements ServerSetupLink {
  final calls = <String>[];
  bool setUp = false;
  FakeSession? session;

  /// PKG-001: what [compat] answers (not recorded in [calls]).
  ServerCompat compatAnswer = const ServerCompat(serverMajor: 1);

  @override
  Future<ServerCompat> compat(String address, {String? fingerprint}) async =>
      compatAnswer;

  @override
  Future<ServerProbe> probe(String address, {String? fingerprint}) async {
    calls.add('probe $address $fingerprint');
    return ServerProbe(
      address: _address,
      version: '0.3.0',
      fingerprint: _fp,
      setupRequired: !setUp,
    );
  }

  @override
  Future<ServerSession> setup({
    required String address,
    String? fingerprint,
    required String name,
    required String password,
    String? setupCode,
  }) async {
    calls.add('setup $address $fingerprint $name ${password.length}');
    if (setupCode != _code) {
      throw const ServerAdminException(ServerErrorCode.forbidden, 'code');
    }
    setUp = true;
    return session = FakeSession(name);
  }

  @override
  Future<ServerSession> signIn({
    required String address,
    String? fingerprint,
    required String name,
    required String password,
  }) async {
    calls.add('signIn $address $fingerprint $name');
    if (password != 'a long home password') {
      throw const ServerAdminException(ServerErrorCode.unauthorized);
    }
    return session = FakeSession(name);
  }
}

/// Signs the server in as a source of the fake manager.
class FakeLink implements KinoluneLink {
  FakeLink(this.manager);

  final FakeSourceManager manager;
  final calls = <String>[];

  @override
  Future<KinoluneServerInfo> probe(String address) async {
    calls.add('probe $address');
    return const KinoluneServerInfo(
      address: _address,
      version: '0.3.0',
      fingerprint: _fp,
    );
  }

  @override
  Future<ManagedSource> signIn({
    required String address,
    String? fingerprint,
    required String username,
    required String password,
    String? name,
  }) async {
    calls.add('signIn $address $fingerprint $username');
    return manager.create(
      SourceDraft(
        type: SourceType.kinolune,
        name: name ?? 'Kinolune',
        address: address,
        username: username,
        tlsPin: fingerprint,
      ),
    );
  }

  @override
  Future<ManagedSource> signInAgain(
    String id, {
    required String address,
    String? fingerprint,
    required String username,
    required String password,
    String? name,
  }) => throw UnimplementedError();
}

class _Env {
  _Env(this.services, this.setup, this.link, this.manager);

  final AppServices services;
  final FakeSetupLink setup;
  final FakeLink link;
  final FakeSourceManager manager;
}

Future<_Env> _services({
  List<DiscoveredServer> servers = const [_newServer],
  bool onboarded = false,
  Locale locale = const Locale('en'),
  bool kid = false,
}) async {
  final lib = FakeLibrary(scanStepDelay: Duration.zero);
  final manager = FakeSourceManager(lib);
  final prefs = MemoryPreferences();
  if (onboarded) await prefs.write(Preferences.onboardingDone, 'true');
  if (kid) await prefs.write(Preferences.profilesPickerOnStart, 'false');
  final setup = FakeSetupLink();
  final link = FakeLink(manager);
  final s = AppServices(
    library: lib,
    secureStore: MemorySecureStore(),
    preferences: prefs,
    playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    sourceManager: manager,
    discovery: StaticSourceDiscovery(const [], servers: servers),
    sync: FakeDeviceSync.demo(),
    clock: () => demoNow,
    imageCache: demoImageCache(),
    kinolune: link,
    serverSetup: setup,
    profileStore: kid ? FakeProfiles.demo(kidActive: true) : null,
  );
  await s.init();
  await s.setLocale(locale);
  return _Env(s, setup, link, manager);
}

Future<void> _tap(WidgetTester tester, String key) async {
  final f = find.byKey(ValueKey(key));
  await tester.ensureVisible(f);
  await settle(tester, 2);
  await tester.tap(f);
  await settle(tester, 6);
}

Future<void> _enter(WidgetTester tester, String key, String text) async {
  final f = find.byKey(ValueKey(key));
  await tester.ensureVisible(f);
  await tester.enterText(f, text);
  await tester.pump();
}

const _sizes = {
  FormFactor.phone: Size(390, 844),
  FormFactor.desktop: Size(1280, 900),
  FormFactor.tv: Size(960, 540),
};

void main() {
  setUpAll(loadAppFonts);

  for (final form in [FormFactor.phone, FormFactor.desktop, FormFactor.tv]) {
    for (final lang in ['ru', 'en', 'uk']) {
      testWidgets('first run on ${form.name} in $lang: found, owner, two '
          'folders, live scan, library', (tester) async {
        final l = lookupAppLocalizations(Locale(lang));
        final env = await _services(locale: Locale(lang));
        setSurface(
          tester,
          _sizes[form]!,
          dpr: form == FormFactor.desktop ? 1 : 2,
        );
        await tester.pumpWidget(testApp(env.services, formFactor: form));
        await settle(tester);
        expect(find.byType(OnboardingScreen), findsOneWidget);
        await _tap(tester, 'onboarding-next');

        // 1. «Найден сервер Kinolune — настроить?» on the first run.
        expect(find.text(l.serverSetupFoundTitle), findsOneWidget);
        expect(
          find.text(l.serverSetupFoundBody('Living room')),
          findsOneWidget,
        );
        await _tap(tester, 'found-server-setup-srv-1');
        expect(find.byType(ServerSetupScreen), findsOneWidget);
        expect(env.setup.calls.first, 'probe 192.168.1.50:8487 $_fp');
        expect(find.text(l.serverSetupStep(1, 4)), findsOneWidget);
        if (form == FormFactor.tv) {
          // The remote starts in the first field.
          final focused = FocusManager.instance.primaryFocus?.context;
          expect(
            focused == null
                ? null
                : find
                      .ancestor(
                        of: find.byWidget(focused.widget),
                        matching: find.byKey(
                          const ValueKey('server-owner-name'),
                        ),
                      )
                      .evaluate()
                      .isNotEmpty,
            isTrue,
          );
        }

        // 2. The owner; a wrong code is said in words, a right one goes on.
        await _enter(tester, 'server-owner-name', 'Denys');
        await _enter(tester, 'server-owner-password', 'short');
        await _enter(tester, 'server-owner-repeat', 'short');
        await _tap(tester, 'server-owner-next');
        expect(find.byKey(const ValueKey('server-owner-code')), findsNothing);
        expect(find.text(l.serverSetupPasswordShort), findsWidgets);
        await _enter(tester, 'server-owner-password', 'a long home password');
        await _enter(tester, 'server-owner-repeat', 'a long home password');
        // DSN-054: one question at a time, the code of the server is next.
        await _tap(tester, 'server-owner-next');
        expect(find.text(l.serverSetupStep(2, 4)), findsOneWidget);
        await _enter(tester, 'server-owner-code', 'WRONG');
        await _tap(tester, 'server-owner-submit');
        expect(find.text(l.serverSetupErrorCode), findsOneWidget);
        await _enter(tester, 'server-owner-code', _code);
        await _tap(tester, 'server-owner-submit');
        expect(find.text(l.serverSetupStep(3, 4)), findsOneWidget);
        // This device is connected at once: the server is a source.
        expect(env.link.calls, ['signIn $_address $_fp Denys']);
        expect(
          env.services.managedSources.where(
            (s) => s.type == SourceType.kinolune,
          ),
          hasLength(1),
        );

        // SYNC-023: and its family of devices syncs through the server.
        final sync = env.services.sync as FakeDeviceSync;
        expect(sync.servers, [
          (id: 'srv-1', address: _address, code: 'one-time'),
        ]);

        // 3. Two folders on the server. LIB-031: the type is not asked —
        // a folder may hold anything and the app sorts it; telling the
        // type is an optional hint on the chosen folder.
        final session = env.setup.session!;
        await _tap(tester, 'server-folder-/media');
        await _tap(tester, 'server-folder-/media/Movies');
        expect(find.text('/media/Movies'), findsOneWidget);
        await _tap(tester, 'server-folder-add');
        expect(find.byKey(const ValueKey('server-kind-dialog')), findsNothing);
        await _tap(tester, 'server-folder-up');
        await _tap(tester, 'server-folder-/media/Music');
        await _tap(tester, 'server-folder-add');
        expect(find.byKey(const ValueKey('server-kind-dialog')), findsNothing);
        await _tap(tester, 'server-chosen-kind-/media/Music');
        expect(find.byKey(const ValueKey('server-kind-auto')), findsOneWidget);
        await _tap(tester, 'server-kind-music');
        expect(
          find.byKey(const ValueKey('server-chosen-/media/Movies')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('server-chosen-/media/Music')),
          findsOneWidget,
        );

        // 4. The scan, live.
        await _tap(tester, 'server-folders-next');
        expect(find.text(l.serverSetupStep(4, 4)), findsOneWidget);
        expect(session.listeners, greaterThan(0));
        expect(session.calls.where((c) => c.startsWith('add ')), [
          'add Movies /media/Movies video',
          'add ${l.serverSetupKindMusic} /media/Music music',
        ]);
        await settle(tester, 8);
        expect(
          find.text('${l.serverSetupScanFiles(3)} · ${l.serverSetupScanDone}'),
          findsNWidgets(2),
        );
        // The end has words of its own (DSN-054).
        expect(find.text(l.serverSetupReadyTitle), findsOneWidget);
        expect(find.text(l.serverSetupScanFiles(6)), findsOneWidget);
        expect(find.text(l.serverSetupScanTitle), findsNothing);
        if (form == FormFactor.tv) {
          final focused = FocusManager.instance.primaryFocus?.context;
          expect(
            focused != null &&
                find
                    .ancestor(
                      of: find.byWidget(focused.widget),
                      matching: find.byKey(
                        const ValueKey('server-setup-open-library'),
                      ),
                    )
                    .evaluate()
                    .isNotEmpty,
            isTrue,
            reason: 'one OK opens the library',
          );
        }

        // Then the library: the setup and the first run end.
        await _tap(tester, 'server-setup-open-library');
        await settle(tester, 6);
        expect(find.byType(ServerSetupScreen), findsNothing);
        expect(find.byType(OnboardingScreen), findsNothing);
        expect(find.byType(AppShell), findsOneWidget);
        expect(env.services.onboardingPending, isFalse);
        expect(
          env.services.serverSessions.of(_address),
          same(session),
          reason: 'Settings → Server goes on without a second sign-in',
        );
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('home shows the notice while the app is open; «Не сейчас» '
      'hides it', (tester) async {
    final env = await _services(onboarded: true);
    setSurface(tester, const Size(1280, 900));
    await tester.pumpWidget(testApp(env.services));
    await settle(tester);
    final en = lookupAppLocalizations(const Locale('en'));
    expect(find.byKey(const ValueKey('home-server-banner')), findsOneWidget);
    expect(find.text(en.serverSetupBannerLine('Living room')), findsOneWidget);
    await _tap(tester, 'home-server-banner-dismiss');
    expect(find.byKey(const ValueKey('home-server-banner')), findsNothing);

    // A server that is set up is no notice on home.
    final other = await _services(
      onboarded: true,
      servers: const [
        DiscoveredServer(name: 'NAS', host: '192.168.1.9', port: 8487),
      ],
    );
    await tester.pumpWidget(testApp(other.services));
    await settle(tester);
    expect(find.byKey(const ValueKey('home-server-banner')), findsNothing);
  });

  testWidgets('a server that is set up: «Добавить этот сервер» signs in '
      'with the announced certificate', (tester) async {
    final env = await _services(
      servers: const [
        DiscoveredServer(
          name: 'NAS',
          host: '192.168.1.50',
          port: 8487,
          id: 'srv-2',
          fingerprint: _fp,
        ),
      ],
    );
    setSurface(tester, const Size(1280, 900));
    await tester.pumpWidget(testApp(env.services));
    await settle(tester);
    await _tap(tester, 'onboarding-next');
    final en = lookupAppLocalizations(const Locale('en'));
    expect(find.text(en.serverSetupAddServerBody('NAS')), findsOneWidget);
    await _tap(tester, 'found-server-add-srv-2');
    expect(env.link.calls, ['probe 192.168.1.50:8487']);
    await _enter(tester, 'kinolune-user', 'Denys');
    await _enter(tester, 'kinolune-password', 'a long home password');
    await _tap(tester, 'kinolune-submit');
    expect(env.link.calls.last, 'signIn $_address $_fp Denys');
    // Added: the row goes away.
    expect(find.byKey(const ValueKey('found-server-add-srv-2')), findsNothing);
  });

  // SRV-026: the QR code of the server's web page.
  testWidgets('the link of the web page adds a set-up server: by the '
      'announcement, by the address, once', (tester) async {
    const onLan = DiscoveredServer(
      name: 'NAS',
      host: '192.168.1.50',
      port: 8487,
      id: 'srv-2',
      fingerprint: _fp,
    );
    for (final servers in const [
      [onLan],
      <DiscoveredServer>[],
    ]) {
      final env = await _services(onboarded: true, servers: servers);
      setSurface(tester, const Size(1280, 900));
      await tester.pumpWidget(testApp(env.services));
      await settle(tester);
      final context = tester.element(find.byType(HomeScreen));
      Future<bool> open() => openNewServer(
        context,
        'srv-2',
        address: '192.168.1.50:8487',
        timeout: const Duration(milliseconds: 50),
      );
      var result = open();
      await tester.pump(kServerLookupWithAddress);
      await settle(tester);
      expect(env.link.calls, ['probe 192.168.1.50:8487']);
      await _enter(tester, 'kinolune-user', 'Denys');
      await _enter(tester, 'kinolune-password', 'a long home password');
      await _tap(tester, 'kinolune-submit');
      expect(env.link.calls.last, 'signIn $_address $_fp Denys');
      expect(await result, isTrue);

      // The same code again: said, not added twice.
      final calls = env.link.calls.length;
      result = open();
      await settle(tester);
      expect(await result, isTrue);
      expect(
        find.byKey(const ValueKey('server-already-added')),
        findsOneWidget,
      );
      expect(env.link.calls.length, calls);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    }
  });

  // BUG-401: Settings are closed for a kid, a link is no way around them.
  for (final setUp in [false, true]) {
    testWidgets('a kid profile: the link of a '
        '${setUp ? 'set-up' : 'new'} server asks the parent PIN', (
      tester,
    ) async {
      final env = await _services(
        onboarded: true,
        kid: true,
        servers: setUp ? const [] : const [_newServer],
      );
      setSurface(tester, const Size(1280, 900));
      await tester.pumpWidget(testApp(env.services));
      await settle(tester);
      final id = setUp ? 'srv-2' : 'srv-1';
      final address = setUp ? '192.168.1.50:8487' : null;
      final en = lookupAppLocalizations(const Locale('en'));
      final form = setUp
          ? find.byKey(const ValueKey('kinolune-user'))
          : find.byType(ServerSetupScreen);
      late Future<bool> opened;
      Future<void> open() async {
        opened = openNewServer(
          tester.element(find.byType(HomeScreen)),
          id,
          address: address,
          timeout: const Duration(milliseconds: 50),
        );
        await tester.pump(kServerLookupWithAddress);
        await settle(tester);
        expect(find.byKey(const ValueKey('pin-dialog')), findsOneWidget);
        expect(find.text(en.sourcesParentPin), findsOneWidget);
        expect(form, findsNothing);
        expect(env.link.calls, isEmpty);
      }

      // Closed without a PIN: nothing opens.
      await open();
      Navigator.of(tester.element(find.byKey(const ValueKey('pin-dialog'))))
          .pop();
      await settle(tester);
      expect(await opened, isFalse);
      expect(form, findsNothing);

      await open();
      for (final d in '1234'.split('')) {
        await tester.tap(find.byKey(ValueKey('pin-key-$d')).last);
        await tester.pump();
      }
      await tester.tap(find.byKey(const ValueKey('pin-key-ok')).last);
      await settle(tester);
      expect(form, findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    });
  }

  testWidgets('the setup of a server that got an owner meanwhile offers '
      'the sign-in', (tester) async {
    final env = await _services(onboarded: true);
    env.setup.setUp = true;
    setSurface(tester, const Size(1280, 900));
    await tester.pumpWidget(testApp(env.services));
    await settle(tester);
    await _tap(tester, 'home-server-banner');
    final en = lookupAppLocalizations(const Locale('en'));
    expect(find.text(en.serverSetupErrorTaken), findsOneWidget);
    expect(
      find.byKey(const ValueKey('server-setup-add-instead')),
      findsOneWidget,
    );
  });

  for (final lang in ['ru', 'en', 'uk']) {
    testWidgets('Settings → Server in $lang: sign in, folders, add, remove, '
        'rescan', (tester) async {
      final l = lookupAppLocalizations(Locale(lang));
      final env = await _services(onboarded: true, locale: Locale(lang));
      await env.link.signIn(
        address: _address,
        fingerprint: _fp,
        username: 'Denys',
        password: 'x',
        name: 'Living room',
      );
      await env.services.refreshSources();
      setSurface(tester, const Size(1280, 900));
      await tester.pumpWidget(testApp(env.services, section: Section.settings));
      await settle(tester);
      expect(find.text(l.settingsServerTitle), findsWidgets);
      final source = env.services.managedSources.single;
      await _tap(tester, 'settings-server-${source.id}');
      expect(find.byType(ServerManageScreen), findsOneWidget);

      // The owner's password once per run.
      await _enter(tester, 'server-manage-password', 'wrong password');
      await _tap(tester, 'server-manage-sign-in');
      expect(find.text(l.serverSetupErrorSignIn), findsOneWidget);
      await _enter(tester, 'server-manage-password', 'a long home password');
      await _tap(tester, 'server-manage-sign-in');
      expect(env.setup.calls.last, 'signIn $_address $_fp Denys');
      final session = env.setup.session!;
      expect(find.text(l.serverManageStatusIdle), findsOneWidget);
      // UI-064: «Аккаунт AniDB» under the folders (this server is older).
      expect(find.byKey(const ValueKey('server-anidb')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('server-anidb-unsupported')),
        findsOneWidget,
      );

      // Add a folder through the same picker.
      await _tap(tester, 'server-manage-add');
      await _tap(tester, 'server-folder-/media');
      await _tap(tester, 'server-folder-/media/Shows');
      await _tap(tester, 'server-folder-add');
      // LIB-031: no question; the library takes the folder's name.
      expect(session.calls, contains('add Shows /media/Shows video'));
      await settle(tester, 8);
      expect(find.byKey(const ValueKey('server-library-1')), findsOneWidget);
      expect(find.textContaining(l.serverSetupScanFiles(3)), findsWidgets);

      // The type can still be told as a hint: a personal library (never
      // recognized) is still possible here.
      await _tap(tester, 'server-manage-add');
      await _tap(tester, 'server-add-kind-hint');
      await _tap(tester, 'server-folder-/media');
      await _tap(tester, 'server-folder-/media/Music');
      await _tap(tester, 'server-folder-add');
      expect(find.byKey(const ValueKey('server-kind-dialog')), findsOneWidget);
      await _tap(tester, 'server-kind-personal');
      expect(
        session.calls,
        contains('add ${l.serverSetupKindPersonal} /media/Music personal'),
      );
      await settle(tester, 8);
      expect(find.byKey(const ValueKey('server-library-2')), findsOneWidget);

      await _tap(tester, 'server-library-more-1');
      await _tap(tester, 'server-library-rescan-1');
      await _tap(tester, 'server-manage-rescan-all');
      expect(session.calls, containsAll(['rescan 1', 'rescan all']));

      await _tap(tester, 'server-library-more-1');
      await _tap(tester, 'server-library-remove-1');
      expect(find.text(l.serverManageRemoveConfirm('Shows')), findsOneWidget);
      await _tap(tester, 'server-remove-confirm');
      expect(session.calls, contains('remove 1'));
      expect(find.byKey(const ValueKey('server-library-1')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final form in [FormFactor.phone, FormFactor.desktop, FormFactor.tv]) {
    for (final lang in ['ru', 'en', 'uk']) {
      testWidgets(
        'SRV-028 on ${form.name} in $lang: a closed folder is said to '
        'be closed, with the command; the computer itself is no folder',
        (tester) async {
          final l = lookupAppLocalizations(Locale(lang));
          final env = await _services(onboarded: true, locale: Locale(lang));
          final session = FakeSession('Denys')
            ..closed.add('/media/Movies')
            ..rootsAnswer = ServerFolderRoots(
              [
                FakeSession.closedFolder('Movies', '/media/Movies'),
                const ServerFolder(name: 'media', path: '/media'),
                const ServerFolder(name: '/', path: '/'),
              ],
              limited: false,
              installCommand: 'curl x | sh -s -- --docker',
            );
          final picked = <String>[];
          setSurface(tester, _sizes[form]!, dpr: 1);
          await tester.pumpWidget(testApp(env.services, formFactor: form));
          await settle(tester);
          final at = tester.element(find.byType(Navigator).first);
          unawaited(
            Navigator.of(at).push(
              MaterialPageRoute<void>(
                builder: (_) => Scaffold(
                  body: SingleChildScrollView(
                    child: ServerFolderPicker(
                      session: session,
                      onPick: (f) async => picked.add(f.path),
                    ),
                  ),
                ),
              ),
            ),
          );
          await settle(tester, 8);
          expect(find.text(l.serverFolderClosed), findsOneWidget);
          expect(find.text(l.serverFolderMissing), findsOneWidget);
          expect(
            find.text(
              'curl x | sh -s -- --docker --whole-computer --media '
              '${l.serverFolderExample}',
            ),
            findsOneWidget,
            reason: 'the whole command, nothing to remember',
          );

          await _tap(tester, 'server-folder-/media/Movies');
          expect(
            find.text(l.serverFolderClosedBody('/media/Movies')),
            findsOneWidget,
          );
          expect(
            find.text("sudo setfacl -m u:10001:rx '/media/Movies'"),
            findsOneWidget,
          );
          expect(find.byKey(const ValueKey('server-folder-add')), findsNothing);
          expect(
            find.byKey(const ValueKey('server-folder-open-command-copy')),
            form == FormFactor.tv ? findsNothing : findsOneWidget,
          );
          // Still closed, then the command was run.
          await _tap(tester, 'server-folder-again');
          expect(
            find.byKey(const ValueKey('server-folder-closed')),
            findsOneWidget,
          );
          session.closed.clear();
          await _tap(tester, 'server-folder-again');
          expect(
            find.byKey(const ValueKey('server-folder-closed')),
            findsNothing,
          );
          await _tap(tester, 'server-folder-add');
          expect(picked, ['/media/Movies']);

          // The whole computer: its folders, but not itself.
          await _tap(tester, 'server-folder-roots');
          expect(find.text(l.serverFolderComputer), findsOneWidget);
          await _tap(tester, 'server-folder-/');
          expect(find.byKey(const ValueKey('server-folder-add')), findsNothing);
          expect(
            find.byKey(const ValueKey('server-folder-pick-/media')),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  for (final form in [FormFactor.desktop, FormFactor.tv]) {
    testWidgets('SRV-028 on ${form.name}: arrows and OK go through a closed '
        'folder and back, and it is said aloud', (tester) async {
      final semantics = tester.ensureSemantics();
      final env = await _services(onboarded: true);
      final session = FakeSession('Denys')
        ..closed.add('/media/Movies')
        ..rootsAnswer = ServerFolderRoots([
          const ServerFolder(name: 'media', path: '/media'),
          FakeSession.closedFolder('Movies', '/media/Movies'),
        ]);
      setSurface(tester, _sizes[form]!, dpr: 1);
      await tester.pumpWidget(testApp(env.services, formFactor: form));
      await settle(tester);
      unawaited(
        Navigator.of(tester.element(find.byType(Navigator).first)).push(
          MaterialPageRoute<void>(
            builder: (_) => Scaffold(
              body: SingleChildScrollView(
                child: Column(
                  children: [
                    TextButton(
                      key: const ValueKey('before'),
                      autofocus: true,
                      onPressed: () {},
                      child: const Text('before'),
                    ),
                    ServerFolderPicker(session: session, onPick: (_) async {}),
                    TextButton(onPressed: () {}, child: const Text('after')),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await settle(tester, 8);
      bool on(String key) {
        final at = FocusManager.instance.primaryFocus!.context!;
        var found = false;
        at.visitAncestorElements((e) {
          found = e.widget.key == ValueKey(key);
          return !found;
        });
        return found;
      }

      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await settle(tester, 4);
      }

      expect(find.byKey(const ValueKey('server-folder-missing')), findsNothing);
      expect(on('before'), isTrue, reason: 'the first list takes no focus');
      await press(LogicalKeyboardKey.arrowDown);
      await press(LogicalKeyboardKey.arrowDown);
      expect(on('server-folder-/media/Movies'), isTrue);
      await press(LogicalKeyboardKey.enter);
      expect(on('server-folder-again'), isTrue);
      expect(
        tester.getSemantics(find.byType(ClosedFolderHelp)),
        isSemantics(isLiveRegion: true),
      );
      await press(LogicalKeyboardKey.enter);
      expect(on('server-folder-again'), isTrue, reason: 'closed still');
      for (var i = 0; i < 4 && !on('server-folder-up'); i++) {
        await press(LogicalKeyboardKey.arrowUp);
        if (on('server-folder-roots')) {
          await press(LogicalKeyboardKey.arrowLeft);
        }
      }
      expect(on('server-folder-up'), isTrue);
      await press(LogicalKeyboardKey.enter);
      expect(on('server-folder-/media/Movies'), isTrue, reason: 'back at it');
      // An ordinary folder keeps the focus inside too.
      await press(LogicalKeyboardKey.arrowUp);
      await press(LogicalKeyboardKey.enter);
      expect(on('before'), isFalse);
      expect(
        find.ancestor(
          of: find.byWidget(
            FocusManager.instance.primaryFocus!.context!.widget,
          ),
          matching: find.byType(ServerFolderPicker),
        ),
        findsOneWidget,
      );
      semantics.dispose();
    });
  }

  testWidgets('SRV-028: a disk without rights shows no command that fails', (
    tester,
  ) async {
    final l = lookupAppLocalizations(const Locale('en'));
    final env = await _services(onboarded: true);
    await tester.pumpWidget(testApp(env.services));
    await settle(tester);
    unawaited(
      Navigator.of(tester.element(find.byType(Navigator).first)).push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(
            body: ClosedFolderHelp(path: '/mnt/fat', disk: true),
          ),
        ),
      ),
    );
    await settle(tester, 8);
    expect(find.text(l.serverFolderDisk), findsOneWidget);
    expect(find.text(l.serverFolderClosedCommand), findsNothing);
  });

  testWidgets('SRV-028: a library that is empty for lack of rights says so', (
    tester,
  ) async {
    final l = lookupAppLocalizations(const Locale('en'));
    final env = await _services(onboarded: true);
    await env.link.signIn(
      address: _address,
      fingerprint: _fp,
      username: 'Denys',
      password: 'x',
      name: 'Living room',
    );
    await env.services.refreshSources();
    setSurface(tester, const Size(1280, 900));
    await tester.pumpWidget(testApp(env.services, section: Section.settings));
    await settle(tester);
    final source = env.services.managedSources.single;
    await _tap(tester, 'settings-server-${source.id}');
    await _enter(tester, 'server-manage-password', 'a long home password');
    await _tap(tester, 'server-manage-sign-in');
    env.setup.session!.libs.add(
      const ServerLibrary(
        id: 7,
        name: 'Films',
        path: '/home/anna/Films',
        content: 'video',
        lastScanMs: 1,
        closedFolders: 1,
        closedFolder: '/home/anna',
        openCommand: "sudo setfacl -m u:10001:rx '/home/anna'",
      ),
    );
    env.setup.session!.send(
      const ServerEvent(ServerEventKind.updated, libraryId: 7),
    );
    await settle(tester, 8);
    expect(find.textContaining(l.serverFolderNoAccess), findsOneWidget);
    expect(find.text(l.serverFolderClosedBody('/home/anna')), findsOneWidget);
    expect(find.text(l.serverManageStatusFolders(1)), findsOneWidget);
    expect(find.textContaining(l.serverSetupScanFiles(0)), findsNothing);
  });

  testWidgets('the phrase of a server follows its real state (DSN-054)', (
    tester,
  ) async {
    final en = lookupAppLocalizations(const Locale('en'));
    final env = await _services(onboarded: true);
    await env.link.signIn(
      address: _address,
      fingerprint: _fp,
      username: 'Denys',
      password: 'x',
      name: 'Living room',
    );
    await env.services.refreshSources();
    final session = FakeSession('Denys')
      ..away = true
      ..libs.addAll(const [
        ServerLibrary(
          id: 1,
          name: 'Films',
          content: 'video',
          path: '/media/Films',
          files: 4,
        ),
        ServerLibrary(
          id: 2,
          name: 'Archive',
          content: 'video',
          path: '/media/Archive',
          files: 9,
          lastError: 'permission denied (os error 13)',
        ),
      ]);
    env.services.serverSessions.keep(session);
    setSurface(tester, const Size(1280, 900));
    await tester.pumpWidget(testApp(env.services));
    await settle(tester);
    unawaited(
      tester
          .state<NavigatorState>(find.byType(Navigator).last)
          .push(
            MaterialPageRoute<void>(
              builder: (_) => ServerManageScreen(
                source: env.services.managedSources.single,
              ),
            ),
          ),
    );
    await settle(tester);
    String phrase() => tester
        .widget<Text>(find.byKey(const ValueKey('server-manage-status')))
        .data!;
    expect(phrase(), en.serverManageStatusAway);
    expect(find.byKey(const ValueKey('server-manage-add')), findsNothing);

    session.away = false;
    await _tap(tester, 'server-manage-retry');
    expect(phrase(), en.serverManageStatusFolders(1));
    // In the words of a person, not of the system.
    expect(find.text(en.serverManageFolderDenied), findsOneWidget);
    expect(find.textContaining('os error'), findsNothing);

    session.libs[1] = const ServerLibrary(
      id: 2,
      name: 'Archive',
      content: 'video',
      path: '/media/Archive',
      files: 9,
    );
    session.send(const ServerEvent(ServerEventKind.updated, libraryId: 2));
    await settle(tester, 4);
    expect(phrase(), en.serverManageStatusIdle);

    session.away = true;
    session.send(const ServerEvent(ServerEventKind.disconnected));
    await settle(tester, 4);
    expect(phrase(), en.serverManageStatusAway);
  });

  test('the reasons of a folder in words', () {
    final en = lookupAppLocalizations(const Locale('en'));
    for (final (raw, words) in [
      ('Permission denied (os error 13)', en.serverManageFolderDenied),
      ('No such file or directory (os error 2)', en.serverManageFolderMissing),
      ('Access is denied. (os error 5)', en.serverManageFolderDenied),
      ('connection timed out', en.serverManageFolderSlow),
      ('disk quota', en.serverManageFolderUnread('disk quota')),
    ]) {
      expect(serverFolderProblem(en, raw), words, reason: raw);
    }
  });

  for (final (size, keyboard, text) in const [
    (Size(390, 844), 0.0, 1.0),
    (Size(390, 844), 336.0, 1.0),
    (Size(360, 640), 0.0, 1.0),
    (Size(360, 640), 260.0, 1.0),
    (Size(390, 844), 0.0, 2.0),
    (Size(390, 844), 336.0, 2.0),
  ]) {
    testWidgets('the first question of the setup keeps «Next» in sight: '
        '$size, keyboard $keyboard, text $text (DSN-054)', (tester) async {
      final env = await _services(onboarded: true, locale: const Locale('ru'));
      setSurface(tester, size);
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
      addTearDown(tester.view.resetViewInsets);
      tester.platformDispatcher.textScaleFactorTestValue = text;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        testApp(env.services, formFactor: FormFactor.phone),
      );
      await settle(tester);
      await _tap(tester, 'home-server-banner');
      final next = tester.getRect(
        find.byKey(const ValueKey('server-owner-next')),
      );
      expect(next.bottom, lessThanOrEqualTo(size.height - keyboard));
      expect(next.top, greaterThan(0));
      // The field that has the focus is over it.
      final name = tester.getRect(
        find.byKey(const ValueKey('server-owner-name')),
      );
      expect(name.bottom, lessThanOrEqualTo(next.top));
      expect(name.top, greaterThanOrEqualTo(0));
      expect(tester.takeException(), isNull);
    });
  }

  for (final lang in ['ru', 'en', 'uk']) {
    testWidgets('Settings → Server in $lang shows who must update '
        '(PKG-001)', (tester) async {
      final l = lookupAppLocalizations(Locale(lang));
      final env = await _services(onboarded: true, locale: Locale(lang));
      env.setup.compatAnswer = const ServerCompat(
        serverMajor: 1,
        server: ServerCompatAdvice.updateServer,
        serverAppVersion: '2.0.0',
      );
      await env.link.signIn(
        address: _address,
        fingerprint: _fp,
        username: 'Denys',
        password: 'x',
        name: 'Living room',
      );
      await env.services.refreshSources();
      setSurface(tester, const Size(1280, 900));
      await tester.pumpWidget(testApp(env.services, section: Section.settings));
      await settle(tester);
      final source = env.services.managedSources.single;
      await _tap(tester, 'settings-server-${source.id}');
      expect(find.text(l.serverCompatServerOutdated('2.0.0')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Settings → Server without a server says it is found by '
      'itself', (tester) async {
    final env = await _services(onboarded: true, servers: const []);
    setSurface(tester, const Size(1280, 900));
    await tester.pumpWidget(testApp(env.services, section: Section.settings));
    await settle(tester);
    expect(find.byKey(const ValueKey('settings-server-none')), findsOneWidget);
  });

  test('the error words follow what the user did', () {
    final en = lookupAppLocalizations(const Locale('en'));
    const forbidden = ServerAdminException(ServerErrorCode.forbidden);
    expect(
      serverErrorText(en, forbidden, owner: true),
      en.serverSetupErrorCode,
    );
    expect(
      serverErrorText(en, forbidden, folders: true),
      en.serverSetupErrorOutside,
    );
    expect(
      serverErrorText(
        en,
        const ServerAdminException(ServerErrorCode.conflict),
        owner: true,
      ),
      en.serverSetupErrorTaken,
    );
    expect(
      serverErrorText(en, const ServerAdminException(ServerErrorCode.network)),
      en.serverSetupErrorNetwork,
    );
    expect(ServerErrorCode.fromCore('not_found'), ServerErrorCode.notFound);
    expect(ServerErrorCode.fromCore('new_code'), ServerErrorCode.other);
  });

  test('library names: the type, with the folder when a type repeats', () {
    final en = lookupAppLocalizations(const Locale('en'));
    const a = ChosenFolder(
      folder: ServerFolder(name: 'Films', path: '/m/Films'),
      kind: ServerFolderKind.movies,
    );
    const b = ChosenFolder(
      folder: ServerFolder(name: 'Kids', path: '/m/Kids'),
      kind: ServerFolderKind.movies,
    );
    const c = ChosenFolder(
      folder: ServerFolder(name: 'Songs', path: '/m/Songs'),
      kind: ServerFolderKind.music,
    );
    expect(chosenLibraryName(en, c, [a, c]), 'Music');
    expect(chosenLibraryName(en, a, [a, b, c]), 'Movies — Films');
    expect(ServerFolderKind.anime.content, 'video');
    // LIB-031: a folder the app sorts keeps its own name; it is `video`
    // on the server, which decides every file.
    const d = ChosenFolder(
      folder: ServerFolder(name: 'Everything', path: '/m/Everything'),
      kind: ServerFolderKind.auto,
    );
    expect(chosenLibraryName(en, d, [a, d]), 'Everything');
    expect(ServerFolderKind.auto.content, 'video');
    expect(ServerFolderKind.values.first, ServerFolderKind.auto);
    // Two chosen folders with the same name: told apart by the folder
    // above, also against the libraries already on the server.
    const v1 = ChosenFolder(
      folder: ServerFolder(name: 'Video', path: '/media/a/Video'),
      kind: ServerFolderKind.auto,
    );
    const v2 = ChosenFolder(
      folder: ServerFolder(name: 'Video', path: '/mnt/b/Video'),
      kind: ServerFolderKind.auto,
    );
    expect(chosenLibraryName(en, v1, [v1, v2]), 'Video (a)');
    expect(chosenLibraryName(en, v2, [v1, v2]), 'Video (b)');
    expect(uniqueLibraryName('Video', v2.folder, ['Other']), 'Video');
    expect(uniqueLibraryName('Video', v2.folder, ['Video']), 'Video (b)');
    expect(
      uniqueLibraryName('Video', v2.folder, ['Video', 'Video (b)']),
      'Video (b) 2',
    );
    expect(uniqueLibraryName('Music', c.folder, ['Music']), 'Music — Songs');
  });

  test('a found server: its address and sameness', () {
    const v6 = DiscoveredServer(name: 'x', host: 'fd00::5', port: 8487);
    expect(v6.address, '[fd00::5]:8487');
    expect(_newServer.address, '192.168.1.50:8487');
    expect(
      _newServer.sameAs(
        const DiscoveredServer(name: 'y', host: '10.0.0.1', id: 'srv-1'),
      ),
      isTrue,
    );
  });

  // SRV-023: «Найден новый сервер — нажмите, чтобы настроить».
  group('new-server link', () {
    testWidgets('kinolune://setup?server=<id> opens the setup of the server '
        'the LAN announces', (tester) async {
      final env = await _services(onboarded: true);
      setSurface(tester, const Size(1280, 900));
      await tester.pumpWidget(testApp(env.services));
      await settle(tester);
      final link = AppLink.parse('kinolune://setup?server=srv-1')!;
      expect(link, isA<NewServerLink>());
      final shell = tester.state<AppShellState>(find.byType(AppShell));
      Object? failed;
      openAppLink(shell, link).catchError((Object e) => failed = e).ignore();
      await settle(tester, 8);
      expect(failed, isNull);
      expect(
        find.byType(ServerSetupScreen, skipOffstage: false),
        findsOneWidget,
      );
      // The address and certificate are the announced ones.
      final screen = tester.widget<ServerSetupScreen>(
        find.byType(ServerSetupScreen),
      );
      expect(screen.server.fingerprint, _fp);
      expect(screen.server.address, '192.168.1.50:8487');
      expect(tester.takeException(), isNull);
    });

    testWidgets('a server that is not on this LAN (a push to a CGNAT '
        'neighbour, set up meanwhile) opens nothing', (tester) async {
      final env = await _services(
        onboarded: true,
        servers: const [
          // Set up meanwhile: same id, no `setup=1`.
          DiscoveredServer(
            name: 'Living room',
            host: '192.168.1.50',
            port: 8487,
            id: 'srv-1',
          ),
        ],
      );
      setSurface(tester, const Size(1280, 900));
      await tester.pumpWidget(testApp(env.services));
      await settle(tester);
      final shell = tester.state<AppShellState>(find.byType(AppShell));
      unawaited(
        openAppLink(shell, AppLink.parse('kinolune://setup?server=srv-1')!),
      );
      unawaited(
        openAppLink(shell, AppLink.parse('kinolune://setup?server=other')!),
      );
      // The link waits for a frame, then looks for the server for 15 s.
      await tester.pump();
      await tester.pump(const Duration(seconds: 16));
      await settle(tester);
      expect(find.byType(ServerSetupScreen), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Settings → Server: the event «new server» of the server '
        'itself offers its setup', (tester) async {
      final en = lookupAppLocalizations(const Locale('en'));
      final env = await _services(onboarded: true);
      await env.link.signIn(
        address: _address,
        fingerprint: _fp,
        username: 'Denys',
        password: 'x',
        name: 'Home',
      );
      await env.services.refreshSources();
      setSurface(tester, const Size(1280, 900));
      await tester.pumpWidget(testApp(env.services, section: Section.settings));
      await settle(tester);
      final source = env.services.managedSources.single;
      await _tap(tester, 'settings-server-${source.id}');
      await _enter(tester, 'server-manage-password', 'a long home password');
      await _tap(tester, 'server-manage-sign-in');
      final session = env.setup.session!;
      session._events.add(
        const ServerEvent(
          ServerEventKind.serverFound,
          serverId: 'srv-1',
          serverName: 'Living room',
        ),
      );
      await settle(tester);
      expect(
        find.byKey(const ValueKey('server-manage-new-srv-1')),
        findsOneWidget,
      );
      expect(find.text(en.serverSetupBannerLine('Living room')), findsWidgets);
      await _tap(tester, 'server-manage-new-srv-1');
      await settle(tester, 8);
      expect(find.byType(ServerSetupScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the switch «Сообщать о новых серверах в сети» turns the '
        'background notice off and on', (tester) async {
      final l = lookupAppLocalizations(const Locale('ru'));
      final env = await _services(onboarded: true, locale: const Locale('ru'));
      final background = _RecordingBackground();
      final notices = ServerNotices(
        seen: ServerNoticeSeen(File('/nonexistent/$kServerNoticesFile')),
        preferences: env.services.preferences,
        background: background,
      );
      final services = AppServices(
        library: env.services.library,
        secureStore: MemorySecureStore(),
        preferences: env.services.preferences,
        playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
        sourceManager: env.manager,
        discovery: StaticSourceDiscovery(const [], servers: const []),
        sync: FakeDeviceSync.demo(),
        clock: () => demoNow,
        imageCache: demoImageCache(),
        kinolune: env.link,
        serverSetup: env.setup,
        serverNotices: notices,
      );
      await services.init();
      await services.setLocale(const Locale('ru'));
      setSurface(tester, const Size(1280, 900));
      await tester.pumpWidget(testApp(services, section: Section.settings));
      await settle(tester);
      expect(find.text(l.serverManageNoticeSwitch), findsOneWidget);
      await _tap(tester, 'settings-server-notice');
      expect(background.applied, [false]);
      expect(
        await services.preferences.read(Preferences.serverNoticeAgent),
        'false',
      );
      await _tap(tester, 'settings-server-notice');
      expect(background.applied, [false, true]);
      expect(
        await services.preferences.read(Preferences.serverNoticeAgent),
        isNull,
      );
      expect(tester.takeException(), isNull);
    });
  });
}

class _RecordingBackground implements NoticeBackground {
  final applied = <bool>[];

  @override
  bool get supported => true;

  @override
  Future<void> apply({required bool on}) async => applied.add(on);
}

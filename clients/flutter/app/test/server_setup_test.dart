// SPDX-License-Identifier: MPL-2.0
//
// SRV-021, SRV-029 in the app: a Kinolune server without an owner is found
// on the network and set up on one page without a browser — the server's
// setup code, a name and a password (this device is signed in as a source
// at once, the family's devices are let in), two folders picked on the
// server right there, saved, the scan with live progress, then the
// library. On phone, desktop and TV, in ru, en and uk. What went wrong
// stands beside its field and loses nothing. Also: the home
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
import 'package:kinolune/sources/remote_access.dart';
import 'package:kinolune/sources/server_admin.dart';
import 'package:kinolune/sources/server_notice.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:kinolune/widgets/closed_folder_help.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/twitch/twitch_archive.dart' show TwitchRecordRule;
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/fake_remote_access.dart';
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

  // An empty trash (SRV-030: server_delete_test.dart).
  @override
  Future<List<ServerTrashed>?> trash() async => const [];

  @override
  Future<void> restoreTrashed(ServerTrashed item) => throw UnimplementedError();

  @override
  Future<void> purgeTrashed(ServerTrashed item) => throw UnimplementedError();

  // An older server (UI-086: server_machine_test.dart).
  @override
  Future<ServerMachine?> machine() async => null;

  @override
  Future<String> renameServer(String name) async => name;

  // No timer for the night (SRV-035: server_machine_test.dart).
  @override
  Future<ServerNightUpdate?> nightUpdate() async => null;

  @override
  Future<ServerNightUpdate?> setNightUpdate({required bool enabled}) async =>
      null;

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

  /// What the server says to a folder, once.
  final refuse = <String, ServerAdminException>{};

  /// The server does not answer.
  bool away = false;

  /// False: a person who only watches; the server tells them nothing.
  bool owner = true;

  @override
  Future<ServerStatus> status() async => !owner
      ? throw const ServerAdminException(ServerErrorCode.forbidden)
      : away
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
    if (refuse.remove(path) case final e?) throw e;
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

  /// What [signIn] finds: the owner or somebody else, folders or none.
  bool owner = true, hasFolders = false;

  /// What the next [setup] fails with, once.
  ServerAdminException? fail;

  /// [setup] answers only after this.
  Completer<void>? hold;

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
    if (hold case final h?) await h.future;
    if (fail case final e?) {
      fail = null;
      // The server did its part, only the answer is lost.
      if (e.code == ServerErrorCode.answerLost) setUp = true;
      if (e.code == ServerErrorCode.conflict) setUp = true;
      throw e;
    }
    if (setUp) throw const ServerAdminException(ServerErrorCode.conflict);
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
    final s = session = FakeSession(name)..owner = owner;
    if (hasFolders) {
      await s.addLibrary(
        name: 'Movies',
        path: '/media/Movies',
        kind: ServerFolderKind.auto,
      );
      s.calls.clear();
    }
    return s;
  }

  @override
  Future<ServerSession> signInToSource({
    required String sourceId,
    required String name,
    required String password,
  }) => signIn(address: _address, name: name, password: password);
}

/// Signs the server in as a source of the fake manager.
class FakeLink implements KinoluneLink {
  FakeLink(this.manager);

  final FakeSourceManager manager;
  final calls = <String>[];

  /// So many sign-ins fail.
  int fails = 0;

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
    if (fails > 0) {
      fails--;
      throw const SourceException(SourceErrorCode.unreachable);
    }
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
  _Env(this.services, this.setup, this.link, this.manager, this.remote);

  final AppServices services;
  final FakeSetupLink setup;
  final FakeLink link;
  final FakeSourceManager manager;
  final FakeRemoteAccess remote;

  String get others => _others(services.sync);
}

String _others(DeviceSync sync) => [
  for (final d in sync.devices())
    if (!d.thisDevice && d.kind != SyncDeviceKind.server) d.name,
].join(', ');

Finder _key(String k) => find.byKey(ValueKey(k));

/// Whether the focus is in the widget with [key].
bool _focusIn(String key) {
  final at = FocusManager.instance.primaryFocus?.context;
  if (at == null) return false;
  var inside = at.widget.key == ValueKey(key);
  at.visitAncestorElements((e) {
    inside = inside || e.widget.key == ValueKey(key);
    return !inside;
  });
  return inside;
}

String _typed(WidgetTester tester, String key) =>
    tester.widget<TextField>(find.byKey(ValueKey(key))).controller!.text;

Future<_Env> _services({
  List<DiscoveredServer> servers = const [_newServer],
  bool onboarded = false,
  Locale locale = const Locale('en'),
  bool kid = false,
  DeviceSync? sync,
}) async {
  final lib = FakeLibrary(scanStepDelay: Duration.zero);
  final manager = FakeSourceManager(lib);
  final prefs = MemoryPreferences();
  if (onboarded) await prefs.write(Preferences.onboardingDone, 'true');
  if (kid) await prefs.write(Preferences.profilesPickerOnStart, 'false');
  final setup = FakeSetupLink();
  final link = FakeLink(manager);
  final remote = FakeRemoteAccess();
  final s = AppServices(
    library: lib,
    secureStore: MemorySecureStore(),
    preferences: prefs,
    playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    sourceManager: manager,
    discovery: StaticSourceDiscovery(const [], servers: servers),
    sync: sync ?? FakeDeviceSync.demo(),
    clock: () => demoNow,
    imageCache: demoImageCache(),
    kinolune: link,
    remoteAccess: remote,
    serverSetup: setup,
    profileStore: kid ? FakeProfiles.demo(kidActive: true) : null,
  );
  await s.init();
  await s.setLocale(locale);
  return _Env(s, setup, link, manager, remote);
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
        expect(find.text('Living room'), findsOneWidget);
        // The first question is the code, the cursor stands in it.
        expect(_focusIn('server-owner-code'), isTrue);
        // Nothing to choose about the way to the server.
        expect(find.byKey(const ValueKey('server-more')), findsNothing);
        expect(
          find.byKey(const ValueKey('server-owner-code-paste')),
          form == FormFactor.tv ? findsNothing : findsOneWidget,
        );

        // 2. Code, name and password, all on this page. Wrong ones are said
        // beside their field, and what is typed stays.
        await _tap(tester, 'server-owner-submit');
        expect(find.text(l.serverSetupCodeEmpty), findsOneWidget);
        expect(find.text(l.serverSetupNameEmpty), findsOneWidget);
        expect(_focusIn('server-owner-code'), isTrue);
        // Put right: what was wrong goes at once, not with the next press.
        await _enter(tester, 'server-owner-code', 'WRONG');
        expect(find.text(l.serverSetupCodeEmpty), findsNothing);
        expect(find.text(l.serverSetupNameEmpty), findsOneWidget);
        await _enter(tester, 'server-owner-name', 'Denys');
        expect(find.text(l.serverSetupNameEmpty), findsNothing);
        await _enter(tester, 'server-owner-password', 'short');
        await _tap(tester, 'server-owner-submit');
        expect(_focusIn('server-owner-password'), isTrue);
        expect(env.setup.calls.where((c) => c.startsWith('setup')), isEmpty);
        await _enter(tester, 'server-owner-password', 'a long home password');
        await _tap(tester, 'server-owner-submit');
        expect(find.text(l.serverSetupErrorCode), findsOneWidget);
        expect(_focusIn('server-owner-code'), isTrue);
        expect(_typed(tester, 'server-owner-name'), 'Denys');
        expect(_typed(tester, 'server-owner-password'), 'a long home password');
        // However it is typed.
        await _enter(tester, 'server-owner-code', 'k7qm 2xpa 9rtd 4hwe');
        await _tap(tester, 'server-owner-submit');
        // The same page: the fields are one line now, the folders are here.
        expect(find.text(l.serverSetupYours('Denys')), findsOneWidget);
        expect(find.text(l.serverSetupFoldersTitle), findsOneWidget);
        expect(find.byKey(const ValueKey('server-owner-code')), findsNothing);
        if (form == FormFactor.tv) {
          expect(_focusIn('server-folder-/media'), isTrue);
        }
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
        // SRV-029: then its devices are let in, and no line comes later.
        final id = env.services.managedSources.single.id;
        expect(env.remote.calls, ['told $id', 'letFamilyIn $id']);
        // «Дополнительно» is there, closed.
        expect(find.byKey(const ValueKey('server-more')), findsOneWidget);
        expect(find.byKey(const ValueKey('server-remote')), findsNothing);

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

        // 4. Saved: the scan goes on in the same place, live.
        await _tap(tester, 'server-folders-save');
        expect(find.text(l.serverSetupAdded), findsOneWidget);
        expect(
          find.text(l.serverSetupAddedDevices(env.others)),
          findsOneWidget,
        );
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
        expect(find.text(l.serverSetupScanFiles(6)), findsOneWidget);
        expect(find.text(l.serverSetupScanBody), findsNothing);
        expect(
          _focusIn('server-setup-open-library'),
          isTrue,
          reason: 'one OK opens the library',
        );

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
    // BUG-488: found, so nothing says «nothing found», and it is the one
    // white action.
    expect(find.byKey(const ValueKey('onboarding-searching')), findsNothing);
    expect(
      tester
          .widget<KButton>(find.byKey(const ValueKey('found-server-add-srv-2')))
          .primary,
      isTrue,
    );
    await _tap(tester, 'found-server-add-srv-2');
    expect(env.link.calls, ['probe 192.168.1.50:8487']);
    await _enter(tester, 'kinolune-user', 'Denys');
    await _enter(tester, 'kinolune-password', 'a long home password');
    await _tap(tester, 'kinolune-submit');
    expect(env.link.calls.last, 'signIn $_address $_fp Denys');
    // SRV-029: its owner, and no folders yet: they are chosen right here.
    expect(find.byKey(const ValueKey('server-setup-yours')), findsOneWidget);
    expect(find.byKey(const ValueKey('server-owner-code')), findsNothing);
    await _tap(tester, 'server-folder-/media');
    await _tap(tester, 'server-folder-pick-/media/Movies');
    await _tap(tester, 'server-folders-save');
    expect(env.setup.session!.libs, hasLength(1));
    await _tap(tester, 'server-setup-open-library');
    // Added: the row goes away.
    expect(find.byKey(const ValueKey('found-server-add-srv-2')), findsNothing);
  });

  for (final (what, owner) in [
    ('who only watches', false),
    ('with folders', true),
  ]) {
    testWidgets('a person $what is not asked for folders after the sign-in', (
      tester,
    ) async {
      final phone = FakeDeviceSync(id: 'phone', name: 'Phone');
      final env = await _services(
        sync: phone,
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
      env.setup
        ..owner = owner
        ..hasFolders = true;
      setSurface(tester, const Size(1280, 900));
      await tester.pumpWidget(testApp(env.services));
      await settle(tester);
      await _tap(tester, 'onboarding-next');
      await _tap(tester, 'found-server-add-srv-2');
      await _enter(tester, 'kinolune-user', 'Denys');
      await _enter(tester, 'kinolune-password', 'a long home password');
      await _tap(tester, 'kinolune-submit');
      expect(find.byKey(const ValueKey('server-setup')), findsNothing);
      expect(
        find.byKey(const ValueKey('found-server-add-srv-2')),
        findsNothing,
      );
      // A session that may not manage the server is not kept.
      expect(env.setup.session!.calls, owner ? isEmpty : ['signOut']);
      // BUG-488: the history and the profiles come with the films.
      expect(phone.servers.map((s) => s.id), owner ? ['srv-1'] : isEmpty);
      expect(phone.paired, owner);
    });
  }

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
      env.setup
        ..hasFolders = true
        ..setUp = true;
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
      env.setup.setUp = setUp;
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

  group('one page (SRV-029)', () {
    final l = lookupAppLocalizations(const Locale('ru'));

    Future<_Env> open(WidgetTester tester, {DeviceSync? sync}) async {
      final env = await _services(
        onboarded: true,
        locale: const Locale('ru'),
        sync: sync,
      );
      setSurface(tester, const Size(1280, 900));
      await tester.pumpWidget(testApp(env.services));
      await settle(tester);
      await _tap(tester, 'home-server-banner');
      return env;
    }

    Future<void> owner(WidgetTester tester) async {
      await _enter(tester, 'server-owner-code', _code);
      await _enter(tester, 'server-owner-name', 'Denys');
      await _enter(tester, 'server-owner-password', 'a long home password');
      await _tap(tester, 'server-owner-submit');
    }

    test('the code out of what was pasted', () {
      for (final text in [
        _code,
        ' $_code\n',
        _code.toLowerCase(),
        _code.replaceAll('-', ''),
        _code.replaceAll('-', ' '),
        'Setup code: $_code',
        'the code $_code is for one use',
        'kinolune://setup?server=srv-1&code=$_code',
      ]) {
        expect(setupCodeIn(text), _code, reason: text);
      }
      expect(setupCodeIn(' WRONG '), 'WRONG');
      expect(setupCodeIn(''), '');
    });

    testWidgets('«Вставить» takes the code and goes to the next question', (
      tester,
    ) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => call.method == 'Clipboard.getData'
            ? {'text': 'Setup code: ${_code.toLowerCase()}\n'}
            : null,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await open(tester);
      await _tap(tester, 'server-owner-code-paste');
      expect(_typed(tester, 'server-owner-code'), _code);
      expect(_focusIn('server-owner-name'), isTrue);
    });

    testWidgets('a code that is known already is in its field', (tester) async {
      final env = await _services(onboarded: true);
      setSurface(tester, const Size(1280, 900));
      await tester.pumpWidget(testApp(env.services));
      await settle(tester);
      unawaited(
        openServerSetup(
          tester.element(find.byType(HomeScreen)),
          _newServer,
          code: _code.toLowerCase(),
        ),
      );
      await settle(tester);
      expect(_typed(tester, 'server-owner-code'), _code);
    });

    testWidgets('no answer: said over the action, nothing is lost, the same '
        'button tries again', (tester) async {
      final env = await open(tester);
      env.setup.fail = const ServerAdminException(ServerErrorCode.network);
      await owner(tester);
      expect(find.text(l.serverSetupErrorNetwork), findsOneWidget);
      expect(_typed(tester, 'server-owner-code'), _code);
      await _tap(tester, 'server-owner-submit');
      expect(find.text(l.serverSetupYours('Denys')), findsOneWidget);
      expect(find.text(l.serverSetupErrorNetwork), findsNothing);
    });

    testWidgets('too many tries: beside the code', (tester) async {
      final env = await open(tester);
      env.setup.fail = const ServerAdminException(ServerErrorCode.locked);
      await owner(tester);
      expect(find.text(l.serverSetupErrorLocked), findsOneWidget);
      expect(_focusIn('server-owner-code'), isTrue);
    });

    testWidgets('somebody was faster: the sign-in instead', (tester) async {
      final env = await open(tester);
      env.setup.fail = const ServerAdminException(ServerErrorCode.conflict);
      await owner(tester);
      expect(find.text(l.serverSetupErrorTaken), findsOneWidget);
      expect(
        find.byKey(const ValueKey('server-setup-add-instead')),
        findsOneWidget,
      );
    });

    testWidgets('a folder the server refuses: named, the others are saved '
        'once, «Повторить» saves the rest', (tester) async {
      final env = await open(tester);
      await owner(tester);
      final session = env.setup.session!;
      session.refuse['/media/Music'] = const ServerAdminException(
        ServerErrorCode.forbidden,
      );
      await _tap(tester, 'server-folder-/media');
      await _tap(tester, 'server-folder-pick-/media/Movies');
      await _tap(tester, 'server-folder-pick-/media/Music');
      await _tap(tester, 'server-folders-save');
      expect(find.text(l.serverSetupFoldersFailed('Music')), findsOneWidget);
      expect(find.text(l.serverSetupErrorOutside), findsOneWidget);
      expect(find.text(l.serverSetupAdded), findsNothing);
      // The one that is saved cannot be taken back here.
      expect(
        find.byKey(const ValueKey('server-chosen-remove-/media/Movies')),
        findsNothing,
      );
      expect(find.text(l.commonScreenErrorRetry), findsOneWidget);
      await _tap(tester, 'server-folders-save');
      expect(find.text(l.serverSetupAdded), findsOneWidget);
      expect(session.calls.where((c) => c.startsWith('add ')), [
        'add Movies /media/Movies video',
        'add Music /media/Music video',
        'add Music /media/Music video',
      ]);
      await settle(tester, 8);
    });

    testWidgets('left after the owner: the server is in the list', (
      tester,
    ) async {
      final env = await open(tester);
      await owner(tester);
      Navigator.of(tester.element(find.byType(ServerSetupScreen))).pop();
      await settle(tester);
      expect(env.services.managedSources.single.type, SourceType.kinolune);
    });

    testWidgets('left while the server answers: it is in the list all the '
        'same', (tester) async {
      final env = await open(tester);
      final hold = env.setup.hold = Completer<void>();
      await owner(tester);
      Navigator.of(tester.element(find.byType(ServerSetupScreen))).pop();
      await settle(tester);
      expect(env.services.managedSources, isEmpty);
      hold.complete();
      await settle(tester);
      expect(env.services.managedSources.single.type, SourceType.kinolune);
      expect(env.remote.calls.any((c) => c.startsWith('letFamilyIn')), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the answer was lost: the same button goes on, nobody else '
        'is blamed', (tester) async {
      final env = await open(tester);
      env.setup.fail = const ServerAdminException(ServerErrorCode.answerLost);
      await owner(tester);
      expect(find.text(l.serverSetupErrorNetwork), findsOneWidget);
      await _tap(tester, 'server-owner-submit');
      expect(find.text(l.serverSetupYours('Denys')), findsOneWidget);
      expect(find.text(l.serverSetupErrorTaken), findsNothing);
      expect(env.services.managedSources, hasLength(1));
    });

    testWidgets('an unproven server gets no password after a lost answer', (
      tester,
    ) async {
      final env = await open(tester);
      env.setup.fail = const ServerAdminException(ServerErrorCode.network);
      await owner(tester);
      env.setup.setUp = true;
      await _tap(tester, 'server-owner-submit');
      expect(env.setup.calls.where((c) => c.startsWith('signIn')), isEmpty);
      // The form keeps what was typed.
      await _tap(tester, 'server-setup-add-instead');
      expect(_typed(tester, 'kinolune-user'), 'Denys');
      expect(_typed(tester, 'kinolune-password'), 'a long home password');
    });

    testWidgets('folders saved, but the app is not signed in: not «added»', (
      tester,
    ) async {
      final env = await open(tester);
      env.link.fails = 2;
      await owner(tester);
      await _tap(tester, 'server-folder-/media');
      await _tap(tester, 'server-folder-pick-/media/Movies');
      await _tap(tester, 'server-folders-save');
      expect(find.text(l.serverSetupAdded), findsNothing);
      expect(find.text(l.serverSetupNotConnected), findsOneWidget);
      expect(find.text(l.commonScreenErrorRetry), findsOneWidget);
      await _tap(tester, 'server-folders-save');
      expect(find.text(l.serverSetupAdded), findsOneWidget);
      expect(env.services.managedSources, hasLength(1));
      // The folder went to the server once.
      expect(
        env.setup.session!.calls.where((c) => c.startsWith('add ')),
        hasLength(1),
      );
      await settle(tester, 8);
    });

    testWidgets('who gets in is named, and can be left out', (tester) async {
      final env = await open(tester);
      expect(_key('server-owner-family'), findsOneWidget);
      expect(find.textContaining(env.others), findsWidgets);
      await _tap(tester, 'server-owner-family');
      await owner(tester);
      expect(env.remote.calls.any((c) => c.startsWith('letFamilyIn')), isFalse);
    });

    testWidgets('«Дополнительно» opens the way to the server', (tester) async {
      final env = await open(tester);
      env.remote.current = const RemoteAccessState(
        enabled: true,
        automatic: true,
        relay: RemoteRelay.plus,
        nodeId: 'n',
      );
      await owner(tester);
      await _tap(tester, 'server-more');
      expect(find.byKey(const ValueKey('server-remote')), findsOneWidget);
      expect(find.text(l.serverRemoteRelayAuto), findsOneWidget);
    });

    for (final (what, letIn, text) in [
      (
        'an old server asks for the password',
        false,
        l.serverSetupAddedPassword,
      ),
      (
        'the family is let in',
        true,
        l.serverSetupAddedDevices(_others(FakeDeviceSync.demo())),
      ),
    ]) {
      testWidgets('the other devices: $what', (tester) async {
        final env = await open(tester);
        env.remote.letIn = letIn;
        await owner(tester);
        await _tap(tester, 'server-folder-/media');
        await _tap(tester, 'server-folder-pick-/media/Movies');
        await _tap(tester, 'server-folders-save');
        expect(find.text(text), findsOneWidget);
        await settle(tester, 8);
      });
    }

    testWidgets('the other devices: none are connected', (tester) async {
      await open(
        tester,
        sync: FakeDeviceSync(id: 'me', name: 'Phone'),
      );
      await owner(tester);
      await _tap(tester, 'server-folder-/media');
      await _tap(tester, 'server-folder-pick-/media/Movies');
      await _tap(tester, 'server-folders-save');
      expect(find.text(l.serverSetupAddedAlone), findsOneWidget);
      await settle(tester, 8);
    });

    testWidgets('the remote alone goes from the code to the library', (
      tester,
    ) async {
      final env = await _services(onboarded: true);
      setSurface(tester, const Size(960, 540), dpr: 2);
      await tester.pumpWidget(testApp(env.services, formFactor: FormFactor.tv));
      await settle(tester);
      await _tap(tester, 'home-server-banner');
      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await settle(tester, 6);
      }

      /// Down until the focus is in [key].
      Future<void> down(String key) async {
        for (var i = 0; i < 12 && !_focusIn(key); i++) {
          await press(LogicalKeyboardKey.arrowDown);
        }
        expect(_focusIn(key), isTrue, reason: key);
      }

      await tester.enterText(
        find.byKey(const ValueKey('server-owner-code')),
        _code,
      );
      await down('server-owner-name');
      await tester.enterText(
        find.byKey(const ValueKey('server-owner-name')),
        'Denys',
      );
      await down('server-owner-password');
      await tester.enterText(
        find.byKey(const ValueKey('server-owner-password')),
        'a long home password',
      );
      await down('server-owner-submit');
      await press(LogicalKeyboardKey.select);
      expect(_focusIn('server-folder-/media'), isTrue);

      // Into the folder: the remote stays among the folders.
      await press(LogicalKeyboardKey.select);
      bool among() =>
          FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<ServerFolderPicker>() !=
          null;
      expect(among(), isTrue, reason: 'opened a folder');
      await down('server-folder-/media/Movies');
      // One deeper with the arrows, and back.
      await press(LogicalKeyboardKey.select);
      expect(find.text('/media/Movies'), findsOneWidget);
      expect(among(), isTrue, reason: 'opened a folder inside');
      if (_focusIn('server-folder-add')) {
        await press(LogicalKeyboardKey.arrowUp);
      }
      if (_focusIn('server-folder-roots')) {
        await press(LogicalKeyboardKey.arrowLeft);
      }
      expect(_focusIn('server-folder-up'), isTrue);
      await press(LogicalKeyboardKey.select);
      expect(among(), isTrue, reason: 'one folder up');
      await down('server-folder-/media/Movies');
      await press(LogicalKeyboardKey.arrowRight);
      expect(_focusIn('server-folder-pick-/media/Movies'), isTrue);
      await press(LogicalKeyboardKey.select);
      expect(
        find.byKey(const ValueKey('server-chosen-/media/Movies')),
        findsOneWidget,
      );
      expect(among(), isTrue, reason: 'picked a folder');

      await down('server-folders-save');
      await press(LogicalKeyboardKey.select);
      expect(_focusIn('server-setup-open-library'), isTrue);
      await settle(tester, 8);
      await press(LogicalKeyboardKey.select);
      expect(find.byType(ServerSetupScreen), findsNothing);
      // «Open the library» opens it, whatever section the setup began in.
      expect(
        tester.state<AppShellState>(find.byType(AppShell)).section,
        Section.movies,
      );
    });

    testWidgets('a TV shows the password on request', (tester) async {
      final env = await _services(onboarded: true);
      setSurface(tester, const Size(960, 540), dpr: 2);
      await tester.pumpWidget(testApp(env.services, formFactor: FormFactor.tv));
      await settle(tester);
      await _tap(tester, 'home-server-banner');
      bool hidden() => tester
          .widget<TextField>(
            find.byKey(const ValueKey('server-owner-password')),
          )
          .obscureText;
      expect(hidden(), isTrue);
      await _tap(tester, 'server-owner-password-show');
      expect(hidden(), isFalse);
    });
  });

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
      // Over in no time, but the press is seen.
      await tester.pump(const Duration(seconds: 2));
      expect(find.text(l.serverManageStatusScanning), findsNothing);
      await tester.tap(find.byKey(const ValueKey('server-manage-rescan-all')));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text(l.serverManageStatusScanning), findsOneWidget);
      // Not «No files yet» about a server that has some.
      expect(find.text(l.serverSetupScanFiles(0)), findsNothing);
      await tester.pump(const Duration(seconds: 2));
      await settle(tester);
      expect(find.text(l.serverManageStatusScanning), findsNothing);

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
      ('disk quota', en.serverManageFolderUnread),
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
    testWidgets('the page of the setup keeps «Continue» in sight: '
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
        find.byKey(const ValueKey('server-owner-submit')),
      );
      expect(next.bottom, lessThanOrEqualTo(size.height - keyboard));
      expect(next.top, greaterThan(0));
      // The field that has the focus is over it.
      final name = tester.getRect(
        find.byKey(const ValueKey('server-owner-code')),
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
      // BUG-416: it cannot be switched: it says so and stays as it was.
      background.broken = true;
      await _tap(tester, 'settings-server-notice');
      expect(find.text(l.detailActionFailed), findsOneWidget);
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
  bool broken = false;

  @override
  bool get supported => true;

  @override
  Future<void> apply({required bool on}) async {
    if (broken) throw StateError('no autostart');
    applied.add(on);
  }
}

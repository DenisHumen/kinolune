// SPDX-License-Identifier: MPL-2.0
//
// Devices, the own server, the phone remote, personal media, notices and
// windows in glass and light (DSN-054), on a phone, a tablet, a computer
// and a TV, in Russian; a few in Ukrainian and with large text. The images
// go to $KINOLUNE_SCREENSHOTS_DIR when it is set, without it only the walk
// through the pages is checked:
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots flutter test --enable-impeller \
//     test/glass_devices_screenshots_test.dart

import 'dart:async';
import 'dart:convert' show jsonEncode;
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/flavor.dart';
import 'package:kinolune/cast/cast_controller.dart';
import 'package:kinolune/cast/cast_platform.dart';
import 'package:kinolune/cast/cast_plan.dart';
import 'package:kinolune/cast/cast_ui.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_network.dart';
import 'package:kinolune/fakes/fake_personal_media.dart';
import 'package:kinolune/fakes/fake_server_family.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/features/updates/app_version.dart';
import 'package:kinolune/features/updates/update_controller.dart';
import 'package:kinolune/features/updates/update_platform.dart';
import 'package:kinolune/features/updates/releases.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/network/network_controller.dart';
import 'package:kinolune/network/network_panel.dart';
import 'package:kinolune/notices/in_app_notices.dart';
import 'package:kinolune/os_update/os_update_controller.dart';
import 'package:kinolune/os_update/os_update_ui.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/platform/system_transparency.dart'
    show ReduceTransparencyMode;
import 'package:kinolune/remote/remote_controller.dart';
import 'package:kinolune/remote/remote_protocol.dart';
import 'package:kinolune/remote/remote_ui.dart';
import 'package:kinolune/screens/away_offer.dart';
import 'package:kinolune/screens/devices_screen.dart';
import 'package:kinolune/screens/new_device_screen.dart';
import 'package:kinolune/screens/own_videos.dart';
import 'package:kinolune/screens/server_family_screen.dart';
import 'package:kinolune/screens/server_manage_screen.dart';
import 'package:kinolune/screens/server_setup_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/image_cache_control.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/away_access.dart';
import 'package:kinolune/sources/discovery.dart';
import 'package:kinolune/sources/remote_access.dart';
import 'package:kinolune/sources/server_admin.dart';
import 'package:kinolune/sources/server_family.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/sync/handoff_ui.dart';
import 'package:kinolune/twitch/twitch_archive.dart' show TwitchRecordRule;
import 'package:kinolune/widgets/artwork_image.dart' show kAssetArtScheme;
import 'package:kinolune/widgets/form_window.dart' show showKForm;
import 'package:kinolune/widgets/long_press_menu.dart';
import 'package:kinolune/widgets/popup_route_watch.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show
        PaAmbientLight,
        PaAmbientMode,
        PaLiquidGlass,
        PaPerformanceProfile,
        PaRoomField,
        PaRoomShader,
        PaSpectral;
import 'package:pa_player/testing.dart';

import 'os_update_local_test.dart' as os show FakeOsAgent;
import 'server_setup_test.dart'
    as srv
    show FakeLink, FakeSession, FakeSetupLink;
import 'support/release_notes_fixture.dart';
import 'support/test_app.dart';

typedef _Target = (String, FormFactor, Size, double);

const _phone = ('phone', FormFactor.phone, Size(390, 844), 2.0);
const _desktop = ('desktop', FormFactor.desktop, Size(1440, 900), 1.0);
const _tablet = ('tablet', FormFactor.phone, Size(834, 1112), 1.5);
const _tv = ('tv', FormFactor.tv, Size(960, 540), 2.0);
const _all = <_Target>[_phone, _desktop, _tablet, _tv];

const _films = '${kAssetArtScheme}assets/demo-films/';

Finder _key(String k) => find.byKey(ValueKey(k));

/// The film of a TV in the next room.
const _playing = RemoteState(
  profile: 'default',
  title: 'Tears of Steel',
  subtitle: '2012 · 12 мин',
  posterUrl: '${_films}tears-of-steel-poster.jpg',
  positionMs: 198000,
  durationMs: 734000,
  playing: true,
);

class _Remote extends ChangeNotifier implements RemoteController {
  _Remote(this._list);

  final List<RemotePlayer> _list;

  @override
  DateTime get now => demoNow;
  @override
  List<RemotePlayer> get players => _list;
  @override
  List<RemotePlayer> get shown => _list;
  @override
  RemotePlayer? operator [](String id) =>
      _list.where((p) => p.deviceId == id).firstOrNull;
  @override
  Future<bool> send(String deviceId, RemoteCommand command) async => true;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

_Remote _remote({RemoteState state = _playing, bool two = false}) => _Remote([
  RemotePlayer(
    deviceId: 'tv',
    deviceName: 'Телевизор в гостиной',
    state: state,
    at: demoNow,
  ),
  if (two)
    RemotePlayer(
      deviceId: 'pc',
      deviceName: 'Компьютер',
      state: state,
      at: demoNow,
    ),
]);

const _castTv = CastDevice(
  id: 'cc1',
  name: 'Гостиная',
  tech: CastTech.googleCast,
);

class _Cast extends ChangeNotifier implements CastController {
  @override
  List<CastDevice> get devices => const [
    _castTv,
    CastDevice(id: 'cc2', name: 'Спальня', tech: CastTech.googleCast),
    CastDevice(id: 'ap', name: '', tech: CastTech.airPlay),
  ];
  @override
  CastDevice? get connecting => null;
  @override
  bool get offered => true;
  @override
  CastSession? session;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Casting implements CastSession {
  @override
  CastDevice get device => _castTv;
  @override
  CastRequest get request => CastRequest(
    itemId: 'film',
    title: 'Cosmos Laundromat',
    playbackUri: 'file:///film.mkv',
    fileName: 'film.mkv',
    onProgress: (_, _) {},
    durationMs: 730000,
    artworkUrl: '${_films}cosmos-laundromat-backdrop.jpg',
  );
  @override
  Duration get position => const Duration(minutes: 4);
  @override
  Duration get duration => const Duration(minutes: 12, seconds: 10);
  @override
  bool get playing => true;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// A server with everything: folders, recordings, its system, the way in.
class _Session extends srv.FakeSession {
  /// UI-086: a home server of Kinolune OS, one disk almost full.
  @override
  Future<ServerMachine?> machine() async => const ServerMachine(
    name: 'kinolune-home',
    version: '0.1.0-alpha.5',
    kind: ServerMachineKind.kinoluneOs,
    system: 'Kinolune OS 0.1.0-alpha.1',
    memoryTotal: 16000000000,
    memoryAvailable: 9400000000,
    watching: 2,
    disks: [
      ServerDisk(
        path: '/var/srv/media/films',
        total: 8000000000000,
        available: 210000000000,
      ),
      ServerDisk(path: '/', total: 500000000000, available: 312000000000),
    ],
  );

  _Session(super.user) {
    libs.addAll(const [
      ServerLibrary(
        id: 1,
        name: 'Movies',
        path: '/media/Movies',
        content: 'video',
        files: 412,
        lastScanMs: 1,
      ),
      ServerLibrary(
        id: 2,
        name: 'Music',
        path: '/media/Music',
        content: 'music',
        files: 3180,
        lastScanMs: 1,
      ),
      ServerLibrary(
        id: 3,
        name: 'Семейный архив',
        path: '/media/Архив',
        content: 'personal',
        files: 96,
        lastScanMs: 1,
        lastError: 'permission denied',
      ),
    ]);
  }

  @override
  Future<ServerOsUpdate?> osUpdate() async => ServerOsUpdate(
    state: ServerOsState.downloaded,
    version: '45.1',
    availableVersion: '45.2',
    previousVersion: '45.0',
    lastCheck: DateTime(2026, 12, 1, 3),
    auto: 'download',
    window: '03:00-05:00',
  );

  @override
  Future<ServerTwitch?> twitch() async => const ServerTwitch(
    signedIn: true,
    login: 'moonlight',
    recordingAllowed: true,
  );

  @override
  Future<List<ServerTwitchRule>> twitchRules() async => const [
    ServerTwitchRule(
      rule: TwitchRecordRule(userId: '1', quality: 'best', keepDays: 14),
      login: 'night_painter',
      displayName: 'night_painter',
    ),
  ];
}

/// A server whose scan goes as far as the picture needs.
class _Scanning extends srv.FakeSession {
  _Scanning(super.user);

  @override
  Future<ServerStatus> status() async =>
      ServerStatus(libraries: [...libs], scanRunning: _running);

  bool _running = true;

  @override
  Future<ServerLibrary> addLibrary({
    required String name,
    required String path,
    required ServerFolderKind kind,
  }) async {
    final lib = ServerLibrary(
      id: libs.length + 1,
      name: name,
      path: path,
      content: kind.content,
    );
    libs.add(lib);
    return lib;
  }

  void _done(int id, int files, {String? error}) {
    final was = libs[id - 1];
    libs[id - 1] = ServerLibrary(
      id: id,
      name: was.name,
      path: was.path,
      content: was.content,
      files: files,
      lastScanMs: 1,
      lastError: error,
    );
  }

  /// The first folder is on its way, the second one waits.
  void first() => send(
    const ServerEvent(
      ServerEventKind.scan,
      libraryId: 1,
      step: 'probing',
      filesFound: 214,
      progress: .62,
    ),
  );

  /// The first is read, the second is on its way.
  void second() {
    _done(1, 412);
    send(const ServerEvent(ServerEventKind.updated, libraryId: 1));
    send(
      const ServerEvent(
        ServerEventKind.scan,
        libraryId: 2,
        step: 'probing',
        filesFound: 96,
        progress: .2,
      ),
    );
  }

  void end({String? error}) {
    _running = false;
    _done(2, error == null ? 3180 : 96, error: error);
    send(const ServerEvent(ServerEventKind.updated, libraryId: 2));
  }
}

class _ScanLink extends srv.FakeSetupLink {
  @override
  Future<ServerSession> setup({
    required String address,
    String? fingerprint,
    required String name,
    required String password,
    String? setupCode,
  }) async {
    await super.setup(
      address: address,
      fingerprint: fingerprint,
      name: name,
      password: password,
      setupCode: setupCode,
    );
    return session = _Scanning(name);
  }
}

class _Way extends RemoteAccessLink {
  _Way(this.at);

  final RemoteAccessState at;

  @override
  Future<RemoteAccessState> state(String sourceId) async => at;
  @override
  Future<RemoteAccessState> check(String sourceId) async => at;
  @override
  Future<RemoteAccessState> save(String id, RemoteAccessSettings s) async => at;
}

const _server = DiscoveredServer(
  name: 'Гостиная',
  host: '192.168.1.50',
  port: 8487,
  id: 'srv-1',
  fingerprint:
      'sha256:00aa000000000000000000000000000000000000000000000000000000000001',
  needsSetup: true,
);

Future<AppServices> _serverServices({
  List<(String, String)> servers = const [],
  ServerSetupLink? setup,
  ServerFamily? family,
  RemoteAccessLink? way,
  List<DiscoveredServer> found = const [],
}) async {
  final lib = FakeLibrary.demo(scanStepDelay: Duration.zero, openFilms: true);
  final manager = FakeSourceManager(lib);
  for (final (name, address) in servers) {
    await manager.create(
      SourceDraft(
        type: SourceType.kinolune,
        name: name,
        address: address,
        username: 'Alex',
      ),
    );
  }
  final prefs = MemoryPreferences();
  await prefs.write(Preferences.onboardingDone, 'true');
  final s = AppServices(
    library: lib,
    secureStore: MemorySecureStore(),
    preferences: prefs,
    playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    sourceManager: manager,
    discovery: StaticSourceDiscovery(const [], servers: found),
    sync: FakeDeviceSync.demo(),
    clock: () => demoNow,
    imageCache: demoImageCache(),
    kinolune: srv.FakeLink(manager),
    serverSetup: setup ?? srv.FakeSetupLink(),
    serverFamily: family,
    remoteAccess: way,
  );
  await s.init();
  return s;
}

Future<AppServices> _demo({
  DeviceSync? sync,
  FakePersonalMedia? personal,
  NetworkController? network,
  OsUpdateController? osUpdates,
  UpdateController? updates,
}) => demoServices(
  library: FakeLibrary.demo(scanStepDelay: Duration.zero, openFilms: true),
  sync: sync,
  personal: personal,
  network: network,
  osUpdates: osUpdates,
  updates: updates,
);

/// A still drawn in code: sky, sun, hills.
Future<Uint8List> _still(int seed) async {
  const w = 480.0, h = 300.0;
  final rec = ui.PictureRecorder();
  final c = Canvas(rec);
  final hue = (seed * 53 + 190) % 360.0;
  c
    ..drawRect(
      const Rect.fromLTWH(0, 0, w, h),
      Paint()
        ..shader = ui.Gradient.linear(Offset.zero, const Offset(0, h), [
          HSLColor.fromAHSL(1, hue, .45, .42).toColor(),
          HSLColor.fromAHSL(1, (hue + 30) % 360, .5, .7).toColor(),
        ]),
    )
    ..drawCircle(
      Offset(90.0 + seed * 57 % 300, 84),
      26,
      Paint()..color = const Color(0xFFFFF1C4),
    );
  for (var layer = 0; layer < 3; layer++) {
    final y = h * (.55 + layer * .13);
    final path = Path()..moveTo(0, y);
    for (var x = 0.0; x <= w; x += 40) {
      path.lineTo(
        x,
        y + ((x / 40 + seed + layer * 3) % 5 - 2) * (8 - layer * 2),
      );
    }
    path
      ..lineTo(w, h)
      ..lineTo(0, h)
      ..close();
    c.drawPath(
      path,
      Paint()
        ..color = HSLColor.fromAHSL(
          1,
          (hue + 120 + layer * 12) % 360,
          .3,
          .32 - layer * .09,
        ).toColor(),
    );
  }
  final image = await rec.endRecording().toImage(w.toInt(), h.toInt());
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

Future<FakePersonalMedia> _personal(WidgetTester t) async {
  final p = FakePersonalMedia.demo();
  for (var i = 1; i <= 9; i++) {
    p.frames[i] = (await t.runAsync(() => _still(i)))!;
  }
  return p;
}

Future<void> _frame(WidgetTester t, String name) async {
  final dir = Platform.environment['KINOLUNE_SCREENSHOTS_DIR'] ?? '';
  expect(t.takeException(), isNull, reason: name);
  if (dir.isEmpty) return;
  // The clock of a test runs fast: the screen is not left alone (TV-003).
  if (name.endsWith('tv')) await t.sendKeyEvent(LogicalKeyboardKey.f12);
  await settle(t, 3);
  await precacheScreen(t);
  for (var i = 0; i < 4; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 90)),
    );
    await settle(t, 2);
  }
  final boundary =
      screenshotKey.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
  final bytes = await t.runAsync(() async {
    final ui.Image image = await boundary.toImage(
      pixelRatio: t.view.devicePixelRatio,
    );
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  });
  File('$dir/$name.png')
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(bytes!);
}

BuildContext _ctx(WidgetTester t) => t.element(find.byType(Scaffold).last);

/// [page] in the navigator of the section: the bar stays.
Future<void> _push(WidgetTester t, Widget page) async {
  unawaited(
    t
        .state<NavigatorState>(find.byType(Navigator).last)
        .push(MaterialPageRoute<void>(builder: (_) => page)),
  );
  await settle(t, 12);
}

Future<void> _tap(WidgetTester t, String key) async {
  final f = _key(key);
  await t.ensureVisible(f.first);
  await settle(t, 3);
  await t.tap(f.first);
  await settle(t, 8);
}

Future<void> _scroll(WidgetTester t, double by) async {
  final p = t
      .stateList<ScrollableState>(find.byType(Scrollable).hitTestable())
      .map((s) => s.position)
      .where((p) => p.axis == Axis.vertical && p.maxScrollExtent > 0)
      .toList();
  if (p.isEmpty) return;
  p.last.jumpTo((p.last.pixels + by).clamp(0, p.last.maxScrollExtent));
  await settle(t, 6);
}

void main() {
  setUpAll(() async {
    await loadAppFonts();
    await PaLiquidGlass.preload();
    await PaSpectral.preload();
    await PaRoomShader.preload();
    PaRoomField.synchronous = true;
  });
  setUp(() {
    PaAmbientLight.forceMode = PaAmbientMode.still;
    resetImageCache();
    // A scene that ends with a window open leaves it counted.
    PopupRouteWatch.reset();
  });
  tearDown(() => PaAmbientLight.forceMode = PaAmbientMode.off);

  void scene(
    String name,
    Future<AppServices> Function(WidgetTester t) services,
    Future<void> Function(WidgetTester t, AppServices s, String device) walk, {
    List<_Target> targets = _all,
    String locale = 'ru',
    double text = 1,
    Section section = Section.home,
    bool quiet = false,
    bool still = false,
    bool opaque = false,
    bool skip = false,
  }) {
    for (final (device, factor, size, dpr) in targets) {
      testWidgets('$name $device', (t) async {
        debugDisableShadows = false;
        try {
          setSurface(t, size, dpr: dpr);
          if (text != 1) {
            t.platformDispatcher.textScaleFactorTestValue = text;
            addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
          }
          if (still) {
            t.platformDispatcher.accessibilityFeaturesTestValue =
                const FakeAccessibilityFeatures(
                  disableAnimations: true,
                  reduceMotion: true,
                );
            addTearDown(
              t.platformDispatcher.clearAccessibilityFeaturesTestValue,
            );
          }
          final s = await services(t);
          if (opaque) {
            s.reduceTransparencyMode.value = ReduceTransparencyMode.on;
          }
          s.locale.value = Locale(locale);
          await t.pumpWidget(
            testApp(
              s,
              formFactor: factor,
              section: section,
              performance: quiet
                  ? PaPerformanceProfile.reduced
                  : PaPerformanceProfile.full,
            ),
          );
          await settle(t, 10);
          await walk(t, s, device);
          await t.pumpWidget(const SizedBox());
          await settle(t, 4);
        } finally {
          debugDisableShadows = true;
        }
      }, skip: skip);
    }
  }

  // ------------------------------------------------------------- remote
  Future<void> openIt(WidgetTester t, _Remote r) async {
    unawaited(openRemote(_ctx(t), r, 'tv'));
    await settle(t, 14);
  }

  scene(
    'remote',
    (_) => _demo(),
    (t, s, d) async {
      await openIt(t, _remote(two: true));
      await _frame(t, 'remote-$d');
      final g = await t.startGesture(t.getCenter(_key('remote-right')));
      await t.pump(const Duration(milliseconds: 130));
      await t.pump(const Duration(milliseconds: 60));
      await _still2(t, 'remote-press-$d');
      await g.up();
      await settle(t, 6);
      if (d == 'phone') {
        await _tap(t, 'remote-devices');
        await _frame(t, 'remote-choose-$d');
      }
    },
    targets: const [
      _phone,
      _tablet,
      ('phone-wide', FormFactor.phone, Size(844, 390), 2.0),
      ('phone-small', FormFactor.phone, Size(320, 568), 2.0),
    ],
  );
  scene('remote without picture', (_) => _demo(), (t, s, d) async {
    await openIt(
      t,
      _remote(
        state: const RemoteState(
          profile: 'default',
          title: 'Семейный вечер на берегу Чёрного моря',
          subtitle: 'С1 · Э2  Длинное название серии о большом путешествии',
          positionMs: 600000,
          durationMs: 6000000,
          playing: true,
        ),
      ),
    );
    await _frame(t, 'remote-no-picture-$d');
  }, targets: const [_phone]);
  scene('remote no pad', (_) => _demo(), (t, s, d) async {
    await openIt(
      t,
      _remote(
        state: const RemoteState(
          profile: 'default',
          title: 'Sintel',
          subtitle: '2010',
          posterUrl: '${_films}sintel-poster.jpg',
          positionMs: 400000,
          durationMs: 888000,
          playing: false,
          pad: false,
        ),
      ),
    );
    await _frame(t, 'remote-no-pad-$d');
  }, targets: const [_phone]);
  scene(
    'remote large text',
    (_) => _demo(),
    (t, s, d) async {
      await openIt(t, _remote(two: true));
      await _frame(t, 'remote-large-$d');
    },
    targets: const [_phone],
    text: 2,
    locale: 'uk',
  );
  scene(
    'strip',
    (_) async {
      final lan = FakeSyncLan();
      final tv = FakeDeviceSync(
        id: 'ktv',
        name: 'Телевизор в гостиной',
        kind: SyncDeviceKind.tv,
        lan: lan,
      );
      final phone = FakeDeviceSync(
        id: 'kphone',
        name: 'Телефон',
        kind: SyncDeviceKind.phone,
        lan: lan,
      );
      await phone.join((await tv.invite()).code);
      _stripTv = tv;
      final s = await _demo(sync: phone);
      await s.startSync();
      return s;
    },
    (t, s, d) async {
      await _stripTv!.sendRemote(
        RemoteFrameKind.state,
        const RemoteState(
          profile: 'default',
          title: 'Tears of Steel',
          positionMs: 240000,
          durationMs: 734000,
          playing: true,
        ).encode(),
      );
      await settle(t, 6);
      await _frame(t, 'strip-$d');
      // Silence: the strip goes, and its timer with it.
      await t.pump(const Duration(seconds: 16));
    },
    targets: const [_phone],
  );

  // --------------------------------------------------------------- cast
  _Cast casting() => _Cast()..session = _Casting();
  scene('cast', (_) => _demo(), (t, s, d) async {
    unawaited(pickCastDevice(_ctx(t), casting()));
    await settle(t, 10);
    await _frame(t, 'cast-pick-$d');
    Navigator.of(_ctx(t), rootNavigator: true).pop();
    await settle(t, 8);
    unawaited(
      showCastUnsupported(
        _ctx(t),
        _castTv,
        const CastUnsupported(CastProblem.videoCodec, detail: 'HEVC 10 bit'),
      ),
    );
    await settle(t, 10);
    await _frame(t, 'cast-cannot-$d');
    if (d != 'phone') return;
    Navigator.of(_ctx(t), rootNavigator: true).pop();
    await settle(t, 8);
    unawaited(showCastControls(_ctx(t), casting()));
    await settle(t, 10);
    await _frame(t, 'cast-controls-$d');
  });

  // ------------------------------------------------------------ devices
  scene('devices', (_) => _demo(), (t, s, d) async {
    await _push(t, const DevicesScreen());
    await _frame(t, 'devices-$d');
    if (d == 'tv') {
      await _focus(t, 'devices-device-kdemo-tv');
      await _frame(t, 'devices-focus-$d');
    }
    await _scroll(t, 900);
    await _frame(t, 'devices-end-$d');
    await _scroll(t, -2000);
    await _tap(t, 'devices-device-kdemo-tv');
    await _frame(t, 'devices-menu-$d');
    await _tap(t, 'devices-unpair-kdemo-tv');
    await _frame(t, 'devices-unlink-$d');
    await _tap(t, 'long-press-menu-confirm-cancel');
    await _tap(t, 'devices-add');
    await _frame(t, 'device-add-$d');
    await _tap(t, 'devices-show-code');
    if (_key('devices-code-do').evaluate().isNotEmpty) {
      await _frame(t, 'device-code-ask-$d');
      await _tap(t, 'devices-code-do');
    }
    await _frame(t, 'device-code-$d');
    await _tap(t, 'form-back');
    await _tap(t, 'devices-enter-code');
    await _frame(t, 'device-enter-$d');
    await t.enterText(_key('devices-code'), '000 000');
    await _tap(t, 'devices-connect');
    await _frame(t, 'device-enter-wrong-$d');
  });
  scene(
    'devices none',
    (_) => _demo(
      sync: FakeDeviceSync(
        id: 'me',
        name: 'Телефон',
        kind: SyncDeviceKind.phone,
      ),
    ),
    (t, s, d) async {
      await _push(t, const DevicesScreen());
      await _frame(t, 'devices-none-$d');
    },
  );
  scene(
    'devices linked',
    (_) async {
      final lan = FakeSyncLan();
      final other = FakeDeviceSync(
        id: 'tv',
        name: 'Телевизор',
        kind: SyncDeviceKind.tv,
        lan: lan,
      );
      final me = FakeDeviceSync(
        id: 'me',
        name: 'Телефон',
        kind: SyncDeviceKind.phone,
        lan: lan,
      );
      _linkCode = (await other.invite()).code;
      return _demo(sync: me);
    },
    (t, s, d) async {
      await _push(t, const DevicesScreen());
      await _tap(t, 'devices-add');
      await _tap(t, 'devices-enter-code');
      await t.enterText(_key('devices-code'), _linkCode);
      await _tap(t, 'devices-connect');
      await _frame(t, 'device-linked-$d');
    },
  );
  scene('new device', (_) => _demo(), (t, s, d) async {
    await _push(t, const SendSetupScreen());
    await _frame(t, 'new-device-code-$d');
    await t.enterText(_key('send-setup-field'), '123456');
    await _tap(t, 'send-setup-next');
    await _frame(t, 'new-device-confirm-$d');
  });
  scene(
    'family',
    (_) async {
      final lan = FakeSyncLan();
      _askTv = FakeDeviceSync(
        id: 'tv',
        name: 'Телевизор в гостиной',
        kind: SyncDeviceKind.tv,
        lan: lan,
      );
      _askPhone = FakeDeviceSync(
        id: 'phone',
        name: 'Телефон',
        kind: SyncDeviceKind.phone,
        lan: lan,
      );
      return _demo(sync: _askPhone);
    },
    (t, s, d) async {
      await _askTv!.joinAsk(_askPhone!.offeredFamilyId);
      await settle(t, 10);
      await _frame(t, 'family-request-$d');
    },
  );
  scene(
    'large text',
    (_) => _demo(),
    (t, s, d) async {
      await _push(t, const DevicesScreen());
      await _frame(t, 'devices-large-$d');
      await _tap(t, 'devices-add');
      await _frame(t, 'device-add-large-$d');
    },
    targets: const [_phone],
    text: 2,
    locale: 'uk',
  );

  // ------------------------------------------------------------- server
  scene('server setup', (_) => _serverServices(setup: _ScanLink()), (
    t,
    s,
    d,
  ) async {
    final setup = s.serverSetup! as _ScanLink;
    unawaited(openServerSetup(_ctx(t), _server));
    await settle(t, 12);
    await _frame(t, 'server-owner-$d');
    await t.enterText(_key('server-owner-name'), 'Alex');
    await t.enterText(_key('server-owner-password'), 'a long home password');
    await settle(t, 3);
    await t.enterText(_key('server-owner-code'), 'WRONG');
    await _tap(t, 'server-owner-submit');
    await _frame(t, 'server-code-wrong-$d');
    await t.enterText(_key('server-owner-code'), 'K7QM-2XPA-9RTD-4HWE');
    await _tap(t, 'server-owner-submit');
    await _tap(t, 'server-folder-/media');
    await _tap(t, 'server-folder-pick-/media/Movies');
    await _tap(t, 'server-folder-pick-/media/Music');
    await _frame(t, 'server-folders-$d');
    await _tap(t, 'server-folders-save');
    final scan = setup.session! as _Scanning;
    await settle(t, 4);
    scan.first();
    await settle(t, 3);
    await _frame(t, 'server-scan-$d');
    scan.second();
    await settle(t, 3);
    await _frame(t, 'server-scan2-$d');
    scan.end(error: d == 'phone' ? 'permission denied (os error 13)' : null);
    await settle(t, 6);
    await _frame(t, d == 'phone' ? 'server-ready-error-$d' : 'server-ready-$d');
  });
  scene('server ready', (_) => _serverServices(setup: _ScanLink()), (
    t,
    s,
    d,
  ) async {
    await _toFolders(t);
    await _tap(t, 'server-folder-pick-/media/Movies');
    await _tap(t, 'server-folder-pick-/media/Music');
    await _tap(t, 'server-folders-save');
    final scan = (s.serverSetup! as _ScanLink).session! as _Scanning;
    await settle(t, 4);
    scan
      ..first()
      ..second()
      ..end(error: d == 'phone' ? null : 'No such file (os error 2)');
    await settle(t, 6);
    await _frame(t, d == 'phone' ? 'server-ready-$d' : 'server-ready-error-$d');
  }, targets: const [_phone, _desktop, _tv]);
  scene(
    'server owner keyboard',
    (_) => _serverServices(),
    (t, s, d) async {
      t.view.viewInsets = FakeViewPadding(
        bottom: (d == 'phone' ? 336 : 260) * t.view.devicePixelRatio,
      );
      addTearDown(t.view.resetViewInsets);
      unawaited(openServerSetup(_ctx(t), _server));
      await settle(t, 12);
      await _frame(t, 'server-owner-keyboard-$d');
      await t.enterText(_key('server-owner-name'), 'Alex');
      await t.enterText(_key('server-owner-code'), 'K7QM-2XPA-9RTD-4HWE');
      await t.enterText(_key('server-owner-password'), 'short');
      await _tap(t, 'server-owner-submit');
      await _frame(t, 'server-owner-wrong-$d');
    },
    targets: const [
      _phone,
      ('phone-small', FormFactor.phone, Size(360, 640), 2.0),
    ],
  );
  scene(
    'server owner small',
    (_) => _serverServices(),
    (t, s, d) async {
      unawaited(openServerSetup(_ctx(t), _server));
      await settle(t, 12);
      await _frame(t, 'server-owner-$d');
    },
    targets: const [
      ('phone-small', FormFactor.phone, Size(360, 640), 2.0),
      ('tablet-wide', FormFactor.phone, Size(1112, 834), 1.5),
    ],
  );
  scene(
    'server owner large',
    (_) => _serverServices(),
    (t, s, d) async {
      unawaited(openServerSetup(_ctx(t), _server));
      await settle(t, 12);
      await _frame(t, 'server-owner-large-$d');
    },
    targets: const [_phone],
    text: 2,
    locale: 'uk',
  );
  // SRV-029: away from home, every state of the window.
  scene('away from home', (_) => _serverServices(), (t, s, d) async {
    for (final o in AwayOffer.values) {
      if (o == AwayOffer.buy || o == AwayOffer.none) continue;
      unawaited(
        showKForm<bool>(
          context: _ctx(t),
          maxWidth: 480,
          builder: (_) => AwayOfferWindow(offer: o),
        ),
      );
      await settle(t, 8);
      await _frame(t, 'away-${o.name}-$d');
      Navigator.of(t.element(find.byType(AwayOfferWindow))).pop();
      await settle(t, 6);
    }
  });
  scene('server away', (_) => _serverServices(setup: _Away()), (t, s, d) async {
    unawaited(openServerSetup(_ctx(t), _server));
    await settle(t, 12);
    await _frame(t, 'server-away-$d');
  });
  const home = [('Гостиная', 'https://192.168.1.50:8487')];
  scene(
    'server page',
    (_) => _serverServices(
      servers: home,
      way: _Way(
        const RemoteAccessState(
          enabled: true,
          automatic: true,
          relay: RemoteRelay.plus,
          route: RemoteRoute.lan,
        ),
      ),
    ),
    (t, s, d) async {
      s.serverSessions.keep(_Session('Alex'));
      await _push(t, ServerManageScreen(source: _own(s).first, more: true));
      await _frame(t, 'server-page-$d');
      for (var i = 2; i < 5; i++) {
        await _scroll(t, d == 'tv' ? 400 : 640);
        await _frame(t, 'server-page$i-$d');
      }
    },
  );
  scene('server away page', (_) => _serverServices(servers: home), (
    t,
    s,
    d,
  ) async {
    s.serverSessions.keep(_Session('Alex')..away = true);
    await _push(t, ServerManageScreen(source: _own(s).first));
    await _frame(t, 'server-page-away-$d');
  }, targets: const [_phone, _desktop]);
  scene('server sign in', (_) => _serverServices(servers: home), (
    t,
    s,
    d,
  ) async {
    await _push(t, ServerManageScreen(source: _own(s).first));
    await _frame(t, 'server-sign-in-$d');
  });
  scene(
    'servers',
    (_) async {
      final added = DateTime(2026, 11, 30);
      FakeFamilyServer one(int i, String id, String name, String ip) =>
          FakeFamilyServer(
            sourceId: 'src-$i',
            serverId: id,
            name: name,
            address: 'https://$ip:8487',
            titles: [
              FakeFamilyTitle(
                'Sintel',
                year: 2010,
                path: 's.mkv',
                addedAt: added,
              ),
            ],
          );
      final family = ServerFamily(
        FakeServerFamilyLink([
          one(1, 'srv-nas', 'Гостиная', '192.168.1.50'),
          one(2, 'srv-pc', 'Дача', '192.168.1.60'),
        ]),
      );
      final s = await _serverServices(
        servers: const [
          ('Гостиная', 'https://192.168.1.50:8487'),
          ('Дача', 'https://192.168.1.60:8487'),
        ],
        family: family,
      );
      return s;
    },
    (t, s, d) async {
      await _push(t, const ServerFamilyScreen());
      await _frame(t, 'servers-$d');
      final picks = _own(s).map((m) => 'family-pick-${m.id}').toList();
      for (final p in picks) {
        await _tap(t, p);
      }
      await _frame(t, 'servers-picked-$d');
      await _tap(t, 'family-merge');
      // Without the message over it.
      ScaffoldMessenger.of(_ctx(t)).removeCurrentSnackBar();
      await settle(t, 8);
      if (d == 'tv') await _focus(t, 'family-member-${_own(s).last.id}');
      await _frame(t, 'servers-merged-$d');
      if (d == 'tv') return;
      await _tap(t, 'family-member-${_own(s).last.id}');
      await _frame(t, 'servers-merged-menu-$d');
    },
  );
  scene(
    'servers one more',
    (_) async {
      FakeFamilyServer one(int i, String id, String name, String ip) =>
          FakeFamilyServer(
            sourceId: 'src-$i',
            serverId: id,
            name: name,
            address: 'https://$ip:8487',
          );
      final all = [
        one(1, 'srv-nas', 'Гостиная', '192.168.1.50'),
        one(2, 'srv-pc', 'Дача', '192.168.1.60'),
        one(3, 'srv-lab', 'Мастерская', '192.168.1.70'),
      ];
      for (final (a, b) in [(all[0], all[1]), (all[1], all[0])]) {
        a
          ..key = 'one family key for both of them'
          ..peers = [b.peerAddress];
      }
      return _serverServices(
        servers: const [
          ('Гостиная', 'https://192.168.1.50:8487'),
          ('Дача', 'https://192.168.1.60:8487'),
          ('Мастерская', 'https://192.168.1.70:8487'),
        ],
        family: ServerFamily(FakeServerFamilyLink(all)),
      );
    },
    (t, s, d) async {
      await _push(t, const ServerFamilyScreen());
      await _tap(t, 'family-pick-${_own(s).last.id}');
      await _frame(t, 'servers-add-$d');
    },
  );

  // ----------------------------------------------------------- personal
  scene('personal', (t) async => _demo(personal: await _personal(t)), (
    t,
    s,
    d,
  ) async {
    await _frame(t, 'personal-$d');
    await _tap(t, 'personal-create');
    await _tap(t, 'personal-lock-password');
    await _frame(t, 'personal-new-$d');
    Navigator.of(_ctx(t), rootNavigator: true).pop();
    await settle(t, 6);
    await s.personal!.unlock(1, '2468');
    await settle(t, 6);
    await _frame(t, 'personal-open-$d');
    await _tap(t, 'personal-library-1');
    await _frame(t, 'personal-library-$d');
    await _scroll(t, 500);
    await _frame(t, 'personal-library-end-$d');
    await _scroll(t, -900);
    await t.ensureVisible(_key('personal-continue-2'));
    await settle(t, 3);
    await t.longPress(_key('personal-continue-2'));
    await settle(t, 8);
    await _frame(t, 'personal-video-$d');
  }, section: Section.personal);

  scene(
    'own videos',
    (t) async {
      final lib = FakeLibrary.demo(
        scanStepDelay: Duration.zero,
        openFilms: true,
      );
      for (var i = 1; i <= 7; i++) {
        lib.ownVideoFrames[i] = (await t.runAsync(() => _still(i + 3)))!;
        lib.ownVideoList.add(
          OwnVideo(
            fileId: i,
            sourceId: 1,
            relPath: 'Телефон/Camera/VID_$i.mp4',
            localPath: '/media/VID_$i.mp4',
            title: 'VID_2026${1200 - i * 20}_1830$i',
            sizeBytes: 40 << 20,
            durationMs: i * 41000,
            takenAt: DateTime(2026, 11, 20).subtract(Duration(days: i * 9)),
          ),
        );
      }
      return demoServices(library: lib);
    },
    (t, s, d) async {
      await _push(t, const OwnVideosScreen());
      await _frame(t, 'own-videos-$d');
    },
  );

  // ------------------------------------------------------------ notices
  InAppNotice film(List<LibraryItem> items) => InAppNotice(
    id: 'library-1',
    kind: InAppNoticeKind.library,
    title: (l) => l.noticeNewInLibrary,
    duration: const Duration(minutes: 10),
    media: [
      for (final i in items)
        NoticeMedia(
          item: i,
          ratings: const [
            ExternalRating(source: 'tmdb', value: 7.6),
            ExternalRating(source: 'imdb', value: 7.4),
          ],
          onOpen: (_) {},
        ),
    ],
  );
  InAppNotice words(
    String id,
    InAppNoticeKind kind,
    String title,
    String body,
    String action,
  ) => InAppNotice(
    id: id,
    kind: kind,
    title: (_) => title,
    body: (_) => body,
    duration: const Duration(minutes: 10),
    actionLabel: (_) => action,
    onAction: (_) {},
  );
  scene('notices', (_) => _demo(), (t, s, d) async {
    final films = (await s.library.movies().first)
        .where((m) => (m.posterUrl ?? '').startsWith(kAssetArtScheme))
        .toList();
    s.notices.post(film(films.take(3).toList()));
    s.notices.post(
      words(
        'live',
        InAppNoticeKind.live,
        'night_painter в эфире',
        'Рисуем ночной город',
        'Смотреть',
      ),
    );
    await settle(t, 8);
    await _frame(t, 'notice-film-$d');
    if (d == 'tv') {
      await t.sendKeyEvent(LogicalKeyboardKey.f6);
    } else {
      await _tap(t, 'notice-more');
    }
    await settle(t, 8);
    await _frame(t, 'notice-film-open-$d');
    s.notices.expire();
    await settle(t, 8);
    await _frame(t, 'notice-live-$d');
    s.notices
      ..clear()
      ..post(
        words(
          'handoff',
          InAppNoticeKind.handoff,
          'Cosmos Laundromat',
          'Телевизор в гостиной · 41:11',
          'Продолжить здесь',
        ),
      );
    await settle(t, 8);
    await _frame(t, 'notice-handoff-$d');
  });
  // The same in the quiet forms, and with large text.
  for (final (name, still, opaque, text, quiet) in const [
    ('still', true, false, 1.0, false),
    ('opaque', false, true, 1.0, false),
    ('large', false, false, 2.0, false),
  ]) {
    scene(
      'notices $name',
      (_) => _demo(),
      (t, s, d) async {
        s.notices.post(
          words(
            'handoff',
            InAppNoticeKind.handoff,
            'Cosmos Laundromat',
            'Телевізор у вітальні · 41:11',
            'Продовжити тут',
          ),
        );
        await settle(t, 8);
        await _frame(t, 'notice-$name-$d');
        s.notices.clear();
        await settle(t, 8);
        await openIt(t, _remote(two: true));
        await _frame(t, 'remote-$name-$d');
        Navigator.of(_ctx(t), rootNavigator: true).pop();
        await settle(t, 8);
        await _push(t, const DevicesScreen());
        await _tap(t, 'devices-add');
        await _frame(t, 'device-add-$name-$d');
      },
      targets: const [_phone, _tablet],
      text: text,
      still: still,
      opaque: opaque,
      quiet: quiet,
      locale: 'uk',
    );
  }
  scene(
    'typing',
    (_) async {
      final lan = FakeSyncLan();
      final tv = FakeDeviceSync(
        id: 'ktv',
        name: 'Телевизор в гостиной',
        kind: SyncDeviceKind.tv,
        lan: lan,
      );
      final phone = FakeDeviceSync(
        id: 'kphone',
        name: 'Телефон',
        kind: SyncDeviceKind.phone,
        lan: lan,
      );
      await phone.join((await tv.invite()).code);
      _stripTv = tv;
      final s = await _demo(sync: phone);
      await s.startSync();
      return s;
    },
    (t, s, d) async {
      final session = await _stripTv!.requestInput(
        field: RemoteInputField.search,
        label: 'Поиск',
        text: 'Sint',
      );
      await settle(t, 8);
      // A phone in the hand opens it at once.
      await _frame(t, 'typing-$d');
      await _stripTv!.sendInput(session!, action: RemoteInputAction.cancel);
      await settle(t, 8);
    },
    targets: const [_phone],
  );
  scene('messages', (_) => _demo(), (t, s, d) async {
    final m = ScaffoldMessenger.of(_ctx(t));
    m.showSnackBar(const SnackBar(content: Text('Скопировано')));
    await settle(t, 8);
    await _frame(t, 'message-$d');
    m
      ..removeCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text(
            'Запись канала «night_painter» удалена вместе с правилом',
          ),
          action: SnackBarAction(label: 'Отменить', onPressed: () {}),
        ),
      );
    await settle(t, 8);
    await _frame(t, 'message-undo-$d');
  });
  scene('handoff toast', (_) => _demo(), (t, s, d) async {
    await _push(
      t,
      Scaffold(
        backgroundColor: const Color(0xFF000000),
        body: Stack(
          fit: StackFit.expand,
          children: [
            Image.asset(
              'assets/demo-films/sintel-backdrop.jpg',
              fit: BoxFit.cover,
            ),
            Align(
              alignment: const Alignment(0, -.7),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: HandoffToast(
                  title: 'Перейти к 41:11?',
                  subtitle: 'На «Телевизор» просмотр ушёл дальше',
                  action: 'Перейти',
                  onAction: () {},
                  onClose: () {},
                ),
              ),
            ),
          ],
        ),
      ),
    );
    await _frame(t, 'handoff-toast-$d');
  }, targets: const [_phone, _desktop]);

  // ------------------------------------------------------------- update
  scene(
    'whats new',
    (t) async {
      final prefs = MemoryPreferences();
      return (await t.runAsync(() async {
        await prefs.write(
          UpdatePrefs.whatsNew,
          jsonEncode({
            'version': '0.1.0-alpha.27',
            'notes': alpha27Release.changelog,
          }),
        );
        final c = UpdateController(
          current: AppVersion.tryParse('0.1.0-alpha.27')!,
          target: const UpdateTarget(UpdateKind.windowsInstaller),
          source: _NoReleases(),
          cacheDir: Directory(
            '${Directory.systemTemp.createTempSync('dsn054-devices').path}'
            '/updates',
          ),
          verify: ({
            required File file,
            required String assetName,
            required List<int> sums,
            required String? signature,
          }) async {},
          preferences: prefs,
          clock: () => demoNow.toUtc(),
          playback: ValueNotifier(false),
        );
        await c.start();
        return _demo(updates: c);
      }))!;
    },
    (t, s, d) async {
      await settle(t, 10);
      await _frame(t, 'whats-new-$d');
      await _tap(t, 'update-whats-new-notes');
      await _frame(t, 'whats-new-open-$d');
    },
    // A store updates its app itself: no capsule there.
    skip: !AppFlavor.selfUpdate,
  );
  scene(
    'os update',
    (_) async {
      _os = OsUpdateController(os.FakeOsAgent());
      return _demo(osUpdates: _os);
    },
    (t, s, d) async {
      await _os!.refresh();
      await settle(t, 6);
      await _frame(t, 'os-notice-$d');
      unawaited(showOsUpdateMenu(_ctx(t), _os!));
      await settle(t, 10);
      await _frame(t, 'os-update-$d');
      await _tap(t, 'os-update-do');
      await _frame(t, 'os-ready-$d');
      await _tap(t, 'os-update-reboot');
      await _frame(t, 'os-restart-$d');
      _os!.dispose();
    },
  );

  // ------------------------------------------------------------ network
  scene(
    'network',
    (_) async {
      _net = NetworkController(
        FakeNetworkBackend.demo(),
        poll: Duration.zero,
        panelPoll: Duration.zero,
        scanSettle: Duration.zero,
      );
      await _net!.start();
      return _demo(network: _net);
    },
    (t, s, d) async {
      unawaited(showNetworkPanel(_ctx(t), _net!));
      await settle(t, 10);
      await _frame(t, 'network-$d');
      await _tap(t, 'network-ap-Neighbours');
      await _frame(t, 'network-password-$d');
      await t.enterText(_key('network-password'), 'wrong password');
      await _tap(t, 'network-password-connect');
      await _frame(t, 'network-password-wrong-$d');
      Navigator.of(_ctx(t), rootNavigator: true).pop();
      await settle(t, 8);
      await _tap(t, 'network-hidden');
      await _frame(t, 'network-hidden-$d');
      _net!.dispose();
    },
  );

  scene(
    'network large',
    (_) async {
      _net = NetworkController(
        FakeNetworkBackend.demo(),
        poll: Duration.zero,
        panelPoll: Duration.zero,
        scanSettle: Duration.zero,
      );
      await _net!.start();
      return _demo(network: _net);
    },
    (t, s, d) async {
      unawaited(showNetworkPanel(_ctx(t), _net!));
      await settle(t, 10);
      await _frame(t, 'network-large-$d');
      _net!.dispose();
    },
    targets: const [_phone],
    text: 2,
    locale: 'uk',
  );
  scene(
    'personal large',
    (t) async => _demo(personal: await _personal(t)),
    (t, s, d) async {
      await s.personal!.unlock(1, '2468');
      await settle(t, 6);
      await _frame(t, 'personal-large-$d');
      await _tap(t, 'personal-library-1');
      await _frame(t, 'personal-library-large-$d');
    },
    targets: const [_phone],
    text: 2,
    locale: 'uk',
    section: Section.personal,
  );

  // ------------------------------------------------------------ windows
  scene('windows', (_) => _demo(), (t, s, d) async {
    unawaited(
      confirmDestructive(
        _ctx(t),
        title: 'Удалить «Летний архив»?',
        message: 'Файлы останутся на месте, пропадут только оценки и теги.',
        confirmLabel: 'Удалить',
      ),
    );
    await settle(t, 10);
    await _frame(t, 'window-delete-$d');
  });
  scene(
    'weak device',
    (_) => _demo(),
    (t, s, d) async {
      await openIt(t, _remote(two: true));
      await _frame(t, 'weak-remote-$d');
      Navigator.of(_ctx(t), rootNavigator: true).pop();
      await settle(t, 8);
      await _push(t, const DevicesScreen());
      await _tap(t, 'devices-add');
      await _frame(t, 'weak-device-add-$d');
    },
    targets: const [_phone],
    quiet: true,
  );
}

/// The own servers among the sources.
List<ManagedSource> _own(AppServices s) => [
  for (final m in s.managedSources)
    if (m.type == SourceType.kinolune) m,
];

FakeDeviceSync? _stripTv, _askTv, _askPhone;
String _linkCode = '';
OsUpdateController? _os;
NetworkController? _net;

/// The remote on the element [key].
Future<void> _focus(WidgetTester t, String key) async {
  await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
  final at = find
      .descendant(of: _key(key), matching: find.byType(ExcludeSemantics))
      .first;
  Focus.of(t.element(at)).requestFocus();
  await settle(t, 8);
}

/// Through the setup of a server to its folders.
Future<void> _toFolders(WidgetTester t) async {
  unawaited(openServerSetup(_ctx(t), _server));
  await settle(t, 12);
  await t.enterText(_key('server-owner-name'), 'Alex');
  await t.enterText(_key('server-owner-password'), 'a long home password');
  await settle(t, 3);
  await t.enterText(_key('server-owner-code'), 'K7QM-2XPA-9RTD-4HWE');
  await _tap(t, 'server-owner-submit');
  await _tap(t, 'server-folder-/media');
}

/// One frame as it is now.
Future<void> _still2(WidgetTester t, String name) async {
  final dir = Platform.environment['KINOLUNE_SCREENSHOTS_DIR'] ?? '';
  if (dir.isEmpty) return;
  final boundary =
      screenshotKey.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
  final bytes = await t.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: t.view.devicePixelRatio);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  });
  File('$dir/$name.png')
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(bytes!);
}

class _Away extends srv.FakeSetupLink {
  @override
  Future<ServerProbe> probe(String address, {String? fingerprint}) =>
      throw const ServerAdminException(ServerErrorCode.network, 'away');
}

class _NoReleases implements ReleaseSource {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

// SPDX-License-Identifier: MPL-2.0
//
// Glass and light in Streams (DSN-054): the section with its tabs, the page
// of a category and of a channel, the stream player with its chat, several
// streams, the mini window, the phone's chat for a TV, the archive with its
// rules and the chat settings on a phone (390×844), a tablet, a computer
// (1440×900) and a TV (1920×1080 pixels), with the states a page can be in.
// The channels are made up, the frames are those of the open films of the
// demo library. The images go to $KINOLUNE_SCREENSHOTS_DIR when it is set,
// without it only the walk through the pages is checked:
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots flutter test --enable-impeller \
//     --dart-define=KINOLUNE_FLAVOR=full \
//     test/glass_streams_screenshots_test.dart

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/fakes/fake_twitch_archive.dart';
import 'package:kinolune/features/twitch/chat/chat_model.dart';
import 'package:kinolune/features/twitch/chat/chat_settings.dart';
import 'package:kinolune/features/twitch/chat/chat_settings_page.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/platform/system_transparency.dart';
import 'package:kinolune/screens/twitch/channel/channel_data.dart';
import 'package:kinolune/screens/twitch/channel/clip_native_player.dart';
import 'package:kinolune/screens/twitch/twitch_archive_screens.dart';
import 'package:kinolune/screens/twitch/twitch_browse.dart'
    show TwitchCategoryCard;
import 'package:kinolune/screens/twitch/twitch_channel_screen.dart';
import 'package:kinolune/screens/twitch/twitch_clip.dart';
import 'package:kinolune/screens/twitch/twitch_multiview_screen.dart';
import 'package:kinolune/screens/twitch/twitch_player_screen.dart';
import 'package:kinolune/screens/twitch/twitch_remote_chat_screen.dart';
import 'package:kinolune/screens/twitch_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/twitch/twitch_archive.dart';
import 'package:kinolune/twitch/twitch_backend.dart';
import 'package:kinolune/twitch/twitch_clip_native.dart';
import 'package:kinolune/twitch/twitch_models.dart';
import 'package:kinolune/twitch/twitch_multiview.dart';
import 'package:kinolune/twitch/twitch_native.dart';
import 'package:kinolune/twitch/twitch_service.dart';
import 'package:kinolune/twitch/twitch_watch_remote.dart';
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
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

const _targets = <(String, FormFactor, Size, double)>[
  ('phone', FormFactor.phone, Size(390, 844), 2),
  ('tablet', FormFactor.phone, Size(834, 1112), 1.5),
  ('desktop', FormFactor.desktop, Size(1440, 900), 1),
  ('tv', FormFactor.tv, Size(960, 540), 2),
];

String _art(String film, [String kind = 'backdrop']) =>
    'asset:assets/demo-films/$film-$kind.jpg';

const _frames = {
  'pixelheron': 'cosmos-laundromat',
  'novamarsh': 'spring',
  'lunaforge': 'coffee-run',
  'bytelantern': 'caminandes',
  'quietkettle': 'big-buck-bunny',
  'embertide': 'tears-of-steel',
};
const _films = [
  'spring',
  'big-buck-bunny',
  'tears-of-steel',
  'cosmos-laundromat',
  'sintel',
  'coffee-run',
  'caminandes',
];

/// The cover of a demo game (`501` …).
String _cover(String gameId) =>
    _art(_films[(int.parse(gameId) - 501) % _films.length], 'poster');

/// The made-up channels of the demo with real pictures for their frames.
FakeTwitchBackend _backend({
  bool signedIn = true,
  bool canSignIn = true,
  bool live = true,
}) {
  final demo = FakeTwitchBackend.demo(
    now: demoNow,
    signedIn: signedIn,
    canSignIn: canSignIn,
  );
  TwitchStream pictured(TwitchStream s, int i) => TwitchStream(
    userId: s.userId,
    login: s.login,
    displayName: s.displayName,
    title: s.title,
    viewers: s.viewers,
    gameId: s.gameId,
    gameName: s.gameName,
    startedAt: s.startedAt,
    thumbnailUrl: _art(_frames[s.login] ?? _films[i % _films.length]),
    language: s.language,
  );
  return FakeTwitchBackend(
    now: demoNow,
    signedIn: signedIn,
    canSignIn: canSignIn,
    channels: [
      for (final c in demo.channels)
        TwitchChannel(
          login: c.login,
          displayName: c.displayName,
          userId: c.userId,
          avatarUrl: _art(_frames[c.login]!, 'poster'),
          description: c.login == 'pixelheron'
              ? 'Cozy strategy nights and long talks.\n\n'
                    'Schedule and rules: https://example.com/heron\n'
                    'Music: https://music.example.org/heron-nights'
              : c.description,
          bannerUrl: _art(c.login == 'embertide' ? 'sintel' : 'big-buck-bunny'),
          type: c.type,
          lastLiveAt: c.lastLiveAt,
        ),
    ],
    live: live
        ? [for (final (i, s) in demo.live.indexed) pictured(s, i)]
        : const [],
    videos: [
      for (final (i, v) in demo.allVideos.indexed)
        TwitchVideo(
          id: v.id,
          userId: v.userId,
          login: v.login,
          displayName: v.displayName,
          title: v.title,
          publishedAt: v.publishedAt,
          duration: v.duration,
          type: v.type,
          viewCount: v.viewCount,
          thumbnailUrl: _art(_films[(i + 1) % _films.length]),
          subOnly: v.subOnly,
          expiresAt: v.expiresAt,
          chapters: [
            for (final c in v.chapters)
              TwitchChapter(
                gameId: c.gameId,
                gameName: c.gameName,
                boxArtUrl: _cover(c.gameId),
                start: c.start,
                end: c.end,
                approximate: c.approximate,
              ),
          ],
        ),
    ],
    clips: [
      for (final (i, c) in demo.allClips.indexed)
        TwitchClip(
          slug: c.slug,
          title: c.title,
          viewCount: c.viewCount,
          duration: c.duration,
          createdAt: c.createdAt,
          thumbnailUrl: _art(_films[(i + 3) % _films.length]),
          creatorName: c.creatorName,
        ),
    ],
    schedules: demo.schedules,
    categories: demo.categories,
    top: [
      for (final (i, c) in demo.top.indexed)
        TwitchCategory(
          id: c.id,
          name: c.name,
          boxArtUrl: i < 7 ? _art(_films[i], 'poster') : c.boxArtUrl,
        ),
    ],
    categoryLive: {
      for (final e in demo.categoryLive.entries)
        e.key: [for (final (i, s) in e.value.indexed) pictured(s, i)],
    },
    follows: demo.follows,
    progress: demo.progress,
    followers: demo.followers,
  );
}

/// Lists that never come: the page while it is being read.
class _Waiting extends FakeTwitchBackend {
  _Waiting() : super(now: demoNow, follows: const ['7001']);

  Future<T> _never<T>() => Completer<T>().future;

  @override
  Future<List<TwitchStream>> liveStreams(List<String> userIds) => _never();

  @override
  Future<TwitchPage<TwitchCategory>> topCategories({
    String? cursor,
    int limit = 40,
  }) => _never();
}

/// The files of the demo archive with frames and covers of their own.
Future<FakeTwitchArchive> _pictured(FakeTwitchArchive demo) async {
  var i = 0;
  TwitchSavedGame game(TwitchSavedGame g) => TwitchSavedGame(
    id: g.id,
    name: g.name,
    boxArtUrl: _art(switch (g.name) {
      'Neon Drift' => 'coffee-run',
      'Starfall Tactics' => 'cosmos-laundromat',
      _ => 'caminandes',
    }, 'poster'),
    duration: g.duration,
    start: g.start,
  );
  return FakeTwitchArchive(
    // The running time of a recording is counted by the real clock.
    recordings: [
      for (final r in await demo.recordings())
        TwitchRecordingItem(
          jobId: r.jobId,
          userId: r.userId,
          login: r.login,
          streamId: r.streamId,
          state: r.state,
          gaps: r.gaps,
          waitingFor: r.waitingFor,
          media: r.media,
          bytesDone: r.bytesDone,
          file: r.file,
          createdAt: DateTime.now().subtract(r.media),
        ),
    ],
    saved: [
      for (final f in await demo.saved())
        TwitchSavedFile(
          assetId: f.assetId,
          kind: f.kind,
          userId: f.userId,
          login: f.login,
          displayName: f.displayName,
          videoId: f.videoId,
          streamId: f.streamId,
          title: f.title,
          recordedAt: f.recordedAt,
          duration: f.duration,
          sizeBytes: f.sizeBytes,
          path: f.path,
          origin: f.origin,
          hasChat: f.hasChat,
          chapters: f.chapters,
          hasAdsMarked: f.hasAdsMarked,
          games: [for (final g in f.games) game(g)],
          chapterList: f.chapterList,
          thumbnailPath: _art(_films[i++ % _films.length]),
        ),
    ],
  );
}

class _ClipSession implements TwitchClipSession {
  @override
  String get url => 'http://127.0.0.1:9/token/clip.mp4';

  @override
  void close() {}
}

class _Clips implements TwitchClipSource {
  @override
  Future<TwitchNativeStream> resolveClip(String slug) =>
      _Source().resolve(const TwitchPlayTarget.live('pixelheron'));

  @override
  TwitchClipSession openClip(String url) => _ClipSession();
}

/// The frame that "plays"; [white]: the brightest one there is.
class _FrameEngine extends FakePlayerEngine {
  _FrameEngine(this.film, {this.white = false})
    : super(loadedDuration: const Duration(minutes: 245));

  final String film;
  final bool white;

  @override
  Widget buildVideo(BuildContext context, {BoxFit fit = BoxFit.contain}) =>
      white
      ? const SizedBox.expand(child: ColoredBox(color: Color(0xFFFFFFFF)))
      : SizedBox.expand(
          child: Image.asset(
            'assets/demo-films/$film-backdrop.jpg',
            fit: BoxFit.cover,
          ),
        );
}

class _Telemetry implements LiveTelemetry {
  @override
  Future<LiveReport?> report({
    required double cacheAhead,
    required double rate,
  }) async => LiveReport.fromJson(const {
    'mode': 'low_latency',
    'latency': 2.5,
    'target': 3.0,
    'rate': 1.0,
    'should_jump': false,
    'ad': null,
    'seek_allowed': true,
    'low_latency': {'prefetch': 2, 'parts': 0},
    'totals': {'segments': 10, 'ad_segments': 0},
  });

  @override
  Future<void> resetPlayhead() async {}

  @override
  Future<void> close() async {}
}

class _Session implements TwitchLiveSession {
  @override
  String get playlistUrl => 'http://127.0.0.1:9/token/x.m3u8';

  @override
  LiveTelemetry telemetry() => _Telemetry();

  @override
  void setMode(LiveLatencyMode m) {}

  @override
  void setVariant(String url) {}

  @override
  void close() {}
}

class _Source implements TwitchNativeSource {
  _Source({
    this.fails = false,
    this.reason = 'unavailable',
    this.waits = false,
  });

  final bool fails;
  final String reason;

  /// Never answers: the stream is being opened.
  final bool waits;

  @override
  Future<TwitchNativeStream> resolve(TwitchPlayTarget target) async {
    if (waits) return Completer<TwitchNativeStream>().future;
    if (fails) throw TwitchNativeError(reason);
    return TwitchNativeStream(const [
      TwitchQuality(
        id: 'chunked',
        label: '1080p60 (source)',
        url: 'u/1080',
        isSource: true,
        height: 1080,
      ),
      TwitchQuality(id: '720p60', label: '720p60', url: 'u/720', height: 720),
      TwitchQuality(id: '480p30', label: '480p30', url: 'u/480', height: 480),
      TwitchQuality(
        id: 'audio_only',
        label: 'audio_only',
        url: 'u/audio',
        audioOnly: true,
      ),
    ]);
  }

  @override
  TwitchLiveSession startLive(String url, LiveLatencyMode mode) => _Session();

  @override
  TwitchLiveSession openVod(String url) => _Session();
}

/// A tile of the multiview: the frame of its stream.
class _Tile implements MultiviewStream {
  _Tile(this.login);

  final String login;

  @override
  ValueListenable<MultiviewStreamStatus> status = ValueNotifier(
    MultiviewStreamStatus.playing,
  );

  @override
  void setMuted(bool m) {}

  @override
  void setQuality(String q) {}

  @override
  Widget build(BuildContext context) => SizedBox.expand(
    child: Image.asset(
      'assets/demo-films/${_frames[login]}-backdrop.jpg',
      fit: BoxFit.cover,
    ),
  );

  @override
  void dispose() {}
}

var _seq = 0;
ChatLine _line(
  String name,
  String? color,
  String text, {
  bool mention = false,
  String? replyTo,
}) => ChatLine(
  id: 'm${_seq++}',
  userId: 'u-$name',
  login: name.toLowerCase(),
  displayName: name,
  color: color,
  mention: mention,
  replyTo: replyTo,
  replyParentId: replyTo == null ? null : 'p',
  replyParentLogin: replyTo?.toLowerCase(),
  replyParentBody: replyTo == null ? null : 'which map is this?',
  fragments: [ChatFragment.text(text)],
);

List<ChatLine> _talk() => [
  for (var r = 0; r < 3; r++) ...[
    _line('MossyBard', '#9BE58F', 'first time here, love the vibe'),
    _line('NightOwl42', '#FFB86B', 'can you show the map again?'),
    _line('TeaKettle', '#2E8B57', 'the light in this scene is unreal'),
    _line('Ветерок', '#00FF7F', 'всем привет из Киева'),
    _line('Northwind', null, 'GG'),
    _line('CozyFan', '#E58FD4', 'that was close, one more try and it is done'),
    _line(
      'PixelHeron',
      '#7FB3FF',
      'the north gate, we go there after the break',
      replyTo: 'NightOwl42',
    ),
    _line('LunaFox', '#FF7F50', '@demo_viewer look at that!', mention: true),
    _line('OldGuard', '#1E1E7A', 'dark names have to stay readable too'),
  ],
];

ManualChatFeed _feed(String login) =>
    ManualChatFeed(channel: login, canSend: true, ownLogin: 'demo_viewer');

Future<AppServices> _services({
  FakeTwitchBackend? backend,
  Locale locale = const Locale('en'),
  bool favorites = true,
  bool series = false,
  _Source? source,
  List<ManualChatFeed>? chats,
  bool white = false,
}) async {
  final s = await demoServices(
    twitch: backend ?? _backend(),
    twitchNative: true,
    twitchArchive: await _pictured(
      series
          ? FakeTwitchArchive.series(demoNow)
          : FakeTwitchArchive.demo(demoNow),
    ),
  );
  await s.setShowTwitch(true);
  await s.setLocale(locale);
  if (favorites) await seedDemoTwitchFavorites(s.twitch);
  final src = source ?? _Source();
  registerTwitchMultiview(s.twitch, src);
  s.twitch.nativePlayer = (context, target) => openTwitchNative(
    context,
    target,
    source: src,
    engineFactory: (_) =>
        _FrameEngine(_frames[target.login] ?? 'spring', white: white),
    chat: (context, login) async {
      final f = _feed(login);
      chats?.add(f);
      return f;
    },
  );
  return s;
}

/// One frame as it is now, without letting time pass.
Future<void> _frame(WidgetTester t, String name) async {
  final dir = Platform.environment['KINOLUNE_SCREENSHOTS_DIR'] ?? '';
  if (dir.isEmpty) return;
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
  final file = File('$dir/$name.png');
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(bytes!);
}

/// Real time for decoders and colour measures, a few rounds.
Future<void> _load(WidgetTester t, [int rounds = 5]) async {
  await precacheScreen(t);
  for (var i = 0; i < rounds; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await settle(t, 3);
  }
}

Future<void> _done(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 6);
}

Finder _key(String k) => find.byKey(ValueKey<String>(k));

AppShellState _shell(WidgetTester t) =>
    t.state<AppShellState>(find.byType(AppShell, skipOffstage: false));

NavigatorState _nav(WidgetTester t) => _shell(t).navigatorOf(Section.twitch)!;

Future<void> _push(WidgetTester t, Widget page, {bool load = true}) async {
  unawaited(_nav(t).push(MaterialPageRoute<void>(builder: (_) => page)));
  await settle(t, 14);
  if (load) await _load(t);
}

typedef _Walk = Future<void> Function(WidgetTester t, String shot);

void main() {
  setUpAll(() async {
    await loadAppFonts();
    await PaLiquidGlass.preload();
    await PaSpectral.preload();
    await PaRoomShader.preload();
    // The light is worked out in the test's own isolate.
    PaRoomField.synchronous = true;
  });
  setUp(() {
    PaAmbientLight.forceMode = PaAmbientMode.still;
    resetImageCache();
  });
  tearDown(() => PaAmbientLight.forceMode = PaAmbientMode.off);

  for (final (name, ff, size, dpr) in _targets) {
    final tv = ff == FormFactor.tv;

    /// Opens the section on this device, walks it and draws it.
    void page(
      String shot,
      _Walk walk, {
      Future<AppServices> Function()? services,
      PaPerformanceProfile performance = PaPerformanceProfile.full,
      Size? window,
      double? text,
      bool still = false,
      bool frame = true,
    }) => testWidgets('$shot, $name', (t) async {
      debugDisableShadows = false;
      try {
        setSurface(t, window ?? size, dpr: dpr);
        if (text != null) {
          t.platformDispatcher.textScaleFactorTestValue = text;
          addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        }
        if (still) {
          t.platformDispatcher.accessibilityFeaturesTestValue =
              const FakeAccessibilityFeatures(disableAnimations: true);
          addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
        }
        await t.pumpWidget(
          testApp(
            await (services ?? _services)(),
            formFactor: ff,
            section: Section.twitch,
            performance: performance,
          ),
        );
        await settle(t, 20);
        await _load(t);
        await walk(t, '$shot-$name');
        if (frame) await _frame(t, '$shot-$name');
        await _done(t);
      } finally {
        debugDisableShadows = true;
      }
    });

    Future<void> tab(WidgetTester t, TwitchTab tab) async {
      final f = _key('twitch-tab-${tab.name}');
      await bringIntoView(t, f);
      await t.tap(f.first);
      await settle(t, 12);
      if (tab == TwitchTab.search) {
        await t.enterText(_key('twitch-search-field'), 'nova');
        await settle(t, 12);
      }
      await _load(t);
    }

    Future<void> down(WidgetTester t, double share) async {
      if (tv) {
        await pressKey(t, LogicalKeyboardKey.arrowDown, times: 2);
      } else {
        await t.drag(
          pageScrollables().first,
          Offset(0, -size.height * share),
          warnIfMissed: false,
        );
      }
      await settle(t, 12);
      await _load(t);
    }

    TwitchChannel channel(WidgetTester t, String login) =>
        Services.read(_nav(t).context).twitch.channelOf(login);

    page('home', (t, _) async {
      if (tv) await pressKey(t, LogicalKeyboardKey.arrowDown);
      await _load(t);
    });
    page('home-down', (t, _) => down(t, .62));
    page('home-ru', (t, _) async {
      if (tv) await pressKey(t, LogicalKeyboardKey.arrowDown, times: 2);
      await _load(t);
    }, services: () => _services(locale: const Locale('ru')));
    page(
      'home-signed-out',
      (_, _) async {},
      services: () {
        return _services(backend: _backend(signedIn: false));
      },
    );
    page(
      'home-quiet',
      (_, _) async {},
      services: () {
        return _services(backend: _backend(live: false));
      },
    );
    page(
      'home-empty',
      (_, _) async {},
      services: () {
        return _services(
          backend: FakeTwitchBackend(now: demoNow),
          favorites: false,
        );
      },
    );
    for (final x in [TwitchTab.browse, TwitchTab.channels, TwitchTab.search]) {
      page(x.name, (t, _) async {
        await tab(t, x);
        if (tv && x == TwitchTab.browse) {
          await pressKey(t, LogicalKeyboardKey.arrowDown);
          await _load(t);
        }
      });
    }
    page(
      'browse-signed-out',
      (t, _) => tab(t, TwitchTab.browse),
      services: () {
        return _services(backend: _backend(signedIn: false));
      },
    );
    page(
      'browse-error',
      (t, _) => tab(t, TwitchTab.browse),
      services: () {
        return _services(
          backend: _backend()
            ..discoveryError = const TwitchUnavailable(
              TwitchUnavailableReason.network,
            ),
        );
      },
    );
    page('category', (t, _) async {
      await _push(
        t,
        TwitchCategoryScreen(
          category: TwitchCategory(
            id: '501',
            name: 'Starfall Tactics',
            boxArtUrl: _art('spring', 'poster'),
          ),
        ),
      );
      final all = _key('twitch-language-all');
      if (all.evaluate().isNotEmpty && !tv) {
        await t.tap(all);
        await settle(t, 10);
        await _load(t);
      }
    });
    page('channel-live', (t, _) async {
      await _push(t, TwitchChannelScreen(channel: channel(t, 'pixelheron')));
    });
    page('channel-live-down', (t, _) async {
      await _push(t, TwitchChannelScreen(channel: channel(t, 'pixelheron')));
      await down(t, .6);
    });
    page('channel-off', (t, _) async {
      await _push(t, TwitchChannelScreen(channel: channel(t, 'embertide')));
    });
    for (final x in TwitchChannelTab.values) {
      if (x == TwitchChannelTab.home) continue;
      page('channel-${x.name}', (t, _) async {
        await _push(
          t,
          TwitchChannelScreen(channel: channel(t, 'pixelheron'), initialTab: x),
        );
        if (!tv) await down(t, .5);
      });
    }

    Future<void> play(
      WidgetTester t,
      TwitchPlayTarget target,
      List<ManualChatFeed> chats, {
      bool osd = true,
    }) async {
      unawaited(
        Services.read(_nav(t).context)
            .twitch
            .nativePlayer!(_nav(t).context, target),
      );
      await settle(t, 14);
      for (final c in chats) {
        c.add([
          const ConnectionChanged(ChatConnection.connected),
          LinesReplaced(_talk()),
          // Said while the chat is open: the card of a viewer counts these.
          for (final text in const [
            'that was close, one more try',
            'that was close again, look at the map',
          ])
            LineAdded(_line('CozyFan', '#E58FD4', text)),
        ]);
      }
      await settle(t, 8);
      await _load(t);
      final player = t.state<PlayerScreenState>(find.byType(PlayerScreen));
      osd ? player.osd.show() : player.osd.hide();
      await settle(t, 8);
    }

    final chats = <ManualChatFeed>[];
    Future<AppServices> withChat() {
      chats.clear();
      return _services(chats: chats);
    }

    const live = TwitchPlayTarget.live('pixelheron');
    page('player-live', (t, _) => play(t, live, chats), services: withChat);
    page(
      'player-watching',
      (t, _) => play(t, live, chats, osd: false),
      services: withChat,
    );
    if (name == 'phone') {
      page(
        'player-wide',
        (t, _) => play(t, live, chats, osd: false),
        services: withChat,
        window: const Size(844, 390),
      );
    }
    page('player-vod', (t, _) async {
      final v = (await Services.read(
        _nav(t).context,
      ).twitch.home()).continueVods.first;
      await play(
        t,
        TwitchPlayTarget.vod(
          v.id,
          login: v.login,
          title: v.title,
          chapters: v.chapters,
          startAt: const Duration(minutes: 95),
        ),
        chats,
      );
    }, services: withChat);
    Future<void> broken(WidgetTester t, TwitchPlayTarget target) async {
      unawaited(
        Services.read(_nav(t).context)
            .twitch
            .nativePlayer!(_nav(t).context, target),
      );
      await settle(t, 14);
      await _load(t);
    }

    page(
      'player-offline',
      (t, _) => broken(t, live),
      services: () => _services(source: _Source(fails: true)),
    );
    page(
      'player-failed',
      (t, _) => broken(t, live),
      services: () => _services(source: _Source(fails: true, reason: 'broken')),
    );
    page(
      'player-opening',
      (t, _) => broken(t, live),
      services: () => _services(source: _Source(waits: true)),
    );

    // The brightest frame there is under the chat that lies on it.
    Future<AppServices> white() {
      chats.clear();
      return _services(chats: chats, white: true);
    }

    if (name == 'phone') {
      page(
        'player-wide-white',
        (t, _) => play(t, live, chats, osd: false),
        services: white,
        window: const Size(844, 390),
      );
    }
    if (name == 'desktop') {
      for (final w in [false, true]) {
        page('player-theater${w ? '-white' : ''}', (t, _) async {
          await play(t, live, chats);
          t
              .state<TwitchPlayerScreenState>(find.byType(TwitchPlayerScreen))
              .toggleTheater();
          await settle(t, 8);
          t.state<PlayerScreenState>(find.byType(PlayerScreen)).osd.hide();
          await settle(t, 14);
        }, services: w ? white : withChat);
      }
    }
    if (tv) {
      page('player-chat', (t, _) async {
        await play(t, live, chats, osd: false);
        t
            .state<TwitchPlayerScreenState>(find.byType(TwitchPlayerScreen))
            .toggleChat();
        await settle(t, 14);
        await _load(t);
      }, services: withChat);
      page('player-tv-panel', (t, _) async {
        await play(t, live, chats, osd: false);
        final s = t.state<TwitchPlayerScreenState>(
          find.byType(TwitchPlayerScreen),
        );
        unawaited(s.openTvPanel(s.context));
        await settle(t, 14);
      }, services: withChat);
    }
    page('player-menu', (t, _) async {
      await play(t, live, chats);
      await t.tap(_key('twitch-options'));
      await settle(t, 14);
    }, services: withChat);
    if (!tv) {
      Finder line(String text) => find.descendant(
        of: _key('twitch-player-chat'),
        matching: find.textContaining(text, findRichText: true),
      );
      page('chat-card', (t, _) async {
        await play(t, live, chats, osd: false);
        await t.tap(line('that was close').last);
        await settle(t, 14);
      }, services: withChat);
      page('chat-reply', (t, _) async {
        await play(t, live, chats, osd: false);
        await t.tap(line('that was close').last);
        await settle(t, 14);
        await t.tap(_key('twitch-viewer-reply'));
        await settle(t, 14);
      }, services: withChat);
      page('chat-thread', (t, _) async {
        await play(t, live, chats, osd: false);
        await t.tap(_key('twitch-chat-reply-quote').last);
        await settle(t, 14);
      }, services: withChat);
    }
    page('clip-player', (t, _) async {
      final s = Services.read(_nav(t).context);
      final clip = (await s.twitch.backend.clips('7001')).first;
      if (!t.element(find.byType(AppShell)).mounted) return;
      unawaited(
        Navigator.of(_nav(t).context, rootNavigator: true).push(
          MaterialPageRoute<void>(
            builder: (_) => TwitchClipNativeScreen(
              clip: clip,
              source: _Clips(),
              engineFactory: ({bool video = false}) => _FrameEngine('sintel'),
              onEmbed: () {},
            ),
          ),
        ),
      );
      await settle(t, 14);
      await _load(t);
      t.state<PlayerScreenState>(find.byType(PlayerScreen)).osd.show();
      await settle(t, 8);
    });
    page('home-loading', (t, _) async {
      await settle(t, 10);
    }, services: () => _services(backend: _Waiting()));
    page('browse-loading', (t, _) async {
      await t.tap(_key('twitch-tab-browse'));
      await settle(t, 14);
    }, services: () => _services(backend: _Waiting()));
    if (name == 'desktop') {
      page('home-rail', (t, _) async {
        await t.tap(_key('twitch-rail-expand'));
        await settle(t, 14);
        await _load(t);
      });
    }
    if (name != 'phone') {
      page('multiview-picker', (t, _) async {
        final live = (await Services.read(_nav(t).context).twitch.home()).live;
        final picked = showMultiviewPicker(_nav(t).context, live: live, max: 4);
        unawaited(picked);
        await settle(t, 10);
        await t.tap(_key('twitch-multiview-pick-novamarsh'));
        await settle(t, 6);
      });
    }

    // On the way from what was touched to its page.
    Future<void> way(WidgetTester t, String shot, Finder from) async {
      await bringIntoView(t, from);
      await _load(t);
      await t.tap(from.first);
      for (var i = 0; i < 4; i++) {
        await t.pump(Duration(milliseconds: i == 0 ? 16 : 70));
        await t.runAsync(() => Future<void>.delayed(Duration.zero));
        await _frame(t, '$shot-$i-$name');
      }
      await settle(t, 14);
      await _load(t);
    }

    if (!tv) {
      page('way-channel', (t, _) async {
        await tab(t, TwitchTab.channels);
        await way(t, 'way-channel', find.text('NovaMarsh').last);
      });
      page('way-category', (t, _) async {
        await tab(t, TwitchTab.browse);
        await way(
          t,
          'way-category',
          find.byType(TwitchCategoryCard).at(name == 'phone' ? 1 : 2),
        );
      });
    }

    page('clip', (t, _) async {
      unawaited(
        showTwitchClipReady(
          _nav(t).context,
          const TwitchNewClip(
            slug: 'MadeUpClip',
            url: 'https://clips.twitch.tv/MadeUpClip',
            editUrl: 'https://clips.twitch.tv/MadeUpClip/edit',
            title: 'PixelHeron live',
            broadcasterName: 'PixelHeron',
            thumbnailUrl:
                'asset:assets/demo-films/cosmos-laundromat-backdrop.jpg',
            duration: Duration(seconds: 30),
          ),
        ),
      );
      await settle(t, 10);
      await _load(t);
    });

    page('multiview', (t, _) async {
      final live = (await Services.read(_nav(t).context).twitch.home()).live;
      unawaited(
        openTwitchMultiview(
          _nav(t).context,
          initial: const [
            'pixelheron',
            'novamarsh',
            'lunaforge',
            'bytelantern',
          ],
          live: live,
          streams: (login, {required muted, required quality}) => _Tile(login),
          chat: (context, login) async => _feed(login)
            ..add([
              const ConnectionChanged(ChatConnection.connected),
              LinesReplaced(_talk()),
            ]),
        ),
      );
      await settle(t, 14);
      await _load(t);
    });

    if (!tv) {
      page('mini', (t, _) async {
        await play(t, live, chats);
        await t.tap(_key('twitch-minimize'));
        await settle(t, 14);
        await _load(t);
      }, services: withChat);
    }

    if (!tv) {
      page('phone-chat', (t, _) async {
        final lan = FakeSyncLan();
        final a = FakeDeviceSync(
          id: 'ktv',
          name: 'Living room TV',
          kind: SyncDeviceKind.tv,
          lan: lan,
        );
        final b = FakeDeviceSync(
          id: 'kphone',
          name: 'Phone',
          kind: SyncDeviceKind.phone,
          lan: lan,
        );
        await b.join((await a.invite()).code);
        final onTv = TwitchWatchController(a);
        final here = TwitchWatchController(b)..start();
        addTearDown(() {
          onTv.dispose();
          here.dispose();
        });
        onTv.startWatching(
          const TwitchWatchState(
            login: 'pixelheron',
            userId: '7001',
            displayName: 'PixelHeron',
            title: 'Grand campaign, day 12',
            latencyMs: 0,
          ),
        );
        await t.pump();
        ManualChatFeed? feed;
        await _push(
          t,
          TwitchRemoteChatScreen(
            controller: here,
            deviceId: 'ktv',
            chat: (context, login) async =>
                feed = _feed(login)
                  ..add(const [ConnectionChanged(ChatConnection.connected)]),
          ),
          load: false,
        );
        feed!.add([LinesReplaced(_talk())]);
        await settle(t, 20);
        await _load(t);
        onTv.stopWatching();
        await _frame(t, 'phone-chat-now-$name');
        await settle(t, 10);
      });
    }

    for (final x in ['library', 'recordings', 'downloads']) {
      page('archive-$x', (t, _) async {
        await _push(t, const TwitchArchiveScreen(refresh: Duration(hours: 1)));
        await t.tap(_key('twitch-archive-tab-$x'));
        await settle(t, 12);
        await _load(t);
      }, services: () => _services(series: x == 'library'));
    }
    page('playthrough', (t, _) async {
      await _push(t, const TwitchArchiveScreen(refresh: Duration(hours: 1)));
      final f = find.byWidgetPredicate((w) {
        final k = w.key;
        return k is ValueKey<String> &&
            k.value.startsWith('twitch-playthrough-7001/');
      });
      await bringIntoView(t, f);
      await t.tap(f.first);
      await settle(t, 14);
      await _load(t);
    }, services: () => _services(series: true));
    page('rule', (t, _) async {
      await _push(
        t,
        const TwitchRecordRuleScreen(
          userId: '7002',
          displayName: 'LunaForge',
          categories: [('504', 'Neon Drift'), ('501', 'Starfall Tactics')],
        ),
      );
      await t.tap(_key('twitch-rule-enabled'));
      await settle(t, 10);
      await _frame(t, 'rule-warning-$name');
      await t.tap(_key('twitch-record-warning-accept'));
      await settle(t, 14);
      await _load(t);
    });
    page('storage', (t, _) async {
      await _push(t, const TwitchArchiveSettingsScreen());
    });
    page('chat-settings', (t, _) async {
      await _push(
        t,
        TwitchChatSettingsPage(
          settings: const ChatSettings(),
          onChanged: (_) {},
        ),
      );
    });

    // The quiet version, and words that need room.
    page(
      'quiet-home',
      (_, _) async {},
      services: () async {
        final s = await _services();
        await s.setReduceTransparencyMode(ReduceTransparencyMode.on);
        return s;
      },
      still: true,
    );
    page(
      'weak-home',
      (_, _) async {},
      performance: PaPerformanceProfile.reduced,
    );
    page(
      'words-home-uk',
      (_, _) async {},
      services: () {
        return _services(locale: const Locale('uk'));
      },
      text: tv ? 1.3 : 2,
    );
    page(
      'words-channel-ru',
      (t, _) async {
        await _push(t, TwitchChannelScreen(channel: channel(t, 'pixelheron')));
      },
      services: () {
        return _services(locale: const Locale('ru'));
      },
      text: tv ? 1.3 : 2,
    );
    page(
      'words-player-ru',
      (t, _) => play(t, live, chats),
      services: () {
        chats.clear();
        return _services(locale: const Locale('ru'), chats: chats);
      },
      text: tv ? 1.3 : 1.6,
    );
    if (name == 'phone') {
      // Large text on the narrowest phones, in the longest words.
      for (final (lang, w) in [
        ('ru', 390.0),
        ('ru', 360.0),
        ('uk', 390.0),
        ('uk', 360.0),
      ]) {
        final at = '$lang-${w.toInt()}';
        page(
          'large-home-$at',
          (_, _) async {},
          services: () => _services(locale: Locale(lang)),
          window: Size(w, 800),
          text: 2,
        );
        page(
          'large-channel-$at',
          (t, _) async => _push(
            t,
            TwitchChannelScreen(
              channel: channel(t, 'pixelheron'),
              initialTab: TwitchChannelTab.clips,
            ),
          ),
          services: () => _services(locale: Locale(lang)),
          window: Size(w, 800),
          text: 2,
        );
        page(
          'large-offline-$at',
          (t, _) => broken(t, live),
          services: () =>
              _services(locale: Locale(lang), source: _Source(fails: true)),
          window: Size(w, 800),
          text: 2,
        );
      }
    }
    if (name == 'desktop') {
      page(
        'narrow-home-ru',
        (_, _) async {},
        services: () => _services(locale: const Locale('ru')),
        window: const Size(700, 800),
      );
      page(
        'narrow-channel-ru',
        (t, _) async =>
            _push(t, TwitchChannelScreen(channel: channel(t, 'pixelheron'))),
        services: () => _services(locale: const Locale('ru')),
        window: const Size(700, 800),
      );
    }
  }
}

// SPDX-License-Identifier: MPL-2.0
//
// TWI-021: Twitch with a TV remote. A live card plays its stream without
// sound after a second of focus and stops when the focus moves on; «вниз»
// in the player opens the information panel (chapters, quality, latency,
// chat, phone); the phone's cards of that panel. Fake usher, proxy and
// engine; no network.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/features/twitch/chat/chat_model.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/notices/in_app_notices.dart';
import 'package:kinolune/notices/notifier.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/twitch/twitch_live_preview.dart';
import 'package:kinolune/screens/twitch/twitch_multiview_screen.dart';
import 'package:kinolune/screens/twitch/twitch_player_screen.dart';
import 'package:kinolune/screens/twitch/twitch_tv_panel.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/trailers/trailer_settings.dart';
import 'package:kinolune/twitch/twitch_models.dart';
import 'package:kinolune/twitch/twitch_native.dart';
import 'package:kinolune/twitch/twitch_service.dart';
import 'package:kinolune/twitch/twitch_watch_host.dart';
import 'package:kinolune/twitch/twitch_watch_remote.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

const _tv = Size(1920, 1080);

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
  _Session(this.variant, this.mode);

  String variant;
  LiveLatencyMode mode;
  bool closed = false;

  @override
  String get playlistUrl => 'http://127.0.0.1:9/token/x.m3u8';

  @override
  LiveTelemetry telemetry() => _Telemetry();

  @override
  void setMode(LiveLatencyMode m) => mode = m;

  @override
  void setVariant(String url) => variant = url;

  @override
  void close() => closed = true;
}

class _Source implements TwitchNativeSource {
  final resolved = <TwitchPlayTarget>[];
  final sessions = <_Session>[];

  @override
  Future<TwitchNativeStream> resolve(TwitchPlayTarget target) async {
    resolved.add(target);
    return TwitchNativeStream(const [
      TwitchQuality(
        id: 'chunked',
        label: '1080p60 (source)',
        url: 'u/1080',
        isSource: true,
        height: 1080,
      ),
      TwitchQuality(id: '720p60', label: '720p60', url: 'u/720', height: 720),
      TwitchQuality(id: '360p30', label: '360p30', url: 'u/360', height: 360),
      TwitchQuality(
        id: 'audio_only',
        label: 'audio_only',
        url: 'u/audio',
        audioOnly: true,
      ),
    ]);
  }

  @override
  TwitchLiveSession startLive(String url, LiveLatencyMode mode) {
    final s = _Session(url, mode);
    sessions.add(s);
    return s;
  }

  @override
  TwitchLiveSession openVod(String url) =>
      _Session(url, LiveLatencyMode.stable);
}

class _H {
  late final AppServices services;
  final source = _Source();
  final engines = <FakePlayerEngine>[];

  FakePlayerEngine engine() {
    final e = FakePlayerEngine(loadedDuration: const Duration(minutes: 245));
    engines.add(e);
    return e;
  }
}

Future<_H> _harness({bool native = true, DeviceSync? sync}) async {
  final h = _H();
  h.services = await twitchServices(
    twitchNative: native,
    sync: sync,
    engineFactory: ({bool video = true}) => h.engine(),
  );
  if (native) {
    registerTwitchMultiview(h.services.twitch, h.source);
    h.services.twitch.nativePlayer = (context, target) => openTwitchNative(
      context,
      target,
      source: h.source,
      engineFactory: (_) => h.engine(),
      chat: (context, login) async => ManualChatFeed(channel: login),
    );
  }
  return h;
}

Future<void> _app(
  WidgetTester t,
  _H h, {
  FormFactor formFactor = FormFactor.tv,
}) async {
  setSurface(t, _tv);
  await t.pumpWidget(
    testApp(h.services, section: Section.twitch, formFactor: formFactor),
  );
  await settle(t);
}

/// Focuses the live card [login].
Future<void> _focus(WidgetTester t, String login) async {
  final card = find.byKey(ValueKey('twitch-live-$login'));
  await t.ensureVisible(card);
  Focus.of(
    t.element(
      find.descendant(of: card, matching: find.byType(TwitchLivePreview)),
    ),
  ).requestFocus();
  await t.pump();
}

Finder _preview(String login) =>
    find.byKey(ValueKey('twitch-live-preview-$login'));

Finder _panel([String part = '']) => find.byKey(
  ValueKey('twitch-tv-panel${part.isEmpty ? '' : '-$part'}'),
);

Future<void> _key(WidgetTester t, LogicalKeyboardKey k) async {
  await t.sendKeyEvent(k);
  await settle(t, 6);
}

Future<TwitchPlayerScreenState> _play(
  WidgetTester t,
  _H h,
  TwitchPlayTarget target,
) async {
  await _app(t, h);
  final context = t.element(find.byType(Scaffold).first);
  // ignore: unawaited_futures
  h.services.twitch.nativePlayer!(context, target);
  await settle(t, 14);
  return t.state<TwitchPlayerScreenState>(find.byType(TwitchPlayerScreen));
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 4);
}

void main() {
  setUpAll(loadAppFonts);

  group('live preview', () {
    testWidgets('a second of focus plays it muted, moving on stops it', (
      t,
    ) async {
      final h = await _harness();
      await _app(t, h);
      final live = (await h.services.twitch.home()).live;
      expect(live.length, greaterThan(1));
      final a = live[0].login, b = live[1].login;
      await _focus(t, a);
      await t.pump(const Duration(milliseconds: 900));
      expect(h.source.resolved, isEmpty);
      await t.pump(const Duration(milliseconds: 200));
      await settle(t, 4);
      expect(h.source.resolved.single.login, a);
      // The small variant, no sound.
      expect(h.source.sessions.single.variant, 'u/360');
      expect(h.engines.single.calls, contains('volume:0.0'));
      // The still frame stays until there is a picture.
      expect(t.widget<AnimatedOpacity>(_preview(a)).opacity, 0);
      h.engines.single.emit(
        (s) => s.copyWith(playing: true, position: const Duration(seconds: 1)),
      );
      await settle(t, 8);
      expect(t.widget<AnimatedOpacity>(_preview(a)).opacity, 1);
      await capture(t, 'twi021-tv-live-preview');

      await _focus(t, b);
      await t.pump();
      expect(_preview(a), findsNothing);
      expect(h.source.sessions.single.closed, isTrue);
      expect(h.engines.single.disposed, isTrue);
      await t.pump(twitchPreviewDelay);
      await settle(t, 4);
      expect(h.source.resolved.last.login, b);
      await _close(t);
      expect(h.engines.every((e) => e.disposed), isTrue);
      expect(h.source.sessions.every((s) => s.closed), isTrue);
    });

    testWidgets('a passing focus starts nothing', (t) async {
      final h = await _harness();
      await _app(t, h);
      final live = (await h.services.twitch.home()).live;
      await _focus(t, live[0].login);
      await t.pump(const Duration(milliseconds: 700));
      await _focus(t, live[1].login);
      await t.pump(const Duration(milliseconds: 700));
      expect(h.source.resolved, isEmpty);
      await _close(t);
    });

    testWidgets('a page over the card stops it', (t) async {
      final h = await _harness();
      await _app(t, h);
      final a = (await h.services.twitch.home()).live[0].login;
      await _focus(t, a);
      await t.pump(twitchPreviewDelay);
      await settle(t, 4);
      expect(h.source.sessions, hasLength(1));
      // ignore: unawaited_futures
      h.services.twitch.nativePlayer!(
        t.element(find.byType(Scaffold).first),
        TwitchPlayTarget.live(a),
      );
      await settle(t, 14);
      expect(h.source.sessions.first.closed, isTrue);
      // Only the player's own stream runs.
      expect(h.source.sessions.where((s) => !s.closed), hasLength(1));
      await _close(t);
    });

    for (final (name, form, native, autoplay) in [
      ('a computer', FormFactor.desktop, true, TrailerAutoplay.always),
      ('the official embed', FormFactor.tv, false, TrailerAutoplay.always),
      ('autoplay off', FormFactor.tv, true, TrailerAutoplay.never),
    ]) {
      testWidgets('not with $name', (t) async {
        final h = await _harness(native: native);
        await TrailerSettings.writeAutoplay(h.services.preferences, autoplay);
        await _app(t, h, formFactor: form);
        await _focus(t, (await h.services.twitch.home()).live[0].login);
        await t.pump(const Duration(seconds: 3));
        await settle(t, 4);
        expect(h.source.resolved, isEmpty);
        expect(h.engines, isEmpty);
        await _close(t);
      });
    }
  });

  group('information panel', () {
    testWidgets('live: down opens it; quality, latency, chat by remote', (
      t,
    ) async {
      final h = await _harness();
      final s = await _play(t, h, const TwitchPlayTarget.live('pixelheron'));
      t.state<PlayerScreenState>(find.byType(PlayerScreen)).osd.hide();
      await settle(t, 3);
      expect(_panel(), findsNothing);
      await _key(t, LogicalKeyboardKey.arrowDown);
      expect(_panel(), findsOneWidget);
      expect(_panel('category'), findsOneWidget);
      expect(_panel('chapter-0'), findsNothing);
      await capture(t, 'twi021-tv-panel-live');

      // Quality has the focus.
      await _key(t, LogicalKeyboardKey.select);
      expect(
        find.byKey(const ValueKey('twitch-quality-dialog')),
        findsOneWidget,
      );
      await t.tap(find.byKey(const ValueKey('twitch-quality-720p60')));
      await settle(t, 8);
      expect(s.quality?.id, '720p60');
      // The new player did not take the remote away from the panel.
      expect(
        FocusManager.instance.primaryFocus!.context!
            .findAncestorWidgetOfExactType<TwitchTvPanel>(),
        isNotNull,
      );
      expect(
        find.descendant(
          of: _panel('quality'),
          matching: find.textContaining('720p60'),
        ),
        findsOneWidget,
      );

      // Nor do its controls when they hide by themselves.
      h.engines.last.emit((s) => s.copyWith(playing: true));
      t.state<PlayerScreenState>(find.byType(PlayerScreen)).osd.show();
      await t.pump(const Duration(seconds: 6));
      await settle(t, 4);
      await _key(t, LogicalKeyboardKey.arrowRight);
      await _key(t, LogicalKeyboardKey.select);
      await t.tap(find.byKey(const ValueKey('twitch-mode-stable')));
      await settle(t, 8);
      expect(s.mode, LiveLatencyMode.stable);

      // The chat is off on a TV at first.
      expect(find.byKey(const ValueKey('twitch-player-chat')), findsNothing);
      await _key(t, LogicalKeyboardKey.arrowRight);
      await _key(t, LogicalKeyboardKey.select);
      expect(find.byKey(const ValueKey('twitch-player-chat')), findsOneWidget);
      expect(_panel(), findsOneWidget);

      await _key(t, LogicalKeyboardKey.escape);
      expect(_panel(), findsNothing);
      expect(find.byType(TwitchPlayerScreen), findsOneWidget);
      await _close(t);
    });

    testWidgets('a VOD: the chapters of its categories', (t) async {
      final h = await _harness();
      await _play(
        t,
        h,
        const TwitchPlayTarget.vod(
          '9101',
          login: 'pixelheron',
          title: 'Campaign day 11',
          chapters: [
            TwitchChapter(
              start: Duration.zero,
              end: Duration(minutes: 20),
              gameId: '509658',
              gameName: 'Just Chatting',
            ),
            TwitchChapter(
              start: Duration(minutes: 20),
              end: Duration(minutes: 245),
              gameId: '1',
              gameName: 'Star Harbor',
            ),
          ],
        ),
      );
      final player = t.state<PlayerScreenState>(find.byType(PlayerScreen));
      // The OSD hidden: down is the next chapter, as before (TWI-014).
      player.osd.hide();
      await settle(t, 3);
      await _key(t, LogicalKeyboardKey.arrowDown);
      expect(_panel(), findsNothing);
      // With the OSD, down goes to the timeline and then opens the panel.
      player.osd.show();
      await settle(t, 3);
      await _key(t, LogicalKeyboardKey.arrowDown);
      if (_panel().evaluate().isEmpty) {
        await _key(t, LogicalKeyboardKey.arrowDown);
      }
      expect(_panel(), findsOneWidget);
      expect(_panel('latency'), findsNothing);
      expect(_panel('reply'), findsNothing);
      await capture(t, 'twi021-tv-panel-vod');
      await t.tap(_panel('chapter-0'));
      await settle(t, 6);
      expect(_panel(), findsNothing);
      expect(h.engines.last.state.value.position, Duration.zero);
      await _close(t);
    });

    testWidgets('«Ответить» and «Показать» go to the phone', (t) async {
      final lan = FakeSyncLan();
      final tvSync = FakeDeviceSync(
        id: 'ktv',
        name: 'Living room TV',
        kind: SyncDeviceKind.tv,
        lan: lan,
      );
      final phoneSync = FakeDeviceSync(
        id: 'kphone',
        name: 'Phone',
        kind: SyncDeviceKind.phone,
        lan: lan,
      );
      await phoneSync.join((await tvSync.invite()).code);
      final phone = TwitchWatchController(phoneSync)..start();
      final links = <({String url, String? kind})>[];
      phone.links.listen((m) => links.add((url: m.url, kind: m.kind)));
      final h = await _harness(sync: tvSync);
      final s = await _play(t, h, const TwitchPlayTarget.live('pixelheron'));
      // ignore: unawaited_futures
      s.openTvPanel(s.context);
      await settle(t, 6);
      await t.tap(_panel('reply'));
      await settle(t, 4);
      expect(_panel('sent'), findsOneWidget);
      await t.tap(_panel('phone'));
      await settle(t, 4);
      expect(links, const [
        (url: 'https://www.twitch.tv/pixelheron', kind: twitchReplyLinkKind),
        (url: 'https://www.twitch.tv/pixelheron', kind: twitchPlayLinkKind),
      ]);
      await _close(t);
      phone.dispose();
      await t.pump(const Duration(minutes: 1));
    });
  });

  testWidgets('the phone cards: reply and play, only for Twitch pages', (
    t,
  ) async {
    final notices = InAppNotices();
    final watch = TwitchWatchController(NoDeviceSync());
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: kLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: TwitchWatchHost(
          controller: watch,
          notifier: LocalNotifier.banners(notices),
          navigatorKey: GlobalKey<NavigatorState>(),
          phone: true,
          tv: false,
          child: const Text('home'),
        ),
      ),
    );
    final l = t.element(find.text('home')).l10n;
    Future<String?> card(String url, String kind) async {
      notices.clear();
      watch.onFrame(
        TwitchWatchFrame(
          action: TwitchWatchAction.link,
          deviceId: 'ktv',
          deviceName: 'TV',
          state: '{"v":1,"url":"$url","kind":"$kind"}',
        ),
      );
      await t.pump();
      return notices.current?.title(l);
    }

    const page = 'https://www.twitch.tv';
    expect(
      await card('$page/pixelheron', 'twitch-reply'),
      l.twitchRemoteReplyNotice('pixelheron'),
    );
    expect(
      await card('$page/videos/9101?t=95s', 'twitch-play'),
      l.twitchRemotePlayNotice('TV'),
    );
    expect(
      await card('https://evil.example/pixelheron', 'twitch-play'),
      l.twitchRemoteLinkNotice('TV'),
    );
    watch.dispose();
  });

  test('the target of a twitch.tv page', () {
    final live = twitchTargetOfUrl('https://www.twitch.tv/PixelHeron')!;
    expect((live.login, live.isLive), ('pixelheron', true));
    final vod = twitchTargetOfUrl('https://www.twitch.tv/videos/9101?t=95s')!;
    expect(vod.videoId, '9101');
    expect(vod.startAt, const Duration(seconds: 95));
    expect(
      twitchTargetOfUrl('https://www.twitch.tv/videos/9101')!.startAt,
      isNull,
    );
    for (final bad in [
      'https://evil.example/pixelheron',
      'https://www.twitch.tv/',
      'https://www.twitch.tv/videos/abc',
      'https://www.twitch.tv/a/b/c',
      'https://www.twitch.tv/a%20b',
    ]) {
      expect(twitchTargetOfUrl(bad), isNull, reason: bad);
    }
  });
}

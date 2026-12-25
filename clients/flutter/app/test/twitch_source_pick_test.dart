// SPDX-License-Identifier: MPL-2.0
//
// TWI-015: where a Twitch VOD plays from in the app. A fake library gives
// the places the core would (a file on the own server in the home
// network, a linked recording, online) and the newest linked position;
// the availability monitor is a fixed list. Checks: the reachable file
// wins over online and opens at the synced position, an unreachable
// server falls back to online with the same position, a recording that
// does not hold the moment is passed over, and the player saves under the
// key of what it plays. No core, no network.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart' show Progress;
import 'package:kinolune/screens/twitch/twitch_play.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/availability.dart';
import 'package:kinolune/twitch/twitch_service.dart';
import 'package:kinolune/twitch/twitch_source_pick.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_library/pa_library.dart'
    show
        LibraryTwitchSources,
        TwitchPlaySource,
        TwitchSourceReach,
        TwitchSourceRoute;
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

const _vod = 'twitch:vod:9101';
const _rec = 'twitch:rec:5501';
const _serverFile = 'http://127.0.0.1:9/stream/7/Twitch/PixelHeron [v9101].mkv';

/// A file of the fake library: on [sourceId] (null: this device).
class _File {
  const _File(this.playKey, this.uri, {this.sourceId, this.offsetMs = 0});

  final String playKey;
  final String uri;
  final String? sourceId;
  final int offsetMs;
}

/// What the core would answer, without the core.
class _SourcesLibrary extends FakeLibrary implements LibraryTwitchSources {
  _SourcesLibrary({this.files = const [], this.online = true, this.resume})
    : super(scanStepDelay: Duration.zero);

  final List<_File> files;
  final bool online;

  /// The newest linked position of [_vod] in its timeline.
  final int? resume;

  final saved = <Progress>[];
  Map<String, TwitchSourceReach>? askedReach;

  @override
  Future<List<TwitchPlaySource>> twitchSources(
    String key, {
    Map<String, TwitchSourceReach> reach = const {},
    DateTime? now,
  }) async {
    askedReach = reach;
    return [
      for (final f in files.where((f) => f.sourceId == null))
        TwitchPlaySource(
          route: TwitchSourceRoute.device,
          playKey: f.playKey,
          offsetMs: f.offsetMs,
          uri: f.uri,
        ),
      for (final f in files)
        if (f.sourceId case final id? when reach.containsKey(id))
          TwitchPlaySource(
            route: TwitchSourceRoute.lan,
            playKey: f.playKey,
            offsetMs: f.offsetMs,
            uri: f.uri,
            sourceId: id,
            onServer: true,
          ),
      if (online)
        const TwitchPlaySource(route: TwitchSourceRoute.online, playKey: _vod),
    ];
  }

  @override
  Future<Progress?> twitchResume(String key) async => resume == null
      ? null
      : Progress(
          itemId: key,
          positionMs: resume!,
          durationMs: 0,
          updatedAt: DateTime(2026, 12, 3),
        );

  @override
  Future<void> saveProgress(Progress progress) async {
    saved.add(progress);
    await super.saveProgress(progress);
  }
}

TargetAvailability _server(Availability status) => TargetAvailability(
  id: 'source:7',
  kind: 'kinolune',
  name: 'Home server',
  status: status,
);

const _onServer = _File(_vod, _serverFile, sourceId: '7');

void main() {
  group('planTwitchPlayback', () {
    Future<TwitchPlayPlan?> plan(
      _SourcesLibrary library, {
      Availability server = Availability.available,
      Duration? startAt,
      bool exact = false,
    }) => planTwitchPlayback(
      library: library,
      availability: FakeAvailability([_server(server)]),
      key: _vod,
      startAt: startAt,
      exact: exact,
    );

    test('the file on the server in the home network wins, at the synced '
        'position', () async {
      final lib = _SourcesLibrary(files: const [_onServer], resume: 3600000);
      final p = (await plan(lib))!;
      expect(p.source.route, TwitchSourceRoute.lan);
      expect(p.source.uri, _serverFile);
      expect(p.startMs, 3600000);
      expect(p.resumed, isTrue);
      expect(lib.askedReach, {'7': TwitchSourceReach.lan});
    });

    test('a file on this device comes before the server', () async {
      final lib = _SourcesLibrary(
        files: const [_File(_vod, '/videos/PixelHeron [v9101].mkv'), _onServer],
        resume: 1000,
      );
      final p = (await plan(lib))!;
      expect(p.source.route, TwitchSourceRoute.device);
      expect(p.startMs, 1000);
    });

    test('a server not probed yet is tried; one that is down is not', () async {
      final lib = _SourcesLibrary(files: const [_onServer], resume: 5000);
      expect(
        (await plan(lib, server: Availability.unknown))!.source.route,
        TwitchSourceRoute.lan,
      );
      for (final down in [
        Availability.unavailable,
        Availability.noNetwork,
        Availability.noAccess,
      ]) {
        final p = (await plan(lib, server: down))!;
        expect(p.source.route, TwitchSourceRoute.online, reason: '$down');
        expect(p.startMs, 5000, reason: '$down');
      }
    });

    test('a linked recording plays the same moment in its timeline', () async {
      // The recording started 2 min before the VOD: position in it =
      // position in the VOD + 120 s.
      final lib = _SourcesLibrary(
        files: const [_File(_rec, '/rec/[s5501].mkv', offsetMs: 120000)],
        resume: 600000,
      );
      final p = (await plan(lib))!;
      expect(p.source.playKey, _rec);
      expect(p.startMs, 720000);
    });

    test('a recording that does not hold the moment is passed over', () async {
      // It started 10 min after the VOD; the moment is at 5 min.
      final lib = _SourcesLibrary(
        files: const [_File(_rec, '/rec/[s5501].mkv', offsetMs: -600000)],
        resume: 300000,
      );
      final p = (await plan(lib))!;
      expect(p.source.route, TwitchSourceRoute.online);
      expect(p.startMs, 300000);
    });

    test('nothing saved: the caller\'s start, moved into the file', () async {
      final lib = _SourcesLibrary(
        files: const [_File(_rec, '/rec/[s5501].mkv', offsetMs: 120000)],
      );
      final p = (await plan(lib, startAt: const Duration(minutes: 42)))!;
      expect(p.resumed, isFalse);
      expect(p.startMs, 42 * 60000 + 120000);
    });

    // TWI-053: from a message of the chat history.
    test('an exact moment wins over the saved position', () async {
      final lib = _SourcesLibrary(files: const [_onServer], resume: 3600000);
      final p = (await plan(
        lib,
        startAt: const Duration(minutes: 5),
        exact: true,
      ))!;
      expect(p.startMs, 300000);
      expect(p.resumed, isFalse);
      // A recording that began later does not hold it.
      final late = _SourcesLibrary(
        files: const [_File(_rec, '/rec/[s5501].mkv', offsetMs: -600000)],
        resume: 3600000,
      );
      final q = (await plan(
        late,
        startAt: const Duration(minutes: 5),
        exact: true,
      ))!;
      expect(q.source.route, TwitchSourceRoute.online);
      expect(q.startMs, 300000);
    });

    test('a file without a stream URL is skipped', () async {
      final lib = _SourcesLibrary(
        files: const [_File(_vod, '', sourceId: '7')],
        resume: 1,
      );
      // The fake gives '' for a missing URL; the real library gives null.
      final noUri = _NoUriLibrary(lib);
      expect((await plan(noUri))!.source.route, TwitchSourceRoute.online);
    });

    test('gone from Twitch and no file: none', () async {
      final lib = _SourcesLibrary(online: false);
      expect(await plan(lib), isNull);
    });

    test('a library without the core knows no places', () async {
      expect(
        await planTwitchPlayback(
          library: FakeLibrary(scanStepDelay: Duration.zero),
          availability: FakeAvailability(),
          key: _vod,
        ),
        isNull,
      );
    });
  });

  group('playTwitch', () {
    Future<(AppServices, List<TwitchPlayTarget>)> services(
      _SourcesLibrary library,
      Availability server,
    ) async {
      final s = await demoServices(
        twitchNative: true,
        library: library,
        availability: FakeAvailability([_server(server)]),
        engineFactory: ({bool video = true}) =>
            FakePlayerEngine(loadedDuration: const Duration(hours: 4)),
      );
      await s.setShowTwitch(true);
      final online = <TwitchPlayTarget>[];
      s.twitch.nativePlayer = (context, target) async => online.add(target);
      return (s, online);
    }

    Future<void> open(WidgetTester t, AppServices s) async {
      await t.pumpWidget(testApp(s, section: Section.twitch));
      await settle(t);
      // ignore: unawaited_futures
      playTwitch(
        t.element(find.byType(Scaffold).first),
        const TwitchPlayTarget.vod(
          '9101',
          login: 'pixelheron',
          title: 'Campaign day 11',
          // The VOD's own (older) progress, as the shelves pass it.
          startAt: Duration(minutes: 5),
        ),
      );
      await settle(t, 8);
    }

    testWidgets('started online on the phone, the TV goes on from the file '
        'on the server', (t) async {
      final lib = _SourcesLibrary(files: const [_onServer], resume: 3600000);
      final (s, online) = await services(lib, Availability.available);
      await open(t, s);
      expect(online, isEmpty);
      final player = t.widget<PlayerScreen>(find.byType(PlayerScreen));
      expect(player.request.uri, _serverFile);
      expect(player.request.itemId, _vod);
      expect(player.request.startPositionMs, 3600000);
      player.onProgress(3601000, 4 * 3600000);
      await settle(t, 2);
      expect(lib.saved.last.itemId, _vod);
      expect(lib.saved.last.positionMs, 3601000);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('the server is down: online, at the synced position', (
      t,
    ) async {
      final lib = _SourcesLibrary(files: const [_onServer], resume: 3600000);
      final (s, online) = await services(lib, Availability.unavailable);
      await open(t, s);
      expect(find.byType(PlayerScreen), findsNothing);
      expect(online.single.videoId, '9101');
      expect(online.single.startAt, const Duration(hours: 1));
      expect(online.single.title, 'Campaign day 11');
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('nothing synced: online from the caller\'s start', (t) async {
      final lib = _SourcesLibrary();
      final (s, online) = await services(lib, Availability.available);
      await open(t, s);
      expect(online.single.startAt, const Duration(minutes: 5));
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('a linked recording saves under its own key', (t) async {
      final lib = _SourcesLibrary(
        files: const [
          _File(_rec, 'http://127.0.0.1:9/stream/7/rec.mkv', sourceId: '7'),
        ],
        resume: 60000,
      );
      final (s, _) = await services(lib, Availability.slow);
      await open(t, s);
      final player = t.widget<PlayerScreen>(find.byType(PlayerScreen));
      expect(player.request.itemId, _rec);
      player.onProgress(61000, 3600000);
      await settle(t, 2);
      expect(lib.saved.last.itemId, _rec);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  });
}

/// [inner] with the URLs of network files taken away (the stream proxy
/// does not run).
class _NoUriLibrary extends _SourcesLibrary {
  _NoUriLibrary(this.inner) : super(resume: inner.resume);

  final _SourcesLibrary inner;

  @override
  Future<List<TwitchPlaySource>> twitchSources(
    String key, {
    Map<String, TwitchSourceReach> reach = const {},
    DateTime? now,
  }) async => [
    for (final s in await inner.twitchSources(key, reach: reach, now: now))
      s.isFile
          ? TwitchPlaySource(
              route: s.route,
              playKey: s.playKey,
              offsetMs: s.offsetMs,
              sourceId: s.sourceId,
            )
          : s,
  ];
}

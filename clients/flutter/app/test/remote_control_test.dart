// SPDX-License-Identifier: MPL-2.0
//
// UI-050: the phone as a remote of the player on a TV or a computer. The
// device that plays tells its title and position and does what the phone
// says; the phone shows a strip above the tabs and the full remote. Only
// for the same profile, and only while something plays.

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/platform/app_links.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/remote/remote_controller.dart';
import 'package:kinolune/remote/remote_island.dart';
import 'package:kinolune/remote/remote_protocol.dart';
import 'package:kinolune/remote/remote_ui.dart';
import 'package:kinolune/screens/playback.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' show PlayerScreen;
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

const _movie = 'movie-harbor-lights';

const _state = RemoteState(
  profile: 'default',
  title: 'Harbor Lights',
  subtitle: '2024',
  positionMs: 600000,
  durationMs: 6000000,
  playing: true,
);

Future<(FakeDeviceSync, FakeDeviceSync)> _pair() async {
  final lan = FakeSyncLan();
  final tv = FakeDeviceSync(
    id: 'ktv',
    name: 'Big TV',
    kind: SyncDeviceKind.tv,
    lan: lan,
  );
  final phone = FakeDeviceSync(
    id: 'kphone',
    name: 'Phone',
    kind: SyncDeviceKind.phone,
    lan: lan,
  );
  await phone.join((await tv.invite()).code);
  return (tv, phone);
}

Future<AppServices> _services(
  FakeDeviceSync sync, [
  FakePlayerEngine? engine,
]) async {
  final s = AppServices(
    library: FakeLibrary.demo(scanStepDelay: Duration.zero),
    secureStore: MemorySecureStore(),
    playerEngineFactory: ({bool video = true}) => engine ?? FakePlayerEngine(),
    sync: sync,
    clock: () => demoNow,
  );
  await s.init();
  return s;
}

Future<void> _tell(FakeDeviceSync tv, RemoteState state) =>
    tv.sendRemote(RemoteFrameKind.state, state.encode());

List<RemoteCommand> _commands(FakeDeviceSync phone) => [
  for (final f in phone.sentRemote)
    if (f.kind == RemoteFrameKind.command) RemoteCommand.decode(f.body)!,
];

/// Takes the app down with its timers.
Future<void> _close(WidgetTester t, AppServices s) async {
  await t.pumpWidget(const SizedBox());
  s.dispose();
  await t.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadAppFonts);

  group('what is said', () {
    test('a state survives the way, a path of a disk does not', () {
      final back = RemoteState.decode(
        const RemoteState(
          profile: 'p',
          title: 'A',
          subtitle: 'B',
          posterUrl: 'https://image.tmdb.org/t/p/w342/a.jpg',
          positionMs: 5,
          durationMs: 9,
          playing: true,
          rate: 1.5,
          volume: 40,
          pad: false,
        ).encode(),
      )!;
      expect((back.profile, back.title, back.subtitle), ('p', 'A', 'B'));
      expect(back.posterUrl, startsWith('https://'));
      expect((back.positionMs, back.durationMs, back.playing), (5, 9, true));
      expect((back.rate, back.volume, back.pad), (1.5, 40, false));
      final local = RemoteState.decode(
        '{"title":"A","profile":"p","pos":1,"poster":"file:///a.jpg"}',
      )!;
      expect(local.posterUrl, isNull);
      for (final bad in ['', '[]', '{}', '{"title":1,"profile":"p","pos":0}']) {
        expect(RemoteState.decode(bad), isNull);
      }
    });

    test('a command of a newer version is ignored', () {
      const seek = RemoteCommand(RemoteButton.seek, ms: 7);
      expect(RemoteCommand.decode(seek.encode()), seek);
      expect(RemoteCommand.decode('{"do":"eject"}'), isNull);
      expect(RemoteCommand.decode('{"do":"seek"}'), isNull);
    });
  });

  group('on the phone', () {
    test('the position runs on, a key shows at once', () async {
      final (tv, phone) = await _pair();
      var now = DateTime(2026, 12, 16, 20);
      final c = RemoteController(phone, clock: () => now)..start();
      await _tell(tv, _state);
      await pumpEventQueue();
      expect(c.players.single.deviceName, 'Big TV');
      now = now.add(const Duration(seconds: 3));
      expect(c['ktv']!.positionAt(now), 603000);

      await c.send('ktv', const RemoteCommand(RemoteButton.pause));
      expect(c['ktv']!.state.playing, isFalse);
      await c.send('ktv', const RemoteCommand(RemoteButton.skip, ms: -700000));
      expect(c['ktv']!.state.positionMs, 0);

      await tv.sendRemote(RemoteFrameKind.ended, '{"v":1}');
      await pumpEventQueue();
      expect(c.players, isEmpty);
      c.dispose();
    });

    test('another profile shows nothing', () async {
      final (tv, phone) = await _pair();
      phone.profile = 'kid';
      final c = RemoteController(phone)..start();
      await _tell(tv, _state);
      await pumpEventQueue();
      expect(c.players, isEmpty);
      c.dispose();
    });

    testWidgets('a silent device goes after 15 s', (t) async {
      final (tv, phone) = await _pair();
      final c = RemoteController(phone)..start();
      await _tell(tv, _state);
      await t.pump();
      await t.pump();
      expect(c.players, hasLength(1));
      await t.pump(const Duration(seconds: 16));
      expect(c.players, isEmpty);
      c.dispose();
    });

    testWidgets('the strip opens the remote, its keys reach the TV', (t) async {
      setSurface(t, const Size(393, 852));
      final (tv, phone) = await _pair();
      final s = await _services(phone);
      await s.startSync();
      await t.pumpWidget(testApp(s, formFactor: FormFactor.phone));
      await settle(t);
      expect(find.byType(RemoteMiniBar), findsNothing);
      await _tell(tv, _state);
      await settle(t, 4);
      expect(find.byType(RemoteMiniBar), findsOneWidget);
      expect(find.text('Playing on Big TV'), findsOneWidget);
      await capture(t, 'remote-strip');

      await t.tap(find.byKey(const ValueKey('remote-mini-play')));
      await t.pump();
      expect(_commands(phone).last.button, RemoteButton.pause);

      await t.tap(find.byKey(const ValueKey('remote-mini-open')));
      await settle(t);
      expect(find.byKey(const ValueKey('remote-screen')), findsOneWidget);
      await capture(t, 'remote-screen');
      for (final (key, button) in [
        ('remote-up', RemoteButton.up),
        ('remote-down', RemoteButton.down),
        ('remote-left', RemoteButton.left),
        ('remote-right', RemoteButton.right),
        ('remote-ok', RemoteButton.ok),
        ('remote-back', RemoteButton.back),
        ('remote-home', RemoteButton.home),
        ('remote-volume-up', RemoteButton.volumeUp),
        ('remote-volume-down', RemoteButton.volumeDown),
        ('remote-play', RemoteButton.play),
      ]) {
        await t.tap(find.byKey(ValueKey(key)));
        await t.pump();
        expect(_commands(phone).last.button, button, reason: key);
        expect(_commands(phone).last.profile, 'default');
      }
      await t.tap(find.byKey(const ValueKey('remote-skip-forward')));
      await t.pump();
      expect(
        _commands(phone).last,
        const RemoteCommand(RemoteButton.skip, ms: 10000),
      );
      expect(phone.sentRemote.last.to, 'ktv');

      // Held: the arrow goes on.
      final before = _commands(phone).length;
      final hold = await t.startGesture(
        t.getCenter(find.byKey(const ValueKey('remote-right'))),
      );
      await t.pump(const Duration(milliseconds: 500));
      await t.pump(const Duration(milliseconds: 400));
      await hold.up();
      await t.pump();
      expect(_commands(phone).length - before, greaterThan(2));

      // The TV stopped: the remote closes itself.
      await tv.sendRemote(RemoteFrameKind.ended, '{"v":1}');
      await settle(t, 4);
      expect(find.byKey(const ValueKey('remote-screen')), findsNothing);
      expect(find.byType(RemoteMiniBar), findsNothing);
      await _close(t, s);
    });

    // BUG-262: a tap on the Dynamic Island.
    group('a link to the remote', () {
      tearDown(AppLinkQueue.instance.reset);
      // The covered pages count: one remote, not two on top of each other.
      final remotes = find.byType(RemoteScreen, skipOffstage: false);

      Future<(FakeDeviceSync, AppServices)> app(WidgetTester t) async {
        setSurface(t, const Size(393, 852));
        final (tv, phone) = await _pair();
        final s = await _services(phone);
        await s.startSync();
        await t.pumpWidget(testApp(s, formFactor: FormFactor.phone));
        await settle(t);
        return (tv, s);
      }

      testWidgets('waits for the TV to speak, opens one remote', (t) async {
        final (tv, s) = await app(t);
        AppLinkQueue.instance.add(const RemoteLink('ktv'));
        await settle(t, 10);
        // Tapped again: nothing seemed to happen.
        AppLinkQueue.instance.add(const RemoteLink('ktv'));
        await settle(t, 20);
        expect(remotes, findsNothing);
        await _tell(tv, _state);
        await settle(t);
        expect(find.byKey(const ValueKey('remote-screen')), findsOneWidget);
        expect(remotes, findsOneWidget);
        // The remote is there already.
        AppLinkQueue.instance.add(const RemoteLink('ktv'));
        await settle(t);
        expect(remotes, findsOneWidget);
        await _close(t, s);
      });

      testWidgets('does not cover what was opened meanwhile', (t) async {
        final (tv, s) = await app(t);
        AppLinkQueue.instance.add(const RemoteLink('ktv'));
        await settle(t, 10);
        final shell = t.element(find.byType(AppShell));
        Navigator.of(shell, rootNavigator: true)
            .push(
              MaterialPageRoute<void>(
                builder: (_) => const Scaffold(key: ValueKey('film')),
              ),
            )
            .ignore();
        await settle(t);
        await _tell(tv, _state);
        await settle(t);
        expect(find.byKey(const ValueKey('film')), findsOneWidget);
        expect(remotes, findsNothing);
        await _close(t, s);
      });

      testWidgets('gives up on a silent TV', (t) async {
        final (tv, s) = await app(t);
        AppLinkQueue.instance.add(const RemoteLink('ktv'));
        await settle(t, 100);
        await _tell(tv, _state);
        await settle(t);
        expect(find.byType(RemoteMiniBar), findsOneWidget);
        expect(remotes, findsNothing);
        expect(AppLinkQueue.instance.pending, isEmpty);
        await _close(t, s);
      });
    });

    test('what was heard before the sleep is no news', () async {
      final (tv, phone) = await _pair();
      var now = DateTime(2026, 12, 16, 20);
      final c = RemoteController(phone, clock: () => now)..start();
      await _tell(tv, _state);
      await pumpEventQueue();
      expect(await c.playing('ktv'), isNotNull);

      now = now.add(const Duration(minutes: 10));
      // The timer of the player stood still as well.
      expect(c['ktv'], isNotNull);
      expect(
        await c.playing('ktv', wait: const Duration(milliseconds: 20)),
        isNull,
      );
      RemotePlayer? player;
      final asked = c.playing('ktv').then((p) => player = p);
      await pumpEventQueue();
      expect(player, isNull);
      await _tell(tv, _state);
      await asked;
      expect(player!.at, now);
      c.dispose();
    });

    testWidgets('swiped away until something else plays', (t) async {
      setSurface(t, const Size(393, 852));
      final (tv, phone) = await _pair();
      final s = await _services(phone);
      await s.startSync();
      await t.pumpWidget(testApp(s, formFactor: FormFactor.phone));
      await settle(t);
      await _tell(tv, _state);
      await settle(t, 4);
      await t.fling(find.byType(RemoteMiniBar), const Offset(300, 0), 1200);
      await settle(t);
      expect(find.byType(RemoteMiniBar), findsNothing);
      await _tell(tv, _state);
      await settle(t, 4);
      expect(find.byType(RemoteMiniBar), findsNothing);
      await _tell(
        tv,
        const RemoteState(
          profile: 'default',
          title: 'Second Film',
          positionMs: 0,
          playing: true,
        ),
      );
      await settle(t, 4);
      expect(find.byType(RemoteMiniBar), findsOneWidget);
      await _close(t, s);
    });

    for (final (name, size, pad) in [
      ('landscape', const Size(852, 393), true),
      ('small', const Size(320, 568), true),
      ('no-pad', const Size(393, 852), false),
    ]) {
      testWidgets('the remote fits: $name', (t) async {
        setSurface(t, size);
        final (tv, phone) = await _pair();
        final s = await _services(phone);
        await s.startSync();
        await t.pumpWidget(testApp(s, formFactor: FormFactor.phone));
        await settle(t);
        await _tell(
          tv,
          RemoteState(
            profile: 'default',
            title: 'A long title that does not fit into one line of a phone',
            subtitle: 'S1 · E2  And the name of an episode is long as well',
            positionMs: 1,
            durationMs: 6000000,
            playing: false,
            pad: pad,
          ),
        );
        await settle(t, 4);
        openRemote(t.element(find.byType(Scaffold).first), s.remote, 'ktv');
        await settle(t);
        expect(t.takeException(), isNull);
        expect(
          find.byKey(const ValueKey('remote-ok')),
          pad ? findsOneWidget : findsNothing,
        );
        await capture(t, 'remote-$name');
        await _close(t, s);
      });
    }
  });

  group('the Dynamic Island', () {
    const channel = MethodChannel('test/remote_island');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<MethodCall> calls;

    setUp(() {
      calls = [];
      messenger.setMockMethodCallHandler(channel, (c) async {
        calls.add(c);
        return null;
      });
    });

    Future<Object?> key(String name) async {
      final answer = await messenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('key', {'device': 'ktv', 'key': name}),
        ),
        null,
      );
      return const StandardMethodCodec().decodeEnvelope(answer!);
    }

    test('shows what plays, not every report, and goes with it', () async {
      final (tv, phone) = await _pair();
      var now = DateTime(2026, 12, 16, 20);
      final c = RemoteController(phone, clock: () => now)..start();
      final island = RemoteIsland(
        c,
        channel: channel,
        supported: true,
        poster: (_) async => Uint8List.fromList([1, 2]),
      )..start();
      await _tell(tv, _state);
      await pumpEventQueue();
      expect(calls.map((c) => c.method), ['end', 'show']);
      expect(calls.last.arguments, containsPair('title', 'Harbor Lights'));
      expect(calls.last.arguments, containsPair('name', 'Big TV'));
      // Five seconds later, five seconds further: nothing new.
      now = now.add(const Duration(seconds: 5));
      await _tell(tv, _state.copyWith(positionMs: 605000));
      await pumpEventQueue();
      expect(calls, hasLength(2));
      await _tell(tv, _state.copyWith(playing: false));
      await pumpEventQueue();
      expect(calls.last.arguments, containsPair('playing', false));
      await tv.sendRemote(RemoteFrameKind.ended, '{"v":1}');
      await pumpEventQueue();
      expect(calls.last.method, 'end');
      island.dispose();
      c.dispose();
    });

    test('the panel of a Mac: another device, the timeline, off', () async {
      final (tv, phone) = await _pair();
      final c = RemoteController(phone)..start();
      final island = RemoteIsland(c, channel: channel, supported: true)
        ..labels = {'ok': 'OK'}
        ..start();
      await _tell(tv, _state);
      phone.receiveRemote(
        RemoteControlFrame(
          kind: RemoteFrameKind.state,
          deviceId: 'kpc',
          deviceName: 'PC',
          body: _state.encode(),
        ),
      );
      await pumpEventQueue();
      // The latest to start is on the panel, the other one in its menu.
      expect(calls.last.arguments, containsPair('device', 'kpc'));
      expect(
        calls.last.arguments,
        containsPair('others', [
          {'id': 'ktv', 'name': 'Big TV'},
        ]),
      );
      expect(calls.last.arguments, containsPair('labels', {'ok': 'OK'}));
      Future<void> send(MethodCall call) => messenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(call),
        null,
      );
      await send(const MethodCall('select', {'device': 'ktv'}));
      await pumpEventQueue();
      expect(calls.last.arguments, containsPair('device', 'ktv'));
      tv.events.listen((e) => _tell(tv, _state));
      await send(
        const MethodCall('key', {'device': 'ktv', 'key': 'seek', 'ms': 5000}),
      );
      expect(
        _commands(phone).last,
        const RemoteCommand(RemoteButton.seek, ms: 5000),
      );
      island.enabled = false;
      await pumpEventQueue();
      expect(calls.last.method, 'end');
      island.dispose();
      c.dispose();
    });

    // BUG-267: the Lock Screen is outside App Lock.
    test('with a lock it names the device, not the film', () async {
      final (tv, phone) = await _pair();
      final c = RemoteController(phone)..start();
      final open = ValueNotifier(false);
      final posters = <String>[];
      final island = RemoteIsland(
        c,
        channel: channel,
        supported: true,
        poster: (url) async {
          posters.add(url);
          return Uint8List.fromList([1, 2]);
        },
        mayShowTitle: () => open.value,
        privacy: open,
      )..start();
      await _tell(
        tv,
        const RemoteState(
          profile: 'default',
          title: 'Harbor Lights',
          subtitle: '2024',
          posterUrl: 'https://img.example/p.jpg',
          positionMs: 600000,
          durationMs: 6000000,
          playing: true,
        ),
      );
      await pumpEventQueue();
      expect(calls.last.method, 'show');
      expect(calls.last.arguments, containsPair('title', 'Big TV'));
      expect(calls.last.arguments, containsPair('subtitle', null));
      expect(calls.last.arguments, containsPair('art', null));
      expect(calls.last.arguments, containsPair('playing', true));
      expect(posters, isEmpty);

      // The lock is taken off, then set again while the island is out.
      open.value = true;
      await pumpEventQueue();
      expect(calls.last.arguments, containsPair('title', 'Harbor Lights'));
      expect(calls.last.arguments, containsPair('art', isNotNull));
      open.value = false;
      await pumpEventQueue();
      expect(calls.last.arguments, containsPair('title', 'Big TV'));
      expect(calls.last.arguments, containsPair('art', null));
      island.dispose();
      c.dispose();
    });

    testWidgets('silence of a sleeping phone does not end it', (t) async {
      final (tv, phone) = await _pair();
      final c = RemoteController(phone)..start();
      var asleep = true;
      final island = RemoteIsland(
        c,
        channel: channel,
        supported: true,
        asleep: () => asleep,
      )..start();
      await _tell(tv, _state);
      await t.pump();
      await t.pump();
      await t.pump(const Duration(minutes: 10));
      expect(c.players, isEmpty);
      expect(calls.last.method, 'show');
      // Awake, and the TV still says nothing.
      asleep = false;
      island.onWake();
      await t.pump(const Duration(seconds: 9));
      expect(calls.last.method, 'end');
      // Told that it ended: at once, asleep or not.
      await _tell(tv, _state);
      await t.pump();
      await t.pump();
      expect(calls.last.method, 'show');
      asleep = true;
      await tv.sendRemote(RemoteFrameKind.ended, '{"v":1}');
      await t.pump();
      await t.pump();
      expect(calls.last.method, 'end');
      island.dispose();
      c.dispose();
    });

    test('a key wakes the sync and goes until the TV answers', () async {
      final (tv, phone) = await _pair();
      var now = DateTime(2026, 12, 16, 20);
      final c = RemoteController(phone, clock: () => now)..start();
      final island = RemoteIsland(c, channel: channel, supported: true)
        ..start();
      await _tell(tv, _state);
      await pumpEventQueue();
      // The phone slept.
      now = now.add(const Duration(minutes: 10));
      final heard = <RemoteCommand>[];
      tv.events.listen((e) async {
        heard.add(RemoteCommand.decode(e.remote!.body)!);
        // The first one is lost on the way.
        if (heard.length == 2) await _tell(tv, _state);
      });
      expect(await key('skip-back'), isTrue);
      expect(phone.reconnects, 1);
      expect(heard, hasLength(2));
      expect(heard.first, const RemoteCommand(RemoteButton.skip, ms: -10000));
      expect(heard.first.id, isNotNull);
      expect(heard.last.id, heard.first.id);
      expect(await key('eject'), isFalse);
      expect(await key('seek'), isFalse);
      island.dispose();
      c.dispose();
    });
  });

  testWidgets('the keys have names for a screen reader', (t) async {
    final handle = t.ensureSemantics();
    setSurface(t, const Size(393, 852));
    final (tv, phone) = await _pair();
    final s = await _services(phone);
    await s.startSync();
    await t.pumpWidget(testApp(s, formFactor: FormFactor.phone));
    await settle(t);
    await _tell(tv, _state);
    await settle(t, 4);
    openRemote(t.element(find.byType(Scaffold).first), s.remote, 'ktv');
    await settle(t);
    for (final name in ['Up', 'Down', 'Left', 'Right', 'OK', 'Volume up']) {
      final node = t.getSemantics(find.bySemanticsLabel(name));
      expect(
        node.getSemanticsData().hasAction(SemanticsAction.tap),
        isTrue,
        reason: name,
      );
    }
    handle.dispose();
    await _close(t, s);
  });

  group('on the device that plays', () {
    Future<(AppServices, FakeDeviceSync, FakeDeviceSync, FakePlayerEngine)>
    playing(WidgetTester t, {FormFactor formFactor = FormFactor.tv}) async {
      setSurface(t, const Size(1280, 720));
      final (tv, phone) = await _pair();
      final engine = FakePlayerEngine(
        loadedDuration: const Duration(minutes: 100),
      );
      final s = await _services(tv, engine);
      await s.startSync();
      await t.pumpWidget(testApp(s, formFactor: formFactor));
      await settle(t);
      final item = (await s.library.item(_movie))!;
      playVideo(t.element(find.byType(Scaffold).first), item);
      await settle(t);
      expect(find.byType(PlayerScreen), findsOneWidget);
      return (s, tv, phone, engine);
    }

    Future<void> press(
      WidgetTester t,
      FakeDeviceSync phone,
      RemoteCommand c, {
      String profile = 'default',
    }) async {
      await phone.sendRemote(
        RemoteFrameKind.command,
        c.by(profile).encode(),
        to: 'ktv',
      );
      await settle(t, 4);
    }

    testWidgets('tells what plays, does what the phone says', (t) async {
      final (s, tv, phone, engine) = await playing(t);
      final told = RemoteState.decode(tv.sentRemote.last.body)!;
      expect(told.title, 'Harbor Lights');
      expect(told.playing, isTrue);
      expect(told.durationMs, 6000000);

      await press(t, phone, const RemoteCommand(RemoteButton.pause));
      expect(engine.state.value.playing, isFalse);
      expect(RemoteState.decode(tv.sentRemote.last.body)!.playing, isFalse);
      await press(t, phone, const RemoteCommand(RemoteButton.play));
      expect(engine.state.value.playing, isTrue);
      await press(t, phone, const RemoteCommand(RemoteButton.seek, ms: 90000));
      expect(engine.state.value.position, const Duration(seconds: 90));
      expect(RemoteState.decode(tv.sentRemote.last.body)!.positionMs, 90000);
      await press(t, phone, const RemoteCommand(RemoteButton.skip, ms: -10000));
      expect(engine.state.value.position, const Duration(seconds: 80));
      await press(t, phone, const RemoteCommand(RemoteButton.volumeDown));
      expect(engine.state.value.volume, 95);

      // «Домой»: the player closes and the phone hears it.
      await press(t, phone, const RemoteCommand(RemoteButton.home));
      await settle(t);
      expect(find.byType(PlayerScreen), findsNothing);
      expect(tv.sentRemote.last.kind, RemoteFrameKind.ended);
      await _close(t, s);
    });

    testWidgets('the arrows and OK are those of the TV remote', (t) async {
      final (s, _, phone, _) = await playing(t);
      await press(t, phone, const RemoteCommand(RemoteButton.down));
      final first = FocusManager.instance.primaryFocus;
      await press(t, phone, const RemoteCommand(RemoteButton.up));
      expect(FocusManager.instance.primaryFocus, isNot(first));
      for (var i = 0; i < 3; i++) {
        await press(t, phone, const RemoteCommand(RemoteButton.back));
      }
      await settle(t);
      expect(find.byType(PlayerScreen), findsNothing);
      await _close(t, s);
    });

    testWidgets('a key sent twice is done once, both are answered', (t) async {
      final (s, tv, phone, engine) = await playing(t);
      const skip = RemoteCommand(RemoteButton.skip, ms: 10000);
      final body = skip.by('default', id: 'k1').encode();
      final at = engine.state.value.position;
      final told = tv.sentRemote.length;
      for (var i = 0; i < 2; i++) {
        await phone.sendRemote(RemoteFrameKind.command, body, to: 'ktv');
        await t.pump(const Duration(milliseconds: 10));
      }
      expect(engine.state.value.position - at, const Duration(seconds: 10));
      expect(tv.sentRemote.length - told, greaterThanOrEqualTo(2));
      await _close(t, s);
    });

    testWidgets('not for another profile, not when it is off', (t) async {
      final (s, tv, phone, engine) = await playing(t);
      const pause = RemoteCommand(RemoteButton.pause);
      await press(t, phone, pause, profile: 'kid');
      expect(engine.state.value.playing, isTrue);
      await s.setRemoteAllowed(false);
      await settle(t, 4);
      expect(tv.sentRemote.last.kind, RemoteFrameKind.ended);
      await press(t, phone, pause);
      expect(engine.state.value.playing, isTrue);
      await _close(t, s);
    });

    testWidgets('a phone that plays is not controlled', (t) async {
      final (s, tv, _, _) = await playing(t, formFactor: FormFactor.phone);
      expect(tv.sentRemote, isEmpty);
      await _close(t, s);
    });
  });
}

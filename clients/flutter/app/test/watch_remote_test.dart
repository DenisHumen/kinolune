// SPDX-License-Identifier: MPL-2.0
//
// EXT-002: the remote on an Apple Watch: what the watch is told, what its
// keys do, and «play it there» between two devices of the family.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/remote/remote_controller.dart';
import 'package:kinolune/remote/remote_protocol.dart';
import 'package:kinolune/remote/remote_target.dart';
import 'package:kinolune/remote/watch_remote.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/sync/handoff.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' show PlayerScreen;
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

const _movie = 'movie-harbor-lights';

const _state = RemoteState(
  profile: 'default',
  title: 'Harbor Lights',
  positionMs: 600000,
  durationMs: 6000000,
  playing: true,
  volume: 50,
  next: true,
);

/// A TV, a computer and the phone of one family. The fakes that joined know
/// only those before them; the one that invited knows all.
Future<(FakeDeviceSync, FakeDeviceSync, FakeDeviceSync)> _family({
  bool tvInvites = false,
}) async {
  final lan = FakeSyncLan();
  FakeDeviceSync device(String id, String name, SyncDeviceKind kind) =>
      FakeDeviceSync(id: id, name: name, kind: kind, lan: lan);
  final tv = device('ktv', 'Big TV', SyncDeviceKind.tv);
  final pc = device('kpc', 'Desk', SyncDeviceKind.desktop);
  final phone = device('kphone', 'Phone', SyncDeviceKind.phone);
  final host = tvInvites ? tv : phone;
  for (final d in [pc, tvInvites ? phone : tv]) {
    await d.join((await host.invite()).code);
  }
  return (tv, pc, phone);
}

Future<void> _tell(FakeDeviceSync from, RemoteState state) =>
    from.sendRemote(RemoteFrameKind.state, state.encode());

/// As mpv: the new volume is reported a moment after it was set.
class _SlowVolume extends FakePlayerEngine {
  double asked = 100;

  @override
  Future<void> setVolume(double volume) async {
    asked = volume;
    Timer(
      const Duration(milliseconds: 50),
      () => emit((s) => s.copyWith(volume: volume)),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadAppFonts);

  test('the new words survive the way', () {
    expect(RemoteState.decode(_state.encode())!.next, isTrue);
    expect(_state.copyWith(playing: false).next, isTrue);
    const take = RemoteCommand(RemoteButton.take, from: 'kpc');
    expect(RemoteCommand.decode(take.by('default').encode()), take);
    // Without a device there is nothing to take.
    expect(
      RemoteCommand.decode(
        const RemoteCommand(RemoteButton.take).by('default').encode(),
      ),
      isNull,
    );
  });

  group('the channel of the watch', () {
    const channel = MethodChannel('test/watch_remote');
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

    Future<Object?> ask(String method, [Map<String, Object?>? args]) async {
      final answer = await messenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
        null,
      );
      return const StandardMethodCodec().decodeEnvelope(answer!);
    }

    Map<Object?, Object?> shown() =>
        calls.lastWhere((c) => c.method == 'show').arguments
            as Map<Object?, Object?>;

    (RemoteController, WatchRemote) start(
      FakeDeviceSync phone, {
      bool asleep = false,
      ValueNotifier<bool>? open,
    }) {
      final c = RemoteController(phone)..start();
      final watch = WatchRemote(
        c,
        channel: channel,
        asleep: () => asleep,
        supported: true,
        mayShowTitle: open == null ? null : () => open.value,
        privacy: open,
      )..start();
      return (c, watch);
    }

    test('what plays, its volume and the devices it could play on', () async {
      final (tv, _, phone) = await _family();
      final (c, watch) = start(phone);
      await pumpEventQueue();
      expect(calls.first.method, 'ready');
      expect(shown(), {'idle': true});
      await _tell(tv, _state);
      await pumpEventQueue();
      expect(shown(), containsPair('device', 'ktv'));
      expect(shown(), containsPair('title', 'Harbor Lights'));
      expect(shown(), containsPair('volume', 50));
      expect(shown(), containsPair('next', true));
      final devices = (shown()['devices']! as List).cast<Map>();
      expect(
        {for (final d in devices) d['id']: d['plays']},
        {'ktv': true, 'kpc': false},
        reason: 'no phones: they are remotes',
      );
      final before = calls.length;
      await _tell(tv, _state);
      await pumpEventQueue();
      expect(calls, hasLength(before), reason: 'the same is no news');
      await _tell(tv, _state.copyWith(positionMs: 900000));
      await pumpEventQueue();
      expect(shown(), containsPair('durMs', 6000000));
      expect(shown()['posMs'], greaterThanOrEqualTo(900000));
      await tv.sendRemote(RemoteFrameKind.ended, '{"v":1}');
      await pumpEventQueue();
      expect(shown(), {'idle': true});
      watch.dispose();
      c.dispose();
    });

    test('App Lock hides the title, the keys work', () async {
      final (tv, _, phone) = await _family();
      final open = ValueNotifier(true);
      final (c, watch) = start(phone, open: open);
      await _tell(tv, _state);
      await pumpEventQueue();
      expect(shown(), containsPair('title', 'Harbor Lights'));
      open.value = false;
      await pumpEventQueue();
      expect(shown()['title'], shown()['name']);
      expect(shown()['name'], isNotEmpty);
      expect(shown()['subtitle'], isNull);
      expect('${calls.last.arguments}', isNot(contains('Harbor Lights')));
      tv.events.listen((e) async {
        if (e.remote?.kind != RemoteFrameKind.command) return;
        await _tell(tv, _state);
      });
      expect(await ask('key', {'device': 'ktv', 'key': 'pause'}), isTrue);
      watch.dispose();
      c.dispose();
      open.dispose();
    });

    test('a key and the steps of the crown', () async {
      final (tv, _, phone) = await _family();
      final (c, watch) = start(phone);
      await _tell(tv, _state);
      await pumpEventQueue();
      final heard = <RemoteCommand>[];
      tv.events.listen((e) async {
        final f = e.remote;
        if (f?.kind != RemoteFrameKind.command) return;
        heard.add(RemoteCommand.decode(f!.body)!);
        await _tell(tv, _state);
      });
      expect(await ask('key', {'device': 'ktv', 'key': 'next'}), isTrue);
      expect(heard.single, const RemoteCommand(RemoteButton.next));
      heard.clear();
      expect(
        await ask('key', {'device': 'ktv', 'key': 'volumeUp', 'times': 3}),
        isTrue,
      );
      await pumpEventQueue();
      expect(heard, List.filled(3, const RemoteCommand(RemoteButton.volumeUp)));
      // Not of the family, not a key.
      expect(await ask('key', {'device': 'kx', 'key': 'play'}), isFalse);
      expect(await ask('key', {'device': 'ktv', 'key': 'eject'}), isFalse);
      watch.dispose();
      c.dispose();
    });

    test('the player of the iPhone itself, with the app away', () async {
      final (_, _, phone) = await _family();
      final (c, watch) = start(phone, asleep: true);
      final handoff = HandoffController(phone);
      final engine = _SlowVolume();
      handoff.engineFactory(({bool video = true}) => engine)();
      handoff.begin(_movie, 0);
      engine.emit((s) => s.copyWith(playing: true));
      final target = RemoteTarget(
        sync: phone,
        handoff: handoff,
        describe: (_) async =>
            (title: 'Harbor Lights', subtitle: null, poster: null),
        navigator: GlobalKey<NavigatorState>(),
        goHome: () {},
        allowed: ValueNotifier(true),
        open: (_, _) async => false,
        announce: false,
      )..start();
      watch.phone = target;
      await pumpEventQueue();
      expect(shown(), containsPair('device', 'kphone'));
      expect(await ask('refresh'), isTrue);
      expect(phone.reconnects, 0, reason: 'it plays, so iOS kept it awake');
      expect(
        await ask('key', {'device': 'kphone', 'key': 'volumeDown', 'times': 3}),
        isTrue,
      );
      expect(engine.asked, 85, reason: 'each step counts');
      expect(phone.sentRemote, isEmpty, reason: 'the family hears nothing');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(shown(), containsPair('volume', 85));
      watch
        ..phone = null
        ..dispose();
      target.dispose();
      handoff
        ..end()
        ..dispose();
      c.dispose();
    });

    test('a free device takes the title, the old one pauses', () async {
      final (tv, pc, phone) = await _family();
      final (c, watch) = start(phone);
      await _tell(tv, _state);
      await pumpEventQueue();
      final paused = <RemoteCommand>[];
      tv.events.listen((e) async {
        final f = e.remote;
        if (f?.kind != RemoteFrameKind.command) return;
        paused.add(RemoteCommand.decode(f!.body)!);
        await _tell(tv, _state.copyWith(playing: false));
      });
      var willing = false;
      pc.events.listen((e) async {
        final f = e.remote;
        if (f?.kind != RemoteFrameKind.command) return;
        expect(
          RemoteCommand.decode(f!.body),
          const RemoteCommand(RemoteButton.take, from: 'ktv'),
        );
        if (willing) return _tell(pc, _state);
        await pc.sendRemote(RemoteFrameKind.ended, '{"v":1}', to: 'kphone');
      });
      // It says «no»: everything stays.
      expect(await ask('select', {'device': 'kpc'}), isFalse);
      expect(paused, isEmpty);
      expect(shown(), containsPair('device', 'ktv'));
      willing = true;
      expect(await ask('select', {'device': 'kpc'}), isTrue);
      await pumpEventQueue();
      expect(paused, [const RemoteCommand(RemoteButton.pause)]);
      expect(shown(), containsPair('device', 'kpc'));
      // The first one still has its player open: only the remote moves.
      expect(await ask('select', {'device': 'ktv'}), isTrue);
      expect(shown(), containsPair('device', 'ktv'));
      expect(await ask('select', {'device': 'kx'}), isFalse);
      watch.dispose();
      c.dispose();
    });
  });

  test('a state of another profile is no «yes»', () async {
    final (tv, pc, phone) = await _family();
    final c = RemoteController(phone)..start();
    var profile = 'kids';
    pc.events.listen((e) async {
      if (e.remote?.kind == RemoteFrameKind.command) {
        await _tell(pc, _state.of(profile));
      }
    });
    Future<bool> ask() => c.askToTake(
      pc.id,
      from: tv.id,
      tries: 1,
      wait: const Duration(milliseconds: 50),
    );
    expect(await ask(), isFalse);
    profile = 'default';
    expect(await ask(), isTrue);
    c.dispose();
  });

  group('a TV with nothing open', () {
    Future<(AppServices, FakeDeviceSync, FakeDeviceSync, FakeDeviceSync)> tv(
      WidgetTester t,
    ) async {
      setSurface(t, const Size(1280, 720));
      final (tv, pc, phone) = await _family(tvInvites: true);
      final s = AppServices(
        library: FakeLibrary.demo(scanStepDelay: Duration.zero),
        secureStore: MemorySecureStore(),
        playerEngineFactory: ({bool video = true}) =>
            FakePlayerEngine(loadedDuration: const Duration(minutes: 100)),
        sync: tv,
        clock: () => demoNow,
      );
      await s.init();
      await s.startSync();
      await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
      await settle(t);
      return (s, tv, pc, phone);
    }

    Future<void> take(WidgetTester t, FakeDeviceSync phone) async {
      await phone.sendRemote(
        RemoteFrameKind.command,
        const RemoteCommand(
          RemoteButton.take,
          from: 'kpc',
        ).by('default', id: 'k${phone.sentRemote.length}').encode(),
        to: 'ktv',
      );
      await t.pump(const Duration(seconds: 2));
      await settle(t);
    }

    Future<void> close(WidgetTester t, AppServices s) async {
      await t.pumpWidget(const SizedBox());
      s.dispose();
      await t.pump();
    }

    testWidgets('plays what the computer plays', (t) async {
      final (s, tvSync, pc, phone) = await tv(t);
      await pc.heartbeat(
        _movie,
        positionMs: 600000,
        durationMs: 6000000,
        state: SyncPlayState.playing,
      );
      await take(t, phone);
      expect(find.byType(PlayerScreen), findsOneWidget);
      final told = tvSync.sentRemote.last;
      expect(told.kind, RemoteFrameKind.state);
      expect(RemoteState.decode(told.body)!.title, 'Harbor Lights');
      await close(t, s);
    });

    testWidgets('says no when it cannot', (t) async {
      final (s, tvSync, _, phone) = await tv(t);
      // The computer plays nothing.
      await take(t, phone);
      expect(find.byType(PlayerScreen), findsNothing);
      expect(tvSync.sentRemote.single.kind, RemoteFrameKind.ended);
      // Switched off in Settings: silence, as for every key.
      await s.setRemoteAllowed(false);
      await take(t, phone);
      expect(tvSync.sentRemote, hasLength(1));
      await close(t, s);
    });
  });
}

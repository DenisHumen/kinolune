// SPDX-License-Identifier: MPL-2.0
//
// EXT-002: the remote on an Apple Watch: what the watch is told, what its
// keys do, and «play it there» between two devices of the family.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/remote/remote_controller.dart';
import 'package:kinolune/remote/remote_protocol.dart';
import 'package:kinolune/remote/remote_target.dart';
import 'package:kinolune/remote/watch_library.dart';
import 'package:kinolune/remote/watch_remote.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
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

/// A family whose sync hangs: no network rights, a damaged key.
class _Stuck extends FakeDeviceSync {
  _Stuck() : super(id: 'kphone', name: 'Phone', kind: SyncDeviceKind.phone);

  @override
  Future<bool> start() => Completer<bool>().future;
}

/// The device started on last can be neither written nor read.
class _FullDisk extends MemoryPreferences {
  @override
  Future<String?> read(String key) => key == Preferences.watchLastDevice
      ? Future.error(StateError('damaged'))
      : super.read(key);

  @override
  Future<void> write(String key, String? value) =>
      key == Preferences.watchLastDevice
      ? Future.error(StateError('no space'))
      : super.write(key, value);
}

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
      );
      watch
        ..start()
        ..familyStarted();
      return (c, watch);
    }

    test('what plays, its volume and the devices it could play on', () async {
      final (tv, _, phone) = await _family();
      final (c, watch) = start(phone);
      await pumpEventQueue();
      expect(calls.single.method, 'ready', reason: 'it is not known yet');
      const free = {
        'idle': true,
        'devices': [
          {'id': 'ktv', 'name': 'Big TV', 'kind': 'tv', 'plays': false},
          {'id': 'kpc', 'name': 'Desk', 'kind': 'desktop', 'plays': false},
        ],
      };
      expect(await ask('refresh'), isTrue);
      await pumpEventQueue();
      expect(shown(), free);
      await _tell(tv, _state);
      await pumpEventQueue();
      expect(shown(), containsPair('device', 'ktv'));
      expect(shown(), containsPair('title', 'Harbor Lights'));
      expect(shown(), containsPair('volume', 50));
      expect(shown(), containsPair('next', true));
      expect(shown(), isNot(contains('subtitle')), reason: 'no nulls');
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
      expect(shown(), free);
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
        open: (_, {positionMs, required wanted}) async => RemoteNo.failed,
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

    group('with the library (EXT-005)', () {
      const film = 'movie-harbor-lights', other = 'movie-low-tide';

      late AppServices s;
      late MemoryPreferences prefs;
      late RemoteController remote;
      late WatchRemote watch;
      var asleep = false;

      Future<void> open(
        FakeDeviceSync phone, {
        bool ready = true,
        FakeProfiles? profiles,
        MemoryPreferences? preferences,
      }) async {
        prefs = (preferences ?? MemoryPreferences())
          ..values[Preferences.profilesPickerOnStart] = 'false';
        s = await demoServices(
          sync: phone,
          preferences: prefs,
          profiles: profiles,
        );
        remote = RemoteController(phone)..start();
        watch = WatchRemote(
          remote,
          channel: channel,
          asleep: () => asleep,
          supported: true,
        );
        watch
          ..library = WatchLibrary(s)
          ..start();
        if (ready) watch.familyStarted();
        await pumpEventQueue();
        // A test may open twice: each time takes down its own.
        final (w, r, services) = (watch, remote, s);
        addTearDown(() {
          w.dispose();
          r.dispose();
          services.dispose();
        });
      }

      setUp(() => asleep = false);

      Future<Map<Object?, Object?>> start(
        String id, {
        String device = 'ktv',
        String attempt = 'try-1',
        int leftMs = 22000,
      }) async => await ask('start', {
        'id': id,
        'device': device,
        'try': attempt,
        'leftMs': leftMs,
      }) as Map<Object?, Object?>;

      /// [device] answers each question to open a title with [say].
      List<RemoteCommand> hears(
        FakeDeviceSync device, [
        Future<void> Function(
          RemoteCommand c,
          Future<void> Function(RemoteAnswerAt at, [RemoteNo? why]) answer,
        )?
        say,
      ]) {
        final heard = <RemoteCommand>[];
        final sub = device.events.listen((e) async {
          final f = e.remote;
          if (f?.kind != RemoteFrameKind.command) return;
          final c = RemoteCommand.decode(f!.body);
          if (c?.button != RemoteButton.open) return;
          heard.add(c!);
          await say?.call(
            c,
            (at, [why]) => device.sendRemote(
              RemoteFrameKind.command,
              RemoteAnswer(c.id!, at, why: why).encode(id: 'a${heard.length}'),
              to: 'kphone',
            ),
          );
        });
        addTearDown(sub.cancel);
        return heard;
      }

      List<Map<Object?, Object?>> shows() => [
        for (final c in calls)
          if (c.method == 'show') c.arguments as Map<Object?, Object?>,
      ];

      test('a cold start for the library does not say «idle»', () async {
        final (_, _, phone) = await _family();
        asleep = true;
        await open(phone, ready: false);
        final home = await ask('home') as Map;
        expect(home['ok'], isTrue);
        watch.familyStarted();
        await pumpEventQueue();
        expect(shows(), [
          {'unknown': true, 'keep': true, 'locked': false},
        ]);
        expect(await ask('refresh'), isTrue);
        await pumpEventQueue();
        expect(shown(), containsPair('idle', true));
        expect(shown(), containsPair('keep', true));
      });

      test('in front, silence is an answer after a while', () async {
        final (_, _, phone) = await _family();
        await open(phone);
        expect(shown(), containsPair('unknown', true));
        await Future<void>.delayed(
          WatchRemote.settleTime + const Duration(milliseconds: 1500),
        );
        expect(shown(), containsPair('idle', true));
      });

      test('a sync that never starts blocks only what needs it', () async {
        await open(_Stuck(), ready: false);
        expect((await ask('home') as Map)['ok'], isTrue);
        final since = Stopwatch()..start();
        expect(await start(film, leftMs: 2000), {
          'ok': false,
          'no': 'starting',
        });
        expect(await ask('devices', {'leftMs': 1500}), {
          'ok': false,
          'no': 'starting',
        });
        expect(await ask('refresh', {'leftMs': 1500}), isFalse);
        expect(since.elapsedMilliseconds, lessThan(5000));
        expect(shows().where((c) => c.containsKey('idle')), isEmpty);
      });

      test('the lock is told at once, with no player and no family', () async {
        final (_, _, phone) = await _family();
        await open(phone, ready: false, profiles: FakeProfiles.demo());
        final c = s.profileControl;
        await c.switchTo(c.all.firstWhere((p) => p.syncId == 'p-sam'));
        await pumpEventQueue();
        final sam = shown()['scope'];
        expect(shown(), {
          'unknown': true,
          'scope': sam,
          'keep': true,
          'locked': false,
        });
        expect(shows().first['scope'], isNot(sam), reason: 'another profile');
        await c.setAppLock(true);
        c.onBackground();
        await pumpEventQueue();
        expect(shown(), containsPair('keep', false));
        expect(shown(), containsPair('locked', true));
        final before = calls.length;
        c.onBackground();
        await pumpEventQueue();
        expect(calls, hasLength(before), reason: 'the same is no news');
      });

      test('devices: what plays, the last one, the first one', () async {
        final (tv, pc, phone) = await _family();
        await open(phone);
        Future<(List<Object?>, Object?)> devices() async {
          final a = await ask('devices') as Map;
          expect(a['ok'], isTrue);
          final page = a['page'] as Map;
          return (
            [for (final d in page['devices'] as List) (d as Map)['id']],
            page['chosen'],
          );
        }

        var (ids, chosen) = await devices();
        expect(ids, ['ktv', 'kpc']);
        expect(chosen, 'ktv');
        prefs.values[Preferences.watchLastDevice] = 'kpc';
        expect((await devices()).$2, 'kpc');
        prefs.values[Preferences.watchLastDevice] = 'kgone';
        expect((await devices()).$2, 'ktv');
        prefs.values[Preferences.watchLastDevice] = 'ktv';
        await _tell(pc, _state);
        await pumpEventQueue();
        (ids, chosen) = await devices();
        expect(ids, ['kpc', 'ktv'], reason: 'what plays comes first');
        expect(chosen, 'kpc');
        // Off, and nothing plays: no key instead of an empty value.
        await pc.sendRemote(RemoteFrameKind.ended, '{"v":1}');
        phone
          ..setOnline(tv.id, false)
          ..setOnline(pc.id, false);
        await pumpEventQueue();
        final none = (await ask('devices') as Map)['page'] as Map;
        expect(none, {'devices': <Object?>[]});
        // SUB-039: away from home, but reached through the account.
        phone.remoteHere([tv.id]);
        expect((await devices()).$1, ['ktv']);
      });

      test('this iPhone: only in front, last in the list', () async {
        final (_, _, phone) = await _family();
        await open(phone);
        final handoff = HandoffController(phone);
        final target = RemoteTarget(
          sync: phone,
          handoff: handoff,
          describe: (_) async => null,
          navigator: GlobalKey<NavigatorState>(),
          goHome: () {},
          allowed: ValueNotifier(true),
          open: (_, {positionMs, required wanted}) async => RemoteNo.sourceOff,
          announce: false,
        )..start();
        watch.phone = target;
        Future<List<Object?>> ids() async => [
          for (final d
              in ((await ask('devices') as Map)['page'] as Map)['devices']
                  as List)
            (d as Map)['id'],
        ];
        expect(await ids(), ['ktv', 'kpc', 'kphone']);
        expect(await start(film, device: 'kphone'), {
          'ok': false,
          'no': 'refused',
          'why': 'source_off',
        });
        expect(phone.sentRemote, isEmpty);
        asleep = true;
        expect(await ids(), ['ktv', 'kpc']);
        expect(phone.reconnects, 1, reason: 'the family is woken');
        watch.phone = null;
        target.dispose();
        handoff.dispose();
      });

      test('a title starts on the TV while a computer plays', () async {
        final (tv, pc, phone) = await _family();
        await open(phone);
        await _tell(pc, _state);
        await pumpEventQueue();
        expect(shown(), containsPair('device', 'kpc'));
        final heard = hears(tv, (c, answer) async {
          await answer(RemoteAnswerAt.opening);
          await answer(RemoteAnswerAt.playing);
          // The state is late: the reply waits for it.
          await Future<void>.delayed(const Duration(milliseconds: 200));
          await _tell(tv, _state);
        });
        expect(await start(film), {'ok': true});
        expect(heard.single.id, 'try-1');
        expect(heard.single.key, (await phone.itemKeys(film))!.key);
        expect(shown(), containsPair('device', 'ktv'));
        expect(prefs.values[Preferences.watchLastDevice], 'ktv');
      });

      test('it plays, though the device cannot be remembered', () async {
        final (tv, _, phone) = await _family();
        await open(phone, preferences: _FullDisk());
        hears(tv, (c, answer) async {
          await _tell(tv, _state);
          await answer(RemoteAnswerAt.playing);
        });
        expect(await start(film), {'ok': true});
        expect(shown(), containsPair('device', 'ktv'));
        final page = (await ask('devices') as Map)['page'] as Map;
        expect(page['devices'], hasLength(2));
        expect(page['chosen'], 'ktv');
      });

      test('why it does not start', () async {
        final (tv, _, phone) = await _family();
        await open(phone);
        hears(tv, (c, answer) => answer(RemoteAnswerAt.no, RemoteNo.notFound));
        Map<String, Object?> refused(String why) => {
          'ok': false,
          'no': 'refused',
          'why': why,
        };
        expect(await start(film), refused('not_found'));
        expect(
          await start(film, device: 'kx', attempt: 'try-2'),
          refused('offline'),
        );
        phone.noKeys.add(film);
        expect(await start(film, attempt: 'try-3'), refused('no_key'));
        expect(prefs.values, isNot(contains(Preferences.watchLastDevice)));
        const gone = {'ok': false, 'no': 'gone'};
        expect(await start('movie-nowhere', attempt: 'try-4'), gone);
        expect(await start('show-signal-fires', attempt: 'try-5'), gone);
        expect(await start(film, attempt: ''), gone);
        expect(await start(film, attempt: 'x' * 65), gone);
      });

      test('no last word in time: «opening», and the repeat goes on', () async {
        final (tv, _, phone) = await _family();
        await open(phone);
        var plays = false;
        final heard = hears(tv, (c, answer) async {
          if (!plays) return answer(RemoteAnswerAt.opening);
          await _tell(tv, _state);
          await answer(RemoteAnswerAt.playing);
        });
        expect(await start(film, leftMs: 4000), {'ok': false, 'no': 'opening'});
        plays = true;
        expect(await start(film), {'ok': true});
        expect({for (final c in heard) c.id}, {'try-1'});
      });

      test('the same press joins, another takes its place', () async {
        final (tv, _, phone) = await _family();
        await open(phone);
        final heard = hears(tv, (c, answer) async {
          if (c.id == 'try-1') return;
          await _tell(tv, _state);
          await answer(RemoteAnswerAt.playing);
        });
        final first = start(film), again = start(film);
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(heard, hasLength(1), reason: 'one question for both');
        expect(await start(other, attempt: 'try-2'), {'ok': true});
        const failed = {'ok': false, 'no': 'refused', 'why': 'failed'};
        expect(await first, failed);
        expect(await again, failed);
        final asked = heard.length;
        await Future<void>.delayed(const Duration(milliseconds: 3200));
        expect(heard, hasLength(asked), reason: 'the first is not repeated');
      });

      test('a lock between the page of a title and its start', () async {
        final (tv, _, phone) = await _family();
        await open(phone, profiles: FakeProfiles.demo());
        final heard = hears(tv);
        expect((await ask('title', {'id': film}) as Map)['ok'], isTrue);
        await s.profileControl.setAppLock(true);
        s.profileControl.onBackground();
        const locked = {'ok': false, 'no': 'locked'};
        expect(await start(film), locked);
        expect(await ask('devices'), locked);
        expect(heard, isEmpty);
        // The remote itself is not the library.
        expect(await ask('refresh'), isTrue);
      });

      group('buttons of a notification (EXT-003)', () {
        final en = lookupAppLocalizations(const Locale('en'));

        Future<void> openOwn(FakeDeviceSync phone) async {
          await open(phone, profiles: FakeProfiles());
          s.locale.value = const Locale('en');
        }

        Future<Map<Object?, Object?>> onTv(
          String id, {
          String? scope,
          String attempt = 'press-1',
          int leftMs = 22000,
        }) async => await ask('notice', {
          'do': 'tv',
          'id': id,
          'scope': scope ?? shown()['scope'],
          'try': attempt,
          'leftMs': leftMs,
        }) as Map<Object?, Object?>;

        test('Swift gets the line for the time without Dart', () async {
          final (_, _, phone) = await _family();
          await openOwn(phone);
          final ready = calls.firstWhere((c) => c.method == 'ready');
          expect((ready.arguments as Map)['fallback'], isNotEmpty);
        });

        test('plays on the TV with the id of the press', () async {
          final (tv, pc, phone) = await _family();
          await openOwn(phone);
          await _tell(pc, _state);
          await pumpEventQueue();
          final onPc = hears(pc);
          final heard = hears(tv, (c, answer) async {
            await _tell(tv, _state);
            await answer(RemoteAnswerAt.playing);
          });
          expect(await onTv(film), {'ok': true});
          expect(heard.single.id, 'press-1');
          expect(onPc, isEmpty, reason: 'the button says «TV»');
        });

        test('a refusal is one line with the name of the TV', () async {
          final (tv, _, phone) = await _family();
          await openOwn(phone);
          hears(
            tv,
            (c, answer) => answer(RemoteAnswerAt.no, RemoteNo.notFound),
          );
          expect(await onTv(film), {
            'ok': false,
            'no': 'refused',
            'why': 'not_found',
            'say': en.noticeTvNoFile('Big TV'),
          });
        });

        test('no last word in time: it may still start', () async {
          final (tv, _, phone) = await _family();
          await openOwn(phone);
          hears(tv, (c, answer) => answer(RemoteAnswerAt.opening));
          final said = await onTv(film, leftMs: 4000);
          expect(said['no'], 'opening');
          expect(said['say'], en.noticeTvSlow('Big TV'));
        });

        test('a newer press takes its place without a word', () async {
          final (tv, _, phone) = await _family();
          await openOwn(phone);
          hears(tv, (c, answer) async {
            if (c.id == 'press-1') return;
            await _tell(tv, _state);
            await answer(RemoteAnswerAt.playing);
          });
          final first = onTv(film);
          await Future<void>.delayed(const Duration(milliseconds: 100));
          expect(await onTv(other, attempt: 'press-2'), {'ok': true});
          expect(await first, {'ok': true}, reason: 'the TV has the file');
        });

        test('no TV in the network, though a computer is', () async {
          final (tv, _, phone) = await _family();
          await openOwn(phone);
          phone.setOnline(tv.id, false);
          await pumpEventQueue();
          final said = await onTv(film);
          expect(said['ok'], isFalse);
          expect(said['say'], en.noticeTvNone);
        });

        test('another profile, a missing title, a lock: no title', () async {
          final (tv, _, phone) = await _family();
          await openOwn(phone);
          final heard = hears(tv);
          for (final said in [
            await onTv(film, scope: 'another'),
            await onTv('movie-nowhere'),
          ]) {
            expect(said['no'], 'gone');
            expect(said['say'], en.noticeTitleGone);
            expect(said['bare'], isTrue);
          }
          await open(phone, profiles: FakeProfiles.demo());
          s.locale.value = const Locale('en');
          final scope = shown()['scope']! as String;
          await s.profileControl.setAppLock(true);
          s.profileControl.onBackground();
          final said = await onTv(film, scope: scope);
          expect(said['no'], 'locked');
          expect(said['say'], en.noticeOpenOnPhone);
          expect(said['bare'], isTrue);
          expect(heard, isEmpty);
        });

        test('mute turns the bell of the channel off', () async {
          final (_, _, phone) = await _family();
          await openOwn(phone);
          final login = s.twitch.favorites.firstOrNull?.login ?? 'lunaforge';
          expect(await ask('notice', {'do': 'mute', 'login': login}), {
            'ok': true,
          });
          expect(
            s.twitch.favorites.where((f) => f.login == login && f.notify),
            isEmpty,
          );
          expect(await ask('notice', {'do': 'dance'}), {'ok': false});
        });

        test('which TV: the last, a free one, the first', () {
          Map<String, Object?> d(
            String id,
            String kind, [
            bool plays = false,
          ]) => {'id': id, 'name': id, 'kind': kind, 'plays': plays};
          final all = [
            d('a', 'tv', true),
            d('pc', 'desktop'),
            d('b', 'tv'),
            d('c', 'tv'),
          ];
          expect(WatchRemote.noticeTv(all), 'b');
          expect(WatchRemote.noticeTv(all, last: 'c'), 'c');
          expect(WatchRemote.noticeTv(all, last: 'a'), 'a');
          expect(WatchRemote.noticeTv(all, last: 'pc'), 'b');
          expect(WatchRemote.noticeTv([all[0], all[1]]), 'a');
          expect(WatchRemote.noticeTv([all[1]]), isNull);
        });

        test('every refusal has a line', () {
          for (final no in RemoteNo.values) {
            expect(
              WatchRemote.refusalText(en, no.wire, 'Big TV'),
              contains('Big TV'),
            );
          }
          expect(
            WatchRemote.refusalText(en, null, 'Big TV'),
            en.noticeTvCannotOpen('Big TV'),
          );
        });
      });

      test('pages do not touch what the remote shows', () async {
        final (tv, _, phone) = await _family();
        await open(phone);
        await _tell(tv, _state);
        await pumpEventQueue();
        final before = calls.length;
        for (final m in ['home', 'title', 'art', 'eject']) {
          await ask(m, {'id': film});
        }
        expect(await ask('eject'), {'ok': false});
        expect(calls, hasLength(before));
      });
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

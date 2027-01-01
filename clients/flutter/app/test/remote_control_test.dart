// SPDX-License-Identifier: MPL-2.0
//
// UI-050: the phone as a remote of the player on a TV or a computer. The
// device that plays tells its title and position and does what the phone
// says; the phone shows a strip above the tabs and the full remote. Only
// for the same profile, and only while something plays. EXT-005: a device
// is asked to open a title and says whether it plays or why not.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/platform/app_links.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/remote/remote_controller.dart';
import 'package:kinolune/remote/remote_island.dart';
import 'package:kinolune/remote/remote_protocol.dart';
import 'package:kinolune/remote/remote_target.dart';
import 'package:kinolune/remote/remote_ui.dart';
import 'package:kinolune/screens/playback.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/sync/handoff.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart'
    show PlaybackError, PlaybackErrorCode, PlayerScreen, PlayerScreenState;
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

/// What a call answered, once it did.
class _Later {
  _Later(Future<RemoteNo?> answer) {
    unawaited(
      answer.then((r) {
        done = true;
        no = r;
      }),
    );
  }

  bool done = false;
  RemoteNo? no;
}

const _keys = (key: 'fake:one', aliases: <String>[]);

/// The questions to open a title among [_commands].
List<RemoteCommand> _asked(FakeDeviceSync phone) => [
  for (final c in _commands(phone))
    if (c.button == RemoteButton.open) c,
];

/// What [device] answered, and to whom.
List<(String?, RemoteAnswerAt, RemoteNo?)> _answers(FakeDeviceSync device) => [
  for (final f in device.sentRemote)
    if (f.kind == RemoteFrameKind.command)
      if (RemoteAnswer.decode(f.body) case final a?) (f.to, a.at, a.why),
];

/// [from] asks [device] to open [item].
void _askFor(
  FakeDeviceSync device,
  String item, {
  required String id,
  String from = 'kphone',
  String profile = 'default',
}) => device.receiveRemote(
  RemoteControlFrame(
    kind: RemoteFrameKind.command,
    deviceId: from,
    body: RemoteCommand(
      RemoteButton.open,
      key: 'fake:$item',
    ).by(profile, id: id).encode(),
  ),
);

/// A device without the app around it: its player is an engine and a
/// session.
class _Device {
  _Device(this.sync, {RemoteNo? Function()? gate, this.describe}) {
    target = RemoteTarget(
      sync: sync,
      handoff: handoff,
      describe:
          describe ??
          (id) async => (title: 'Title $id', subtitle: null, poster: null),
      navigator: GlobalKey<NavigatorState>(),
      goHome: () {},
      allowed: allowed,
      open: _open,
      gate: gate,
    )..start();
  }

  final FakeDeviceSync sync;
  final Future<RemoteTitle?> Function(String id)? describe;
  late final RemoteTarget target;
  late final handoff = HandoffController(sync);
  final allowed = ValueNotifier(true);

  /// The titles a player was asked for, and those it opened.
  final wantedTitles = <String>[];
  final opened = <String>[];
  final engines = <FakePlayerEngine>[];

  /// The length the files report; null: they never load.
  Duration? length = const Duration(minutes: 100);
  RemoteNo? refusal;

  /// Reads the source until it completes.
  Completer<void>? reading;

  Future<RemoteNo?> _open(
    String id, {
    int? positionMs,
    required bool Function() wanted,
  }) async {
    wantedTitles.add(id);
    await reading?.future;
    if (!wanted()) return RemoteNo.failed;
    if (refusal != null) return refusal;
    play(id);
    return null;
  }

  void play(String id) {
    handoff
      ..end()
      ..begin(id, 0);
    opened.add(id);
    final engine = FakePlayerEngine(loadedDuration: length ?? Duration.zero);
    handoff.engineFactory(({bool video = true}) => engine)();
    engines.add(engine);
    if (length != null) unawaited(engine.open([id]));
  }

  void dispose() {
    target.dispose();
    handoff
      ..end()
      ..dispose();
    allowed.dispose();
  }
}

/// A film on a disc that is protected, or whose disk does not answer, or
/// that turns out protected only when it is read a second time.
class _Discs extends FakeLibrary implements LibraryDisc {
  _Discs() : super.items(const [film, protectedDisc, sleepingDisc, lateDisc]);

  static const film = LibraryItem(
    id: 'm1',
    kind: ItemKind.movie,
    title: 'First Film',
    filePath: '/media/Movies/First Film.mkv',
  );
  static const protectedDisc = LibraryItem(
    id: 'm2',
    kind: ItemKind.movie,
    title: 'Second Film',
    filePath: '/media/Movies/Second Film.iso',
  );
  static const sleepingDisc = LibraryItem(
    id: 'm3',
    kind: ItemKind.movie,
    title: 'Third Film',
    filePath: '/media/Movies/Third Film.iso',
  );
  static const lateDisc = LibraryItem(
    id: 'm4',
    kind: ItemKind.movie,
    title: 'Fourth Film',
    filePath: '/media/Movies/Fourth Film.iso',
  );

  /// How often [lateDisc] was read.
  int lateReads = 0;

  @override
  Future<DiscPlayback?> discPlayback(LibraryItem item) => switch (item.id) {
    'm2' => Future.value(const DiscPlayback(bluRay: true, protection: 'aacs')),
    'm3' => Completer<DiscPlayback?>().future,
    'm4' => Future.value(
      DiscPlayback(bluRay: true, protection: ++lateReads > 1 ? 'aacs' : null),
    ),
    _ => Future.value(),
  };
}

/// The core answers a moment later which profile it is.
class _SlowProfile extends FakeDeviceSync {
  _SlowProfile() : super(id: 'kphone', name: 'Phone');

  @override
  Future<String> syncProfile() =>
      Future.delayed(const Duration(milliseconds: 100), () => profile);
}

/// Looks titles up only once told to.
class _SlowLookup extends FakeDeviceSync {
  _SlowLookup(this.slow, FakeSyncLan lan)
    : super(id: 'ktv', name: 'Big TV', lan: lan);

  final String slow;
  final found = Completer<void>();

  @override
  Future<String?> itemByKeys(String key, List<String> aliases) async {
    if (key == slow) await found.future;
    return super.itemByKeys(key, aliases);
  }
}

/// The settings of a series cannot be read, so its player does not open.
class _BrokenPreferences extends MemoryPreferences {
  @override
  Future<String?> read(String key) => key.startsWith('subtitle_series_')
      ? Future.error(StateError('gone'))
      : super.read(key);
}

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

    test('a title to open: its names, no more than a frame holds', () {
      const open = RemoteCommand(
        RemoteButton.open,
        key: 'tmdb:movie:1',
        aliases: ['file:a', 'file:b'],
      );
      final body = open.by('default', id: 'q1').encode();
      expect(RemoteCommand.decode(body), open);
      expect(RemoteCommand.decode(body)!.id, 'q1');
      expect(jsonDecode(body), containsPair('do', 'open'));
      // Without an id nobody could be answered, without a key nothing found.
      expect(RemoteCommand.decode(open.by('default').encode()), isNull);
      expect(RemoteCommand.decode('{"do":"open","id":"q1"}'), isNull);
      expect(
        const RemoteCommand(
          RemoteButton.open,
          key: 'k',
        ).by('default', id: 'q').encode(),
        isNot(contains('aliases')),
      );

      List<String> sent(List<String> aliases) => RemoteCommand.decode(
        RemoteCommand(
          RemoteButton.open,
          key: 'k',
          aliases: aliases,
        ).by('default', id: 'q').encode(),
      )!.aliases;
      expect(sent([for (var i = 0; i < 20; i++) 'a$i']), hasLength(16));
      // Two bytes a letter: the limit is of bytes.
      final long = [for (var i = 0; i < 16; i++) '$i${'\u0436' * 300}'];
      final kept = sent(long);
      expect(kept, isNotEmpty);
      expect(kept, long.take(kept.length));
      expect(
        utf8.encode(
          RemoteCommand(
            RemoteButton.open,
            key: 'k',
            aliases: long,
          ).by('default', id: 'q').encode(),
        ),
        hasLength(lessThanOrEqualTo(4096)),
      );
    });

    test('an answer: how far it is, why not', () {
      final playing = RemoteAnswer.decode(
        const RemoteAnswer('q1', RemoteAnswerAt.playing).encode(id: 'a1'),
      )!;
      expect(
        (playing.re, playing.at, playing.why),
        ('q1', RemoteAnswerAt.playing, null),
      );
      for (final no in RemoteNo.values) {
        final back = RemoteAnswer.decode(
          RemoteAnswer('q1', RemoteAnswerAt.no, why: no).encode(id: 'a1'),
        )!;
        // The words of the asking side are not for a frame.
        final ours = no.index >= RemoteNo.offline.index;
        expect(back.why, ours ? RemoteNo.failed : no);
      }
      expect(RemoteNo.fromWire('of a newer version'), RemoteNo.failed);
      expect(RemoteNo.fromWire(null), RemoteNo.failed);
      for (final bad in [
        '',
        '[]',
        '{"do":"answer","at":"no"}',
        '{"do":"answer","re":"q1","at":"later"}',
        '{"do":"open","re":"q1","at":"no"}',
      ]) {
        expect(RemoteAnswer.decode(bad), isNull);
      }
      // An older version, and a remote key, see no command in it.
      expect(RemoteCommand.decode(playing.encode(id: 'a1')), isNull);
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

  group('asking a device to open a title', () {
    Future<void> answer(
      FakeDeviceSync tv,
      RemoteAnswerAt at, {
      RemoteNo? why,
      String re = 'q1',
    }) => tv.sendRemote(
      RemoteFrameKind.command,
      RemoteAnswer(re, at, why: why).encode(id: 'a'),
      to: 'kphone',
    );

    _Later ask(
      RemoteController c, {
      String to = 'ktv',
      Duration limit = const Duration(seconds: 15),
    }) => _Later(c.askToOpen(to, _keys, id: 'q1', limit: limit));

    testWidgets('it plays; the end of the old player is no answer', (t) async {
      final (tv, phone) = await _pair();
      final c = RemoteController(phone);
      final asked = ask(c);
      await t.pump();
      expect(_asked(phone).single.key, 'fake:one');
      expect(_asked(phone).single.profile, 'default');
      expect(phone.sentRemote.single.to, 'ktv');
      await answer(tv, RemoteAnswerAt.opening);
      await tv.sendRemote(RemoteFrameKind.ended, '{"v":1}');
      await _tell(tv, _state);
      // To another question.
      await answer(tv, RemoteAnswerAt.playing, re: 'q0');
      await t.pump(const Duration(seconds: 1));
      expect(asked.done, isFalse);
      await answer(tv, RemoteAnswerAt.playing);
      await t.pump();
      expect((asked.done, asked.no), (true, null));
      c.dispose();
    });

    testWidgets('frames count in the order they came', (t) async {
      final phone = _SlowProfile();
      final c = RemoteController(phone)..start();
      void hear(RemoteFrameKind kind, String body) => phone.receiveRemote(
        RemoteControlFrame(kind: kind, deviceId: 'ktv', body: body),
      );
      final asked = ask(c);
      await t.pump();
      hear(RemoteFrameKind.state, _state.encode());
      hear(
        RemoteFrameKind.command,
        const RemoteAnswer('q1', RemoteAnswerAt.playing).encode(id: 'a'),
      );
      await t.pump();
      expect((asked.done, c['ktv']), (false, null));
      await t.pump(const Duration(milliseconds: 100));
      expect((asked.done, asked.no), (true, null));
      expect(c['ktv']!.state.title, 'Harbor Lights');
      // No ghost of a player that ended meanwhile.
      hear(RemoteFrameKind.state, _state.encode());
      hear(RemoteFrameKind.ended, '{"v":1}');
      await t.pump(const Duration(milliseconds: 100));
      expect(c.players, isEmpty);
      c.dispose();
    });

    testWidgets('it cannot, and says why', (t) async {
      final (tv, phone) = await _pair();
      final c = RemoteController(phone);
      final asked = ask(c);
      await t.pump();
      await answer(tv, RemoteAnswerAt.no, why: RemoteNo.picker);
      await t.pump();
      expect((asked.done, asked.no), (true, RemoteNo.picker));
      c.dispose();
    });

    testWidgets('one question goes on between two calls', (t) async {
      final (tv, phone) = await _pair();
      final c = RemoteController(phone);
      final first = ask(c, limit: const Duration(seconds: 4));
      await t.pump();
      await answer(tv, RemoteAnswerAt.opening);
      for (var i = 0; i < 9; i++) {
        await t.pump(const Duration(milliseconds: 500));
      }
      expect((first.done, first.no), (true, RemoteNo.opening));
      expect(_asked(phone), hasLength(3), reason: 'at 0, 1.5 and 3 s');
      expect({for (final q in _asked(phone)) q.id}, {'q1'});
      // The phone sleeps, and the answer comes meanwhile.
      await answer(tv, RemoteAnswerAt.no, why: RemoteNo.sourceOff);
      await t.pump(const Duration(seconds: 5));
      final second = ask(c);
      await t.pump();
      expect((second.done, second.no), (true, RemoteNo.sourceOff));
      expect(_asked(phone), hasLength(3));
      // Forgotten a minute after the last call.
      await t.pump(const Duration(seconds: 61));
      final third = ask(c, limit: const Duration(seconds: 1));
      await t.pump();
      expect(third.done, isFalse);
      await t.pump(const Duration(milliseconds: 500));
      await t.pump(const Duration(milliseconds: 500));
      expect(third.no, RemoteNo.opening);
      c.dispose();
    });

    testWidgets('silent in the network, off, and nothing sent', (t) async {
      final (_, phone) = await _pair();
      final c = RemoteController(phone);
      // An older version there: 12 s in two calls.
      final one = ask(c, limit: const Duration(seconds: 7));
      for (var i = 0; i < 15; i++) {
        await t.pump(const Duration(milliseconds: 500));
      }
      expect((one.done, one.no), (true, RemoteNo.opening));
      final two = ask(c);
      for (var i = 0; i < 9; i++) {
        await t.pump(const Duration(milliseconds: 500));
      }
      expect(two.done, isFalse);
      await t.pump(const Duration(milliseconds: 500));
      expect((two.done, two.no), (true, RemoteNo.silent));

      phone.setOnline('ktv', false);
      final off = _Later(
        c.askToOpen('ktv', _keys, id: 'q2', limit: const Duration(seconds: 15)),
      );
      for (var i = 0; i < 15; i++) {
        await t.pump(const Duration(milliseconds: 500));
      }
      expect(off.done, isFalse);
      await t.pump(const Duration(milliseconds: 500));
      expect((off.done, off.no), (true, RemoteNo.offline));
      c.dispose();

      // Sync does not run: no word left this phone.
      final alone = RemoteController(FakeDeviceSync(id: 'k', name: 'Phone'));
      final none = ask(alone, limit: const Duration(seconds: 1));
      for (var i = 0; i < 2; i++) {
        await t.pump(const Duration(milliseconds: 500));
      }
      expect((none.done, none.no), (true, RemoteNo.starting));
      alone.dispose();
    });

    testWidgets('an answer does not confirm a key', (t) async {
      final (tv, phone) = await _pair();
      final c = RemoteController(phone)..start();
      bool? done;
      unawaited(
        c
            .sendSurely(
              'ktv',
              const RemoteCommand(RemoteButton.pause),
              tries: 1,
            )
            .then((r) => done = r),
      );
      await t.pump();
      await answer(tv, RemoteAnswerAt.opening);
      await t.pump(const Duration(seconds: 2));
      expect(done, isFalse);
      c.dispose();
    });

    testWidgets('the family is woken once, not while it is awake', (t) async {
      final (_, phone) = await _pair();
      var now = DateTime(2026, 12, 23, 20);
      final c = RemoteController(phone, clock: () => now)..start();
      var woken = 0;
      Future<void> wake() async {
        await c.wakeFamily();
        woken++;
      }

      unawaited(wake());
      unawaited(wake());
      await t.pump();
      expect(phone.reconnects, 1);
      expect(woken, 0);
      // The first device is back.
      phone.setOnline('ktv', true);
      await t.pump();
      expect(woken, 2);
      await wake();
      expect(phone.reconnects, 1);
      // Asleep again, and nobody comes.
      now = now.add(const Duration(minutes: 5));
      unawaited(wake());
      await t.pump(const Duration(seconds: 2));
      expect(woken, 3);
      await t.pump(const Duration(seconds: 1));
      expect((woken, phone.reconnects), (4, 2));
      now = now.add(const Duration(minutes: 5));
      c.connected();
      await wake();
      expect(phone.reconnects, 2);
      c.dispose();
    });
  });

  group('asked to open a title', () {
    const opening = ('kphone', RemoteAnswerAt.opening, null);
    const playing = ('kphone', RemoteAnswerAt.playing, null);
    (String?, RemoteAnswerAt, RemoteNo?) no(
      RemoteNo why, [
      String to = 'kphone',
    ]) => (to, RemoteAnswerAt.no, why);

    testWidgets('the state goes before «playing»', (t) async {
      final (tv, _) = await _pair();
      final d = _Device(
        tv,
        describe: (id) => Future.delayed(
          const Duration(milliseconds: 300),
          () => (title: 'Title $id', subtitle: null, poster: null),
        ),
      );
      _askFor(tv, 'one', id: 'q1');
      await t.pump();
      expect(_answers(tv), [opening]);
      await t.pump(const Duration(milliseconds: 300));
      expect(_answers(tv), [opening, playing]);
      final last = tv.sentRemote.indexWhere(
        (f) => RemoteAnswer.decode(f.body)?.at == RemoteAnswerAt.playing,
      );
      expect([
        for (final f in tv.sentRemote.take(last))
          if (f.kind == RemoteFrameKind.state)
            RemoteState.decode(f.body)!.title,
      ], contains('Title one'));
      // Asked again, the last word is repeated, and nothing opens twice.
      _askFor(tv, 'one', id: 'q1');
      await t.pump();
      expect(_answers(tv), [opening, playing, playing]);
      expect(d.opened, ['one']);
      d.dispose();
    });

    testWidgets('a title without a name is not waited for', (t) async {
      final (tv, _) = await _pair();
      final d = _Device(tv, describe: (_) => Completer<RemoteTitle?>().future);
      _askFor(tv, 'one', id: 'q1');
      await t.pump();
      expect(_answers(tv), [opening]);
      await t.pump(const Duration(seconds: 1));
      expect(_answers(tv), [opening, playing]);
      d.dispose();
    });

    testWidgets('refusals in their order, before the source', (t) async {
      final (tv, _) = await _pair();
      RemoteNo? closed = RemoteNo.picker;
      final d = _Device(tv, gate: () => closed)..allowed.value = false;
      tv.missing.add('gone');
      Future<void> says(RemoteNo why, String id, {String item = 'gone'}) async {
        final before = _answers(tv).length;
        _askFor(tv, item, id: id, profile: 'kid');
        await t.pump();
        expect(_answers(tv).skip(before), [no(why)], reason: why.wire);
      }

      await says(RemoteNo.disabled, 'q1');
      d.allowed.value = true;
      await says(RemoteNo.picker, 'q2');
      closed = null;
      await says(RemoteNo.profile, 'q3');
      tv.profile = 'kid';
      await says(RemoteNo.notFound, 'q4');
      expect(d.wantedTitles, isEmpty);
      d.dispose();
    });

    testWidgets('no key or no id: not a word', (t) async {
      final (tv, _) = await _pair();
      final d = _Device(tv);
      for (final body in [
        '{"v":1,"profile":"default","do":"open","key":"fake:one"}',
        '{"v":1,"profile":"default","do":"open","id":"q1"}',
      ]) {
        tv.receiveRemote(
          RemoteControlFrame(
            kind: RemoteFrameKind.command,
            deviceId: 'kphone',
            body: body,
          ),
        );
      }
      await t.pump();
      expect(tv.sentRemote, isEmpty);
      d.dispose();
    });

    testWidgets('a source that sleeps does not delay «opening»', (t) async {
      final (tv, _) = await _pair();
      final d = _Device(tv)..reading = Completer<void>();
      _askFor(tv, 'one', id: 'q1');
      await t.pump();
      expect(_answers(tv), [opening]);
      // The first answer was lost.
      _askFor(tv, 'one', id: 'q1');
      await t.pump(const Duration(seconds: 2));
      expect(_answers(tv), [opening, opening]);
      d.refusal = RemoteNo.sourceOff;
      d.reading!.complete();
      await t.pump();
      expect(_answers(tv).last, no(RemoteNo.sourceOff));
      d.dispose();
    });

    testWidgets('two askers, one title: one player, both hear', (t) async {
      final (tv, _) = await _pair();
      final d = _Device(tv)..reading = Completer<void>();
      _askFor(tv, 'one', id: 'q1');
      _askFor(tv, 'one', id: 'q1', from: 'kpc');
      _askFor(tv, 'one', id: 'q2');
      await t.pump();
      d.reading!.complete();
      await t.pump();
      expect(d.wantedTitles, ['one']);
      expect(d.opened, ['one']);
      expect(_answers(tv).where((a) => a.$2 == RemoteAnswerAt.playing), [
        playing,
        ('kpc', RemoteAnswerAt.playing, null),
        playing,
      ]);
      // It plays already: only the pause ends.
      await d.engines.single.pause();
      _askFor(tv, 'one', id: 'q3');
      await t.pump();
      expect(d.opened, ['one']);
      expect(d.engines.single.state.value.playing, isTrue);
      expect(_answers(tv).last, playing);
      d.dispose();
    });

    testWidgets('the newest title wins, the other one hears it', (t) async {
      final (tv, _) = await _pair();
      final d = _Device(tv)..reading = Completer<void>();
      _askFor(tv, 'one', id: 'q1');
      await t.pump();
      _askFor(tv, 'two', id: 'q1', from: 'kpc');
      await t.pump();
      expect(_answers(tv).last, no(RemoteNo.failed));
      d.reading!.complete();
      await t.pump();
      expect(d.opened, ['two']);
      expect(_answers(tv).last, ('kpc', RemoteAnswerAt.playing, null));
      d.dispose();
    });

    testWidgets('an older one does not push out the newest', (t) async {
      final lan = FakeSyncLan();
      final tv = _SlowLookup('fake:one', lan);
      final phone = FakeDeviceSync(id: 'kphone', name: 'Phone', lan: lan);
      await phone.join((await tv.invite()).code);
      final d = _Device(tv)..play('one');
      await t.pump();
      d.reading = Completer<void>();
      _askFor(tv, 'one', id: 'q1');
      await t.pump();
      _askFor(tv, 'two', id: 'q1', from: 'kpc');
      await t.pump();
      tv.found.complete();
      await t.pump();
      expect(_answers(tv).last, no(RemoteNo.failed));
      d.reading!.complete();
      await t.pump();
      expect(d.opened, ['one', 'two']);
      expect(_answers(tv).last, ('kpc', RemoteAnswerAt.playing, null));
      d.dispose();
    });

    testWidgets('a pushed out «take» ends', (t) async {
      final (tv, _) = await _pair();
      final d = _Device(tv)..reading = Completer<void>();
      tv.receiveHeartbeat(
        deviceId: 'kpc',
        itemId: 'one',
        positionMs: 5000,
        durationMs: 6000000,
      );
      tv.receiveRemote(
        RemoteControlFrame(
          kind: RemoteFrameKind.command,
          deviceId: 'kpc',
          body: const RemoteCommand(
            RemoteButton.take,
            from: 'kpc',
          ).by('default', id: 't1').encode(),
        ),
      );
      await t.pump();
      expect(d.wantedTitles, ['one']);
      _askFor(tv, 'two', id: 'q1');
      await t.pump();
      expect(
        [
          for (final f in tv.sentRemote)
            if (f.kind == RemoteFrameKind.ended) f.to,
        ],
        ['kpc'],
      );
      d.reading!.complete();
      await t.pump();
      expect(d.opened, ['two']);
      expect(_answers(tv).last, playing);
      d.dispose();
    });

    testWidgets('a file without a length counts once it moves', (t) async {
      final (tv, _) = await _pair();
      final d = _Device(tv)..length = Duration.zero;
      _askFor(tv, 'one', id: 'q1');
      await t.pump();
      final engine = d.engines.single;
      expect(_answers(tv), [opening]);
      // The jump to the saved place, then the buffer.
      engine.emit((s) => s.copyWith(position: const Duration(minutes: 10)));
      engine.emit((s) => s.copyWith(buffering: true));
      engine.advance(const Duration(milliseconds: 200));
      await t.pump();
      expect(_answers(tv), [opening]);
      engine.emit((s) => s.copyWith(buffering: false));
      engine.advance(const Duration(milliseconds: 200));
      await t.pump();
      expect(_answers(tv), [opening, playing]);
      d.dispose();
    });

    testWidgets('an error, a closed player and 45 s are a «no»', (t) async {
      final (tv, _) = await _pair();
      final d = _Device(tv)..length = null;
      _askFor(tv, 'one', id: 'q1');
      await t.pump();
      d.engines.last.emit(
        (s) => s.copyWith(
          error: const PlaybackError(PlaybackErrorCode.interrupted),
        ),
      );
      await t.pump();
      expect(_answers(tv), [opening, no(RemoteNo.failed)]);

      _askFor(tv, 'two', id: 'q2');
      await t.pump();
      d.handoff.end();
      await t.pump();
      expect(_answers(tv).skip(2), [opening, no(RemoteNo.failed)]);

      _askFor(tv, 'three', id: 'q3');
      await t.pump(const Duration(seconds: 44));
      expect(_answers(tv).skip(4), [opening]);
      await t.pump(const Duration(seconds: 1));
      expect(_answers(tv).skip(4), [opening, no(RemoteNo.failed)]);
      d.dispose();
    });

    testWidgets('for the watch, on this very device', (t) async {
      final (_, phone) = await _pair();
      RemoteNo? closed = RemoteNo.background;
      final d = _Device(phone, gate: () => closed);
      _Later here(String item, String id) => _Later(
        d.target.openHere(item, id: id, limit: const Duration(seconds: 5)),
      );
      final refused = here('one', 'w1');
      await t.pump();
      expect((refused.done, refused.no), (true, RemoteNo.background));
      closed = null;
      d.reading = Completer<void>();
      final slow = here('one', 'w2');
      await t.pump(const Duration(seconds: 5));
      expect((slow.done, slow.no), (true, RemoteNo.opening));
      final again = here('one', 'w2');
      await t.pump();
      expect(again.done, isFalse);
      d.reading!.complete();
      await t.pump();
      expect((again.done, again.no), (true, null));
      expect(d.opened, ['one']);
      expect(_answers(phone), isEmpty, reason: 'no frames');
      d.dispose();
    });

    test('a player that closes late leaves the next one alone', () async {
      final (tv, _) = await _pair();
      final handoff = HandoffController(tv);
      final first = handoff.begin('one', 0);
      handoff.engineFactory(({bool video = true}) => FakePlayerEngine())();
      final second = handoff.begin('two', 0);
      expect(handoff.engine, isNull, reason: 'the engine is of the old one');
      final engine = FakePlayerEngine();
      handoff.engineFactory(({bool video = true}) => engine)();
      handoff
        ..report('one', 5000, 10000, player: first)
        ..end(player: first);
      expect(handoff.playingItemId, 'two');
      expect(handoff.engine, engine);
      // Up Next goes on in the same player.
      handoff.report('three', 0, 10000, player: second);
      expect(handoff.playingItemId, 'three');
      expect((handoff.engine, handoff.player), (engine, second));
      handoff.end(player: second);
      expect(handoff.playingItemId, isNull);
      handoff.dispose();
    });
  });

  group('the app asked to open a title', () {
    Future<(AppServices, FakeDeviceSync, List<FakePlayerEngine>)> app(
      WidgetTester t, {
      FakeLibrary? library,
      LibraryProfiles? profiles,
      Preferences? preferences,
    }) async {
      setSurface(t, const Size(1280, 720));
      final (tv, _) = await _pair();
      final engines = <FakePlayerEngine>[];
      final s = AppServices(
        library: library ?? _Discs(),
        secureStore: MemorySecureStore(),
        playerEngineFactory: ({bool video = true}) {
          final engine = FakePlayerEngine(
            loadedDuration: const Duration(minutes: 100),
          );
          if (video) engines.add(engine);
          return engine;
        },
        sync: tv,
        profileStore: profiles,
        preferences: preferences,
        clock: () => demoNow,
      );
      await s.init();
      await s.startSync();
      await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
      await settle(t);
      return (s, tv, engines);
    }

    testWidgets('it plays from its own place, in place of the old', (t) async {
      final (s, tv, engines) = await app(
        t,
        library: FakeLibrary.demo(scanStepDelay: Duration.zero),
      );
      final other = (await s.library.movies().first)
          .firstWhere((i) => i.kind == ItemKind.movie && i.id != _movie)
          .id;
      await s.library.saveProgress(
        Progress(
          itemId: _movie,
          positionMs: 1200000,
          durationMs: 6000000,
          updatedAt: demoNow,
        ),
      );
      _askFor(tv, other, id: 'q1');
      await settle(t);
      expect(find.byType(PlayerScreen), findsOneWidget);
      expect(_answers(tv).last.$2, RemoteAnswerAt.playing);
      _askFor(tv, _movie, id: 'q2');
      await settle(t, 30);
      expect(find.byType(PlayerScreen), findsOneWidget);
      expect(engines, hasLength(2));
      expect(engines.first.disposed, isTrue);
      expect(engines.last.calls, contains('open:1:0:1200000:true'));
      expect(s.handoff.playingItemId, _movie);
      expect(_answers(tv).last.$2, RemoteAnswerAt.playing);
      final told = tv.sentRemote.lastWhere(
        (f) => f.kind == RemoteFrameKind.state,
      );
      expect(RemoteState.decode(told.body)!.title, 'Harbor Lights');
      await _close(t, s);
    });

    testWidgets('it takes the place of a file (BUG-272)', (t) async {
      final (s, tv, engines) = await app(t);
      addTearDown(AppLinkQueue.instance.reset);
      AppLinkQueue.instance.add(const FileLink('/elsewhere/holiday.mkv'));
      await settle(t, 20);
      expect(find.byType(PlayerScreen), findsOneWidget);
      // The family hears nothing about it.
      expect(s.handoff.playingItemId, isNull);

      _askFor(tv, _Discs.film.id, id: 'q1');
      await settle(t, 30);
      expect(find.byType(PlayerScreen, skipOffstage: false), findsOneWidget);
      expect(engines.where((e) => !e.disposed), hasLength(1));
      expect(engines.first.disposed, isTrue);
      expect(s.handoff.playingItemId, _Discs.film.id);
      expect(_answers(tv).last.$2, RemoteAnswerAt.playing);
      await _close(t, s);
    });

    testWidgets('a disc that cannot play leaves the film alone', (t) async {
      final (s, tv, engines) = await app(t);
      _askFor(tv, _Discs.film.id, id: 'q1');
      await settle(t);
      expect(_answers(tv).last.$2, RemoteAnswerAt.playing);

      _askFor(tv, _Discs.protectedDisc.id, id: 'q2');
      await settle(t);
      expect(_answers(tv).last.$3, RemoteNo.unplayable);
      expect(find.byKey(const ValueKey('unplayable-dialog')), findsNothing);

      final before = _answers(tv).length;
      _askFor(tv, _Discs.sleepingDisc.id, id: 'q3');
      await t.pump();
      expect(_answers(tv).skip(before).single.$2, RemoteAnswerAt.opening);
      await t.pump(const Duration(seconds: 20));
      expect(_answers(tv).last.$3, RemoteNo.sourceOff);

      _askFor(tv, 'm9', id: 'q4');
      await t.pump();
      expect(_answers(tv).last.$3, RemoteNo.notFound);
      expect(find.byType(PlayerScreen), findsOneWidget);
      expect(engines.single.state.value.playing, isTrue);
      expect(s.handoff.playingItemId, _Discs.film.id);
      await _close(t, s);
    });

    testWidgets('a disc found protected while the player opens', (t) async {
      final library = _Discs();
      final (s, tv, engines) = await app(t, library: library);
      _askFor(tv, _Discs.lateDisc.id, id: 'q1');
      await settle(t);
      expect(library.lateReads, 2);
      expect(
        [for (final a in _answers(tv)) (a.$2, a.$3)],
        [
          (RemoteAnswerAt.opening, null),
          (RemoteAnswerAt.no, RemoteNo.unplayable),
        ],
      );
      expect(find.byKey(const ValueKey('unplayable-dialog')), findsNothing);
      expect(find.byType(PlayerScreen), findsNothing);
      expect(engines, isEmpty);
      expect(s.handoff.playingItemId, isNull);
      await _close(t, s);
    });

    testWidgets('a player that does not open is told at once', (t) async {
      final (s, tv, engines) = await app(
        t,
        library: FakeLibrary.items(const [
          LibraryItem(
            id: 's1',
            kind: ItemKind.show,
            title: 'First Show',
            filePath: '/media/Shows/First Show',
          ),
          LibraryItem(
            id: 'e1',
            kind: ItemKind.episode,
            title: 'Part 1',
            showId: 's1',
            season: 1,
            episode: 1,
            filePath: '/media/Shows/First Show/1.mkv',
          ),
        ]),
        preferences: _BrokenPreferences(),
      );
      _askFor(tv, 'e1', id: 'q1');
      await settle(t);
      expect(_answers(tv).last.$3, RemoteNo.failed);
      expect(engines, isEmpty);
      expect(t.takeException(), isNull);
      await _close(t, s);
    });

    testWidgets('nobody sees the app', (t) async {
      final (s, tv, engines) = await app(t);
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
      ]) {
        t.binding.handleAppLifecycleStateChanged(state);
      }
      _askFor(tv, _Discs.film.id, id: 'q1');
      await settle(t, 2);
      expect(_answers(tv).single.$3, RemoteNo.background);
      expect(engines, isEmpty);
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        t.binding.handleAppLifecycleStateChanged(state);
      }
      await settle(t, 2);
      await _close(t, s);
      // On a Mac the islands of the tests before wake too.
      await t.pump(const Duration(seconds: 8));
    });

    testWidgets('the choice of a profile is not made', (t) async {
      final (s, tv, engines) = await app(
        t,
        profiles: FakeProfiles(
          profiles: const [
            LibraryProfile(id: 1, syncId: 'default', name: 'One'),
            LibraryProfile(id: 2, syncId: 'two', name: 'Two'),
          ],
        ),
      );
      expect(s.profileControl.pickerPending, isTrue);
      _askFor(tv, _Discs.film.id, id: 'q1', profile: 'two');
      await settle(t, 2);
      expect(_answers(tv).single.$3, RemoteNo.picker);
      expect(engines, isEmpty);
      await _close(t, s);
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

    // DSN-068: held on the phone it is held here: the strip runs, the film is
    // moved once.
    testWidgets('an arrow held on the phone runs the film', (t) async {
      final (s, _, phone, engine) = await playing(t);
      final player = t.state<PlayerScreenState>(find.byType(PlayerScreen));
      player.osd.hide();
      await settle(t, 4);
      Future<void> send(RemoteCommand c) async {
        await phone.sendRemote(
          RemoteFrameKind.command,
          c.by('default').encode(),
          to: 'ktv',
        );
        await t.pump(const Duration(milliseconds: 160));
      }

      final at = engine.state.value.position;
      await send(const RemoteCommand(RemoteButton.right));
      expect(player.thread!.open, isFalse);
      expect(engine.state.value.position - at, const Duration(seconds: 10));
      final before = engine.calls.where((c) => c.startsWith('seek')).length;
      for (var i = 0; i < 8; i++) {
        await send(const RemoteCommand(RemoteButton.right, held: true));
      }
      expect(player.thread!.open, isTrue);
      expect(engine.state.value.playing, isFalse);
      // It is let go: the strip stands and waits for «OK».
      await t.pump(const Duration(milliseconds: 700));
      final chosen = player.thread!.at;
      expect(chosen - at, greaterThan(const Duration(seconds: 40)));
      await t.pump(const Duration(milliseconds: 500));
      expect(player.thread!.at, chosen);
      await send(const RemoteCommand(RemoteButton.ok));
      expect(player.thread!.open, isFalse);
      expect(engine.state.value.position, chosen);
      expect(
        engine.calls.where((c) => c.startsWith('seek')).length - before,
        1,
        reason: 'one seek for the whole hold',
      );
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

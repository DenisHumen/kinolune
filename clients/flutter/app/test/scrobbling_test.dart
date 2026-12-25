// SPDX-License-Identifier: MPL-2.0
//
// MUS-015 in the app: the scrobbler follows the music player (track
// changes, the playhead every 5 s and on pause), stays silent until an
// account is connected, keeps the accounts per profile in the keychain and
// runs the Last.fm and ListenBrainz sign-ins. The rules and the offline
// queue themselves are tested in the core (`pa-scrobble`).

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/features/music/scrobbling.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

import 'support/locking_secure_store.dart';

class _Backend implements ScrobbleBackend {
  final calls = <String>[];
  ({String? lastfm, String? key, String? lb})? config;
  String? refuse;

  @override
  bool hasProjectLastfmKey = false;

  @override
  Future<ScrobbleStatus> configure({
    String? lastfmSessionKey,
    String? lastfmApiKey,
    String? lastfmSecret,
    String? listenbrainzToken,
  }) async {
    config = (
      lastfm: lastfmSessionKey,
      key: lastfmApiKey,
      lb: listenbrainzToken,
    );
    return const ScrobbleStatus(lastfmPending: 2);
  }

  @override
  Future<void> trackStarted(String id, ScrobbleTrack t, int positionMs) async =>
      calls.add('start:$id:${t.artist}/${t.title}:$positionMs');

  @override
  Future<void> progress(int positionMs, bool playing) async =>
      calls.add('progress:$positionMs:$playing');

  @override
  Future<void> stopped() async => calls.add('stopped');

  @override
  Future<ScrobbleStatus> flush() async {
    calls.add('flush');
    return const ScrobbleStatus();
  }

  @override
  Future<LastFmAuthStart> lastfmBegin({String? apiKey, String? secret}) async {
    if (apiKey == null && !hasProjectLastfmKey) {
      throw const ScrobbleException('no_key');
    }
    return (token: 'tok', url: 'https://www.last.fm/api/auth/?token=tok');
  }

  @override
  Future<({String name, String sessionKey})> lastfmFinish(
    String token, {
    String? apiKey,
    String? secret,
  }) async {
    if (refuse != null) throw ScrobbleException(refuse!);
    return (name: 'listener', sessionKey: 'sk-$token');
  }

  @override
  Future<String> listenbrainzUser(String token) async {
    if (token != 'good') throw const ScrobbleException('refused');
    return 'lb-user';
  }
}

/// The keychain answers when the test says so.
class _SlowStore extends LockingSecureStore {
  Completer<void> answered = Completer();

  @override
  Future<String?> read(String key) async {
    await answered.future;
    return super.read(key);
  }
}

PlayRequest _t(String id, {String? artist = 'Band'}) => PlayRequest(
  uri: '/m/$id.flac',
  itemId: id,
  title: 'Song $id',
  artist: artist,
  album: 'Album',
  durationMs: 200000,
);

void main() {
  late FakePlayerEngine engine;
  late MusicPlayerController player;
  late _Backend backend;
  late LockingSecureStore store;
  late DateTime now;
  var profile = 'kid';

  MusicScrobbleController controller() => MusicScrobbleController(
    backend: backend,
    player: player,
    secureStore: store,
    profileId: () async => profile,
    clock: () => now,
  );

  setUp(() {
    engine = FakePlayerEngine();
    player = MusicPlayerController(
      engineFactory: ({bool video = true}) => engine,
    );
    backend = _Backend();
    store = LockingSecureStore();
    now = DateTime.utc(2026, 11, 24, 12);
    profile = 'kid';
  });

  test('silent until an account is connected', () async {
    final s = controller();
    addTearDown(s.dispose);
    await s.load();
    expect(s.enabled, isFalse);
    expect(s.needsOwnLastfmKey, isTrue);
    await player.play([_t('1')]);
    await pumpEventQueue();
    expect(backend.calls, isEmpty);
  });

  test('follows tracks, the playhead every 5 s and pauses', () async {
    final s = controller();
    addTearDown(s.dispose);
    await s.load();
    await s.connectListenbrainz(' good ');
    expect(backend.config?.lb, 'good');
    expect(s.accounts.listenbrainzUser, 'lb-user');

    await player.play([_t('1'), _t('2'), _t('3', artist: null)]);
    await pumpEventQueue();
    expect(backend.calls, ['start:1:Band/Song 1:0']);

    for (var i = 0; i < 6; i++) {
      now = now.add(const Duration(seconds: 1));
      engine.advance(const Duration(seconds: 1));
    }
    await pumpEventQueue();
    expect(backend.calls.where((c) => c.startsWith('progress')), [
      'progress:5000:true',
    ]);

    player.pause();
    await pumpEventQueue();
    expect(backend.calls.last, 'progress:6000:false');

    backend.calls.clear();
    player.next();
    await pumpEventQueue();
    expect(backend.calls, isEmpty, reason: 'paused: starts when it plays');
    player.resume();
    await pumpEventQueue();
    expect(backend.calls.first, startsWith('start:2:'));
    player.next();
    await pumpEventQueue();
    expect(
      backend.calls.last,
      'stopped',
      reason: 'a track without an artist is not scrobbled',
    );
  });

  test('accounts are kept per profile in the keychain', () async {
    final s = controller();
    addTearDown(s.dispose);
    await s.load();
    final start = await s.beginLastfm().then<Object?>(
      (v) => v,
      onError: (e) => e,
    );
    expect(start, isA<ScrobbleException>(), reason: 'no key in this build');
    await s.setLastfmKey(' my-key ', 'my-secret');
    final auth = await s.beginLastfm();
    expect(auth.url, contains('token=tok'));
    await s.finishLastfm(auth.token);
    expect(s.accounts.lastfmName, 'listener');
    expect(backend.config, (lastfm: 'sk-tok', key: 'my-key', lb: null));
    expect(s.status.lastfmPending, 2);
    final saved = await store.read(scrobbleAccountsKey('kid'));
    expect(saved, contains('sk-tok'));
    expect(s.accounts.toString(), isNot(contains('sk-tok')));

    profile = 'adult';
    await s.switchProfile();
    expect(s.accounts.lastfmConnected, isFalse);
    expect(backend.config, (lastfm: null, key: null, lb: null));

    profile = 'kid';
    await s.switchProfile();
    expect(s.accounts.lastfmName, 'listener');

    await s.disconnectLastfm();
    expect(backend.config?.lastfm, isNull);
    expect(
      await store.read(scrobbleAccountsKey('kid')),
      isNot(contains('sk-tok')),
    );

    backend.refuse = 'refused';
    await expectLater(
      s.finishLastfm('not-approved'),
      throwsA(isA<ScrobbleException>()),
    );
    await expectLater(
      s.connectListenbrainz('bad'),
      throwsA(isA<ScrobbleException>()),
    );
    expect(s.accounts.listenbrainzConnected, isFalse);
  });

  group('connected while the keychain is silent (UI-076)', () {
    late _SlowStore slow;
    ScrobbleAccounts saved(String who) => ScrobbleAccounts.fromJson(
      jsonDecode(slow.values[scrobbleAccountsKey(who)] ?? '{}'),
    );

    setUp(() {
      store = slow = _SlowStore();
      slow.values[scrobbleAccountsKey('kid')] = jsonEncode(
        const ScrobbleAccounts(
          lastfmName: 'kid-fm',
          lastfmSession: 'sk-kid',
        ).toJson(),
      );
    });

    test('the other account stays, and the music is reported', () async {
      final s = controller();
      addTearDown(s.dispose);
      unawaited(s.load());
      expect(s.waits, isTrue);
      final connected = s.connectListenbrainz('good');
      await pumpEventQueue();
      expect(saved('kid').listenbrainzToken, isNull);
      slow.answered.complete();
      await connected;
      expect(s.waits, isFalse);
      expect(saved('kid').lastfmSession, 'sk-kid');
      expect(saved('kid').listenbrainzToken, 'good');
      expect(backend.config, (lastfm: 'sk-kid', key: null, lb: 'good'));
      await player.play([_t('1')]);
      await pumpEventQueue();
      expect(backend.calls, ['start:1:Band/Song 1:0']);
    });

    test('before the first load too', () async {
      final s = controller();
      addTearDown(s.dispose);
      slow.answered.complete();
      await s.connectListenbrainz('good');
      expect(saved('kid').lastfmSession, 'sk-kid');
      expect(saved('kid').listenbrainzToken, 'good');
    });

    test('after a switch it is the new profile’s', () async {
      final s = controller();
      addTearDown(s.dispose);
      slow.answered.complete();
      await s.load();
      profile = 'mum';
      slow.answered = Completer();
      s.detach();
      final connected = s.connectListenbrainz('good');
      await pumpEventQueue();
      unawaited(s.load());
      slow.answered.complete();
      await connected;
      expect(saved('kid').lastfmSession, 'sk-kid');
      expect(saved('kid').listenbrainzToken, isNull);
      expect(saved('mum').listenbrainzToken, 'good');
      expect(saved('mum').lastfmSession, isNull);
    });

    test('asked for before a switch it is nobody’s', () async {
      final s = controller();
      addTearDown(s.dispose);
      unawaited(s.load());
      final refused = expectLater(
        s.connectListenbrainz('good'),
        throwsA(isA<ScrobbleException>()),
      );
      await pumpEventQueue();
      profile = 'mum';
      unawaited(s.switchProfile());
      slow.answered.complete();
      await refused;
      await pumpEventQueue();
      expect(saved('kid').listenbrainzToken, isNull);
      expect(slow.values[scrobbleAccountsKey('mum')], isNull);
      expect(s.enabled, isFalse);
    });

    // A wait that never ends takes the whole isolate with it, so a failure
    // here is a hung run.
    test('and the app is closed: the wait ends', () async {
      final s = controller();
      unawaited(s.load());
      final refused = expectLater(
        s.connectListenbrainz('good'),
        throwsA(isA<ScrobbleException>()),
      );
      await pumpEventQueue();
      s.dispose();
      slow.answered.complete();
      await refused;
      expect(saved('kid').listenbrainzToken, isNull);
      expect(saved('kid').lastfmSession, 'sk-kid');
    });
  });

  test('without the core nothing runs', () async {
    final s = MusicScrobbleController(
      backend: null,
      player: player,
      secureStore: store,
      profileId: () async => null,
    );
    addTearDown(s.dispose);
    await s.load();
    expect(s.available, isFalse);
    await s.flush();
    await expectLater(s.disconnectLastfm(), throwsA(isA<ScrobbleException>()));
  });

  // BUG-259: a keychain that is locked (a start in the background).
  test('a locked keychain loses no service', () async {
    final first = controller();
    addTearDown(first.dispose);
    await first.load();
    await first.setLastfmKey('key', 'sec');
    await first.finishLastfm('tok');

    store.locked = true;
    final s = controller();
    addTearDown(s.dispose);
    await expectLater(s.load(), throwsA(isA<SecureStoreException>()));
    expect(s.enabled, isFalse);
    await expectLater(
      s.connectListenbrainz('good'),
      throwsA(isA<SecureStoreException>()),
    );
    expect(s.accounts.listenbrainzConnected, isFalse);

    // Connected before the accounts were read again: Last.fm stays.
    store.locked = false;
    await s.connectListenbrainz('good');
    expect(s.accounts.lastfmConnected, isTrue);
    expect(s.accounts.listenbrainzConnected, isTrue);
  });

  test('a profile whose accounts are not read has none', () async {
    final s = controller();
    addTearDown(s.dispose);
    await s.load();
    await s.connectListenbrainz('good');
    profile = 'parent';
    store.locked = true;
    await expectLater(s.switchProfile(), throwsA(isA<SecureStoreException>()));
    expect(s.enabled, isFalse);
    expect(backend.config?.lb, isNull);
    store.locked = false;
    await s.load();
    expect(s.enabled, isFalse);
    expect(store.values.keys, [scrobbleAccountsKey('kid')]);
  });
}

// SPDX-License-Identifier: MPL-2.0
//
// MUS-014: the music library in the car. The lists and their limits, who
// may see them and what a tap plays. CarPlay itself is mocked at the
// channel; its side has tests of its own (RunnerTests/CarPlayModelTests).

import 'dart:async';
import 'dart:io';
import 'dart:ui' show Locale;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/features/music/carplay_pages.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/carplay.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';

import 'support/test_app.dart';

final _en = lookupAppLocalizations(const Locale('en'));

MusicTrack _track(
  String id, {
  String? album,
  String artist = 'Ann',
  int? n,
  DateTime? played,
}) => MusicTrack(
  item: LibraryItem(
    id: id,
    kind: ItemKind.track,
    title: 'Track $id',
    filePath: '/music/$id.flac',
    artist: artist,
    album: album,
    trackNumber: n,
  ),
  playCount: played == null ? 0 : 1,
  lastPlayedAt: played,
);

CarPlayPages _pages(
  List<MusicTrack> tracks, {
  List<String> favorites = const [],
  List<MusicPlaylist> playlists = const [],
  Map<String, List<MusicTrack>> inPlaylists = const {},
}) => CarPlayPages(
  l10n: _en,
  index: MusicIndex(tracks),
  favoriteIds: favorites,
  playlists: playlists,
  playlistItems: (id) async => [
    for (final t in inPlaylists[id] ?? const <MusicTrack>[]) t.item,
  ],
);

List<String> _titles(CarPlayPage? page) => [
  for (final i in page!.items) i.title,
];

/// Ten albums, A… to J…, of two tracks each.
List<MusicTrack> _tenAlbums() => [
  for (final (i, c) in 'ABCDEFGHIJ'.split('').indexed)
    for (var n = 1; n <= 2; n++)
      _track('$i-$n', album: '$c album', artist: '$c band', n: n),
];

void main() {
  group('pages', () {
    test('five tabs, or four with the favorites among the playlists', () {
      final p = _pages(
        [_track('a', album: 'One'), _track('b', album: 'One')],
        favorites: ['b', 'a film'],
      );
      final five = p.root(tabs: 5, limit: 12);
      expect(five.map((t) => t.id), [
        'recent',
        'albums',
        'artists',
        'playlists',
        'favorites',
      ]);
      expect(five.last.items.map((i) => i.track), ['b']);
      expect(five[3].items, isEmpty);

      final four = p.root(tabs: 4, limit: 12);
      expect(four.map((t) => t.id), [
        'recent',
        'albums',
        'artists',
        'playlists',
      ]);
      expect(four.last.items.single.id, 'favorites');
      expect(four.last.items.single.title, _en.homeFavorites);
    });

    test('an empty list says why', () {
      final none = _pages(const []).root(tabs: 5, limit: 12);
      expect(none[0].empty, _en.musicEmptyTitle);
      expect(none[1].empty, _en.musicEmptyTitle);
      expect(none[3].empty, _en.musicPlaylistsEmpty);
      expect(none[4].empty, _en.carplayNoFavorites);
      final unplayed = _pages([_track('a', album: 'One')]);
      expect(
        unplayed.root(tabs: 5, limit: 12).first.empty,
        _en.carplayNothingPlayed,
      );
    });

    test('recently played: albums, the last one first', () {
      final p = _pages([
        _track('a', album: 'One', artist: 'Ann', played: DateTime(2026)),
        _track('b', album: 'Two', artist: 'Bob', played: DateTime(2026, 2)),
        _track('c', album: 'Three', artist: 'Cid'),
      ]);
      expect(_titles(p.root(tabs: 4, limit: 12).first), ['Two', 'One']);
    });

    test(
      'a list that is too long comes as letters, and all is reached',
      () async {
        final p = _pages(_tenAlbums());
        final albums = await p.page('albums', limit: 4);
        expect(albums!.items.length, lessThanOrEqualTo(4));
        expect(albums.items.map((i) => i.title), ['A – D', 'E – H', 'I – J']);
        final all = <String>[];
        for (final part in albums.items) {
          expect(part.kind, CarPlayItemKind.page);
          final page = await p.page(part.id, limit: 4);
          expect(page!.items.length, lessThanOrEqualTo(4));
          expect(page.title, part.title);
          all.addAll(_titles(page));
        }
        expect(all, [for (final c in 'ABCDEFGHIJ'.split('')) '$c album']);
        // It fits: no letters in between.
        expect((await p.page('albums', limit: 10))!.items, hasLength(10));
        // The library got shorter meanwhile.
        expect(await p.page('albums:40+4', limit: 4), isNull);
        expect(await p.page('albums:x', limit: 4), isNull);
      },
    );

    test('an artist: shuffle, then the albums', () async {
      final p = _pages(_tenAlbums());
      final artist = p.root(tabs: 4, limit: 12)[2].items.first;
      expect(artist.title, 'A band');
      final page = await p.page(artist.id, limit: 12);
      expect(_titles(page), [_en.musicShuffleAll, 'A album']);
      final q = await p.queue(artist.id, page!.items.first.id);
      expect(q!.shuffle, isTrue);
      expect(q.tracks.map((t) => t.id), unorderedEquals(['0-1', '0-2']));
    });

    test('an album plays whole from the tapped track', () async {
      final p = _pages([
        for (var n = 1; n <= 6; n++) _track('t$n', album: 'One', n: n),
      ]);
      final album = p.root(tabs: 4, limit: 12)[1].items.single;
      final page = await p.page(album.id, limit: 4);
      // The shuffle row counts too.
      expect(page!.items, hasLength(4));
      final q = await p.queue(album.id, page.items[2].id);
      expect(q!.tracks, hasLength(6));
      expect(q.tracks[q.index].id, 't2');
      expect(q.shuffle, isFalse);
      expect(q.source, 'One');
    });

    test('a track twice in a playlist plays from its own place', () async {
      final a = _track('a'), b = _track('b');
      final p = _pages(
        [a, b],
        playlists: const [MusicPlaylist(id: 'p:1', name: 'Mix', trackCount: 3)],
        inPlaylists: {
          'p:1': [a, b, a],
        },
      );
      expect((await p.page('playlist:p:1', limit: 12))!.title, 'Mix');
      expect((await p.queue('playlist:p:1', '2:a'))!.index, 2);
      // The list changed since it was shown: found by its id.
      expect((await p.queue('playlist:p:1', '7:b'))!.index, 1);
      expect(await p.queue('playlist:p:1', '0:gone'), isNull);
      expect(await p.queue('playlist:gone', '0:a'), isNull);
      expect(await p.page('album:gone', limit: 12), isNull);
    });
  });

  group('the channel', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel(CarPlay.channelName);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<MethodCall> sent;
    late AppServices services;
    late CarPlay car;

    Future<Object?> ask(String method, [Object? args]) async {
      final reply = await messenger.handlePlatformMessage(
        CarPlay.channelName,
        channel.codec.encodeMethodCall(MethodCall(method, args)),
        null,
      );
      return reply == null ? null : channel.codec.decodeEnvelope(reply);
    }

    Future<Map<Object?, Object?>> root({int tabs = 5}) async =>
        (await ask('root', {'tabs': tabs, 'items': 12}))!
            as Map<Object?, Object?>;

    Future<void> start({
      FakeProfiles? profiles,
      Map<String, String> preferences = const {},
    }) async {
      sent = [];
      messenger.setMockMethodCallHandler(channel, (call) async {
        sent.add(call);
        return null;
      });
      final prefs = MemoryPreferences();
      prefs.values.addAll(preferences);
      services = await demoServices(profiles: profiles, preferences: prefs);
      car = CarPlay(services, delay: Duration.zero);
      await car.start();
      addTearDown(() {
        car.dispose();
        messenger.setMockMethodCallHandler(channel, null);
      });
    }

    List<Object?> resets() => [
      for (final c in sent)
        if (c.method == 'changed') (c.arguments as Map)['reset'],
    ];

    test('says that it listens, then gives the tabs', () async {
      await start();
      expect(sent.map((c) => c.method), ['ready']);
      final tabs = (await root())['tabs']! as List;
      expect(
        [for (final t in tabs) (t as Map)['id']],
        ['recent', 'albums', 'artists', 'playlists', 'favorites'],
      );
      expect((tabs[1] as Map)['items'], isNotEmpty);
    });

    test('a tapped track plays, the car hears of it', () async {
      await start();
      final tabs = (await root())['tabs']! as List;
      final album = (((tabs[1] as Map)['items'] as List).first as Map)['id'];
      final page = (await ask('page', {'id': album, 'items': 12}))! as Map;
      final rows = (page['items'] as List).cast<Map<Object?, Object?>>();
      final track = rows.firstWhere((r) => r['kind'] == 'track');
      expect(await ask('play', {'page': album, 'item': track['id']}), isTrue);
      await pumpEventQueue();
      expect(services.music.current?.itemId, track['track']);
      final playing = sent.lastWhere((c) => c.method == 'playing');
      expect((playing.arguments as Map)['track'], track['track']);
      await ask('shuffle');
      expect(services.music.shuffle, isTrue);
      await pumpEventQueue();
      final shuffled = sent.lastWhere((c) => c.method == 'playing');
      expect((shuffled.arguments as Map)['shuffle'], isTrue);
      expect(await ask('play', {'page': album, 'item': '0:gone'}), isFalse);
    });

    test('a changed library is told without a reset, only to a car', () async {
      await start();
      final library = services.library as FakeLibrary;
      await library.createMusicPlaylist('Road');
      await pumpEventQueue();
      expect(resets(), isEmpty);
      await root();
      await library.createMusicPlaylist('Rain');
      await pumpEventQueue();
      expect(resets(), [false]);
      final tabs = (await root())['tabs']! as List;
      expect([
        for (final i in (tabs[3] as Map)['items'] as List) (i as Map)['title'],
      ], containsAll(['Road', 'Rain']));
      await ask('disconnect');
      await library.createMusicPlaylist('Snow');
      await pumpEventQueue();
      expect(resets(), [false]);
    });

    test('App Lock: nothing is shown or played', () async {
      await start(
        profiles: FakeProfiles.demo(),
        preferences: {
          Preferences.profilesAppLock: 'true',
          Preferences.profilesPickerOnStart: 'false',
        },
      );
      expect(services.profileControl.locked, isTrue);
      expect(await root(), {'message': _en.carplayUnlock});
      expect(await ask('page', {'id': 'albums', 'items': 12}), isNull);
      expect(await ask('play', {'page': 'favorites', 'item': 'x'}), isFalse);
      expect(await ask('cover', {'art': '/covers/a.jpg', 'width': 90}), isNull);

      await services.profileControl.unlockApp('1234');
      await pumpEventQueue();
      expect(resets(), [true]);
      expect(await root(), contains('tabs'));

      services.profileControl.onBackground();
      await pumpEventQueue();
      expect(resets(), [true, true]);
      expect(await root(), {'message': _en.carplayUnlock});
    });

    test('a profile with a PIN waits for the phone', () async {
      await start(profiles: FakeProfiles.demo());
      expect(await root(), {'message': _en.carplayChooseProfile});
      final sam = services.profileControl.all.firstWhere((p) => p.id == 2);
      await services.profileControl.switchTo(sam);
      await pumpEventQueue();
      expect(resets(), contains(true));
      expect(await root(), contains('tabs'));
    });

    test('the lists go away while a profile switch is still going', () async {
      await start(
        profiles: FakeProfiles.demo(),
        preferences: {Preferences.profilesPickerOnStart: 'false'},
      );
      expect(await root(), contains('tabs'));
      final profiles = services.profileControl;
      final rest = Completer<void>();
      profiles.onSwitched = (_) => rest.future;
      final done = profiles.switchTo(profiles.all.firstWhere((p) => p.id == 2));
      await pumpEventQueue();
      expect(resets(), isEmpty);
      // The car asks before the controller has told of the switch.
      expect(await root(), contains('tabs'));
      expect(resets(), [true]);
      rest.complete();
      await done;
      await pumpEventQueue();
      expect(resets(), [true]);
    });

    test('other services: the car starts over', () async {
      await start();
      await root();
      final other = await demoServices(empty: true);
      car.use(other);
      await pumpEventQueue();
      expect(resets(), [true]);
      final tabs = (await root())['tabs']! as List;
      expect((tabs[1] as Map)['items'], isEmpty);
    });
  });

  group('covers', () {
    test('a file as its path, a drawn cover not at all', () async {
      expect(await carPlayCover('/covers/a.jpg', width: 90), '/covers/a.jpg');
      expect(
        await carPlayCover('file:///covers/a%20b.jpg', width: 90),
        Uri.parse('file:///covers/a%20b.jpg').toFilePath(),
      );
      expect(await carPlayCover('demo:anything', width: 90), isNull);
    });

    test('one behind the stream proxy as bytes', () async {
      await HttpOverrides.runZoned(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((r) {
          if (r.uri.path == '/a') {
            r.response.add([1, 2, 3]);
          } else {
            r.response.statusCode = HttpStatus.notFound;
          }
          r.response.close();
        });
        final base = 'http://127.0.0.1:${server.port}';
        expect(await carPlayCover('$base/a', width: 90), [1, 2, 3]);
        expect(await carPlayCover('$base/b', width: 90), isNull);
      }, createHttpClient: _RealHttp().createHttpClient);
    });
  });
}

/// The test binding answers every request with 400; this one goes out.
class _RealHttp extends HttpOverrides {}

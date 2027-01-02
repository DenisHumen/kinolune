// SPDX-License-Identifier: MPL-2.0
//
// EXT-005: the library on an Apple Watch: pages of cards, the lock, the
// «just watch» mode, names of pictures and what the watch may keep. Starting
// a title is in watch_remote_test.dart.

import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/profiles/profile_controller.dart';
import 'package:kinolune/remote/watch_library.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/widgets/artwork_image.dart';

import 'support/test_app.dart';

typedef _Json = Map<String, Object?>;

MemoryPreferences _prefs({bool picker = false, String? justWatch}) {
  final p = MemoryPreferences();
  if (!picker) p.values[Preferences.profilesPickerOnStart] = 'false';
  if (justWatch != null) {
    p.values[Preferences.profileJustWatch(justWatch)] = 'true';
  }
  return p;
}

Future<WatchLibrary> _watch({
  FakeLibrary? library,
  LibraryProfiles? profiles,
  MemoryPreferences? preferences,
  FakeDeviceSync? sync,
  bool empty = false,
}) async {
  final s = await demoServices(
    library: library,
    profiles: profiles,
    preferences: preferences ?? _prefs(),
    sync: sync,
    empty: empty,
  );
  addTearDown(s.dispose);
  return WatchLibrary(s);
}

/// Nothing a watch must not get: an empty value, a path or an address.
void _clean(Object? value) {
  switch (value) {
    case final Map<Object?, Object?> m:
      m.values.forEach(_clean);
    case final List<Object?> l:
      l.forEach(_clean);
    case final String s:
      expect(s, isNot(anyOf(contains('/'), contains('127.0.0.1'))));
    default:
      expect(value, anyOf(isA<int>(), isA<bool>()));
  }
}

Future<_Json> _page(
  WatchLibrary w,
  String method, [
  Map<Object?, Object?> args = const {},
]) async {
  final a = (await w.answer(method, args))!;
  expect(a['ok'], isTrue, reason: '$method: $a');
  final page = a['page']! as _Json;
  if (method != 'art') _clean(page);
  return page;
}

Future<Object?> _no(
  WatchLibrary w,
  String method, [
  Map<Object?, Object?> args = const {},
]) async {
  final a = (await w.answer(method, args))!;
  expect(a['ok'], isFalse, reason: '$method: $a');
  expect(a, isNot(contains('page')));
  return a['no'];
}

List<_Json> _cards(_Json page, [String key = 'items']) =>
    (page[key]! as List).cast<_Json>();

Set<Object?> _ids(_Json page, [String key = 'items']) => {
  for (final c in _cards(page, key)) c['id'],
};

final _t0 = DateTime(2026, 11, 1);

LibraryItem _movie(int n, {String? title, String? poster, String? backdrop}) =>
    LibraryItem(
      id: 'm$n',
      kind: ItemKind.movie,
      title: title ?? 'Film ${n.toString().padLeft(3, '0')}',
      year: 2000,
      filePath: '/media/film$n.mkv',
      durationMs: 6000000,
      posterUrl: poster,
      backdropUrl: backdrop,
      addedAt: _t0.add(Duration(hours: n)),
    );

LibraryItem _show({String? poster, String? backdrop}) => LibraryItem(
  id: 's1',
  kind: ItemKind.show,
  title: 'Paper Coast',
  year: 2020,
  filePath: '/media/show',
  posterUrl: poster,
  backdropUrl: backdrop,
  addedAt: _t0,
);

LibraryItem _episode(int season, int n, {String? title, String? still}) =>
    LibraryItem(
      id: 'e${season}x$n',
      kind: ItemKind.episode,
      title: title ?? 'Part $n',
      showId: 's1',
      season: season,
      episode: n,
      filePath: '/media/show/$season/$n.mkv',
      durationMs: 3000000,
      backdropUrl: still,
    );

Progress _at(String id, int positionMs, int durationMs, {bool seen = false}) =>
    Progress(
      itemId: id,
      positionMs: positionMs,
      durationMs: durationMs,
      updatedAt: _t0,
      watched: seen,
    );

class _Cache implements ArtworkCache {
  final asked = <(String, int?)>[];

  @override
  String? cached(String url, {int? width}) => null;

  @override
  Future<String?> resolve(String url, {int? width}) async {
    asked.add((url, width));
    return url.contains('broken') ? null : '/cache/${asked.length}.jpg';
  }

  @override
  String? cachedScreen(String url, {required int width}) => null;

  @override
  Future<String?> resolveScreen(String url, {required int width}) =>
      resolve(url, width: width);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the hash is FNV-1a 64', () {
    expect(watchHash(''), 'cbf29ce484222325');
    expect(watchHash('a'), 'af63dc4c8601ec8c');
    expect(watchHash('foobar'), '85944171f73967e8');
  });

  group('the demo library', () {
    test('home', () async {
      final w = await _watch();
      final home = await _page(w, 'home');
      expect(home['sections'], ['movies', 'shows', 'recent']);
      expect(home['search'], isTrue);
      expect(home['keep'], isTrue);
      expect(home['scope'], matches(RegExp(r'^[0-9a-f]{16}$')));
      final cards = _cards(home, 'continue');
      expect(cards, hasLength(WatchLibrary.continueLimit));
      expect(cards.first['id'], 'movie-the-quiet-orbit');
      expect(cards.first['pct'], 42);
      expect(cards.first['leftMs'], greaterThan(0));
      expect(cards.first, isNot(contains('art')), reason: 'drawn art');
      expect(cards[1]['id'], 'show-moonlit-bureau-s2e4');
      expect(cards[1]['title'], 'Moonlit Bureau');
      expect(cards[1]['name'], isNotEmpty);
      expect((cards[1]['season'], cards[1]['episode']), (2, 4));
      expect(cards[1], isNot(contains('year')));
    });

    test('lists, a show and its episodes', () async {
      final w = await _watch();
      final movies = await _page(w, 'list', {'of': 'movies', 'offset': 0});
      final titles = [for (final c in _cards(movies)) c['title']! as String];
      expect(titles, contains('Harbor Lights'));
      expect(movies['total'], titles.length);
      for (final c in _cards(movies)) {
        expect(c, isNot(contains('pct')), reason: 'progress is not read');
      }
      final show = await _page(w, 'title', {'id': 'show-signal-fires'});
      expect((show['card']! as _Json)['kind'], 'show');
      // After the watched third episode.
      final play = show['play']! as _Json;
      expect(play['id'], 'show-signal-fires-s1e4');
      expect(play, isNot(contains('pct')));
      final season = (show['seasons']! as List).cast<_Json>().first;
      final episodes = await _page(w, 'episodes', {
        'id': 'show-signal-fires',
        'season': season['n'],
        'offset': 0,
      });
      expect(episodes['total'], season['count']);
      expect(_cards(episodes)[2]['seen'], isTrue);
      expect(_cards(episodes)[3], isNot(contains('seen')));
    });

    test('drawn art is no picture', () async {
      final w = await _watch();
      final art = await _page(w, 'art', {
        'items': [
          {'id': 'movie-harbor-lights', 'key': 'k'},
        ],
        'shape': 'poster',
        'max': 45000,
      });
      expect(art, {
        'files': <String, String>{},
        'none': ['k'],
        'stale': <String>[],
      });
    });

    test('the bundled posters of the open films', () async {
      final w = await _watch(
        library: FakeLibrary.demo(
          scanStepDelay: Duration.zero,
          openFilms: true,
        ),
      );
      final page = await _page(w, 'list', {'of': 'movies', 'offset': 0});
      final card = _cards(page).firstWhere((c) => c.containsKey('art'));
      final art = await _page(w, 'art', {
        'items': [
          {'id': card['id'], 'key': card['art']},
        ],
        'shape': 'poster',
        'max': 45000,
      });
      final files = art['files']! as Map<String, String>;
      expect(files.keys, [card['art']]);
      expect(files.values.single, startsWith('asset:assets/'));
    });
  });

  test('what is not a library call', () async {
    final w = await _watch();
    for (final m in ['refresh', 'key', 'select', 'devices', 'start', 'eject']) {
      expect(await w.answer(m, const {}), isNull);
    }
  });

  group('pages', () {
    late WatchLibrary w;

    setUp(() async {
      w = await _watch(
        library: FakeLibrary.items([
          // Newest first, as the core gives them: the fake does not sort.
          for (var n = 45; n >= 1; n--) _movie(n),
          _show(),
          for (var n = 1; n <= 32; n++) _episode(1, n),
          _episode(0, 1),
          const LibraryItem(
            id: 't1',
            kind: ItemKind.track,
            title: 'Film song',
            filePath: '/media/song.flac',
          ),
        ]),
      );
    });

    test('borders', () async {
      Future<(int, Object?)> list(int offset) async {
        final p = await _page(w, 'list', {'of': 'movies', 'offset': offset});
        expect(p['offset'], offset);
        return (_cards(p).length, p['total']);
      }

      expect(await list(0), (20, 45));
      expect(await list(40), (5, 45));
      expect(await list(45), (0, 45));
      expect(await list(1000), (0, 45));
      final second = await _page(w, 'list', {'of': 'movies', 'offset': 20});
      expect(_cards(second).first['id'], 'm21', reason: 'by title');
      expect(await _no(w, 'list', {'of': 'movies', 'offset': -1}), 'gone');
      expect(await _no(w, 'list', {'of': 'family', 'offset': 0}), 'gone');
    });

    test('recent has films and shows, newest first', () async {
      final p = await _page(w, 'list', {'of': 'recent', 'offset': 0});
      expect(_cards(p), hasLength(20));
      expect(p['total'], 20);
      expect(_cards(p).first['id'], 'm45');
    });

    test('seasons and episodes', () async {
      final show = await _page(w, 'title', {'id': 's1'});
      expect(show['seasons'], [
        {'n': 1, 'count': 32},
        {'n': 0, 'count': 1},
      ]);
      expect((show['play']! as _Json)['id'], 'e1x1');
      Future<_Json> episodes(int season, int offset) => _page(w, 'episodes', {
        'id': 's1',
        'season': season,
        'offset': offset,
      });
      expect(_cards(await episodes(1, 0)), hasLength(30));
      expect(_cards(await episodes(1, 30)), hasLength(2));
      expect((await episodes(1, 30))['total'], 32);
      expect(_ids(await episodes(0, 0)), {'e0x1'});
      expect(
        await _no(w, 'episodes', {'id': 's1', 'season': 7, 'offset': 0}),
        'gone',
      );
      expect(
        await _no(w, 'episodes', {'id': 'm1', 'season': 1, 'offset': 0}),
        'gone',
      );
    });

    test('an episode opens its show, with itself to play', () async {
      final show = await _page(w, 'title', {'id': 's1'});
      final page = await _page(w, 'title', {'id': 'e1x3'});
      expect(page['card'], show['card']);
      expect(page['seasons'], show['seasons']);
      final play = page['play']! as _Json;
      expect((play['id'], play['kind']), ('e1x3', 'episode'));
      expect((play['season'], play['episode']), (1, 3));
      expect(play['title'], 'Paper Coast');
    });

    test('search finds films and shows only', () async {
      final p = await _page(w, 'search', {'q': ' film '});
      expect(_cards(p), hasLength(20));
      expect((p['offset'], p['total']), (0, 20));
      expect({for (final c in _cards(p)) c['kind']}, {'movie'});
      expect(_ids(await _page(w, 'search', {'q': 'coast'})), {'s1'});
      expect(_cards(await _page(w, 'search', {'q': 'part 3'})), isEmpty);
      expect(await _no(w, 'search', {'q': '  '}), 'gone');
      expect(await _no(w, 'search', {'q': 'x' * 81}), 'gone');
    });

    test('no tracks and nothing unknown', () async {
      await w.services.library.saveProgress(_at('t1', 50000, 100000));
      await (w.services.library as LibraryLists).setFavorite('t1', true);
      final home = await _page(w, 'home');
      expect(home['sections'], isNot(contains('favorites')));
      expect(_ids(home, 'continue'), isNot(contains('t1')));
      expect(await _no(w, 'title', {'id': 't1'}), 'gone');
      expect(await _no(w, 'title', {'id': 'm999'}), 'gone');
      expect(await _no(w, 'title'), 'gone');
      expect(await w.startable('t1'), isNull);
      expect(await w.startable('s1'), isNull, reason: 'an episode plays');
      expect((await w.startable('e1x2'))!.id, 'e1x2');
      expect((await w.startable('m2'))!.id, 'm2');
    });
  });

  group('cards', () {
    test('long titles are cut by characters', () async {
      final family = '👨‍👩‍👧' * 100;
      final w = await _watch(
        library: FakeLibrary.items([
          _movie(1, title: family),
          _movie(2, title: 'y' * 80),
          _show(),
          _episode(1, 1, title: 'z' * 81),
        ]),
      );
      Future<_Json> card(String id) async =>
          (await _page(w, 'title', {'id': id}))['play']! as _Json;
      final long = (await card('m1'))['title']! as String;
      expect(long.characters.length, 80);
      expect(long, endsWith('👨‍👩‍👧…'));
      expect((await card('m2'))['title'], 'y' * 80);
      expect((await card('e1x1'))['name'], '${'z' * 79}…');
      expect((await card('e1x1'))['title'], 'Paper Coast');
    });

    test('progress: started, finished, watched, not started', () async {
      final w = await _watch(
        library: FakeLibrary.items(
          [for (var n = 1; n <= 5; n++) _movie(n)],
          progress: [
            _at('m1', 1500000, 6000000),
            _at('m2', 5900000, 6000000),
            _at('m3', 1500000, 6000000, seen: true),
            _at('m4', 0, 6000000),
          ],
        ),
      );
      Future<(Object?, Object?, Object?)> card(String id) async {
        final c = (await _page(w, 'title', {'id': id}))['card']! as _Json;
        expect(c['durMs'], 6000000);
        return (c['pct'], c['leftMs'], c['seen']);
      }

      expect(await card('m1'), (25, 4500000, null));
      expect(await card('m2'), (null, null, true));
      expect(await card('m3'), (null, null, true));
      expect(await card('m4'), (null, null, null));
      expect(await card('m5'), (null, null, null));
      expect(_ids(await _page(w, 'home'), 'continue'), {'m1'});
    });

    test('an entry hidden from Continue is not there', () async {
      final w = await _watch();
      final item = (await w.services.library.item('movie-the-quiet-orbit'))!;
      final at = (await w.services.library.progress(item.id))!.updatedAt;
      await w.services.continueHidden.hide(item, at);
      expect(
        _ids(await _page(w, 'home'), 'continue'),
        isNot(contains(item.id)),
      );
    });

    test('a show without episodes has nothing to play', () async {
      final w = await _watch(library: FakeLibrary.items([_show()]));
      final p = await _page(w, 'title', {'id': 's1'});
      expect(p.keys, ['card']);
      expect((await _page(w, 'home'))['sections'], ['shows', 'recent']);
    });
  });

  group('pictures', () {
    late _Cache cache;

    setUp(() => appArtworkCache = cache = _Cache());
    tearDown(() => appArtworkCache = null);

    const poster = 'https://img.example/p.jpg';
    const still = 'http://127.0.0.1:4000/token/still.jpg';

    Future<_Json> art(
      WatchLibrary w,
      List<(String, Object?)> items, {
      String shape = 'poster',
    }) => _page(w, 'art', {
      'items': [
        for (final (id, key) in items) {'id': id, 'key': key},
      ],
      'shape': shape,
      'max': 45000,
    });

    test('names do not change with the token of a process', () async {
      Future<_Json> card(String token, String library) async {
        final w = await _watch(
          library: FakeLibrary.items([
            _movie(1, poster: poster, backdrop: 'http://localhost:1/$token/b'),
          ]),
          sync: FakeDeviceSync(id: 'k', name: 'Phone')..library = library,
        );
        return (await _page(w, 'title', {'id': 'm1'}))['card']! as _Json;
      }

      final a = await card('one', 'lib1');
      expect(a['art'], '42c7a1aea514a98d');
      expect(a['wide'], watchHash('1|wide|lib1/m1'));
      expect(await card('two', 'lib1'), a);
      // A library made anew gives its rows the old numbers.
      expect((await card('two', 'lib2'))['wide'], isNot(a['wide']));
      expect((await card('two', 'lib2'))['art'], a['art']);
    });

    test('an episode: the poster of the show, its own still', () async {
      final w = await _watch(
        library: FakeLibrary.items([
          _show(poster: poster, backdrop: 'https://img.example/b.jpg'),
          _episode(1, 1, still: still),
          _episode(1, 2),
        ]),
      );
      Future<_Json> card(String id) async {
        final p = await _page(w, 'title', {'id': id});
        return p[id == 's1' ? 'card' : 'play']! as _Json;
      }

      final show = await card('s1');
      final first = await card('e1x1'), second = await card('e1x2');
      expect(first['art'], show['art']);
      expect(first['wide'], watchHash('1|wide|fakelibrary/e1x1'));
      expect(second['wide'], show['wide']);
      expect(
        await art(w, [('e1x1', first['wide'])], shape: 'wide'),
        containsPair('files', {first['wide']: still}),
      );
      // Two episodes of a show need its poster once.
      final both = await art(w, [('e1x1', show['art']), ('e1x2', show['art'])]);
      expect((both['files']! as Map).keys, [show['art']]);
    });

    test('files, none, stale', () async {
      final w = await _watch(
        library: FakeLibrary.items([
          _movie(1, poster: poster),
          _movie(2, poster: 'https://img.example/broken.jpg'),
          _movie(3, poster: 'file:///art/my%20poster.jpg'),
          _movie(4),
        ]),
      );
      String key(String url) => watchHash('1|poster|$url');
      final a = await art(w, [
        ('m1', key(poster)),
        ('m2', key('https://img.example/broken.jpg')),
        ('m3', key('file:///art/my%20poster.jpg')),
        ('m4', 'old4'),
      ]);
      expect(a['files'], {
        key(poster): '/cache/1.jpg',
        key('file:///art/my%20poster.jpg'): Uri.parse(
          'file:///art/my%20poster.jpg',
        ).toFilePath(),
      });
      expect(
        a['none'],
        unorderedEquals([key('https://img.example/broken.jpg'), 'old4']),
      );
      expect(a['stale'], isEmpty);
      expect(cache.asked.first, (poster, 180));
      final old = await art(w, [('m1', 'other'), ('m99', 'lost')]);
      expect(old['stale'], ['other']);
      expect(old['none'], ['lost']);
      expect(
        await _no(w, 'art', {'items': <Object?>[], 'shape': 'poster'}),
        'gone',
      );
    });
  });

  group('the lock', () {
    const adultPin = LibraryProfile(
      id: 1,
      syncId: 'default',
      name: '',
      hasPin: true,
    );
    const adult = LibraryProfile(id: 2, syncId: 'p-two', name: 'Two');
    const kidPin = LibraryProfile(
      id: 3,
      syncId: 'p-kid',
      name: 'Kid',
      isKid: true,
      hasPin: true,
    );

    /// What the watch may do with the first of [profiles] active.
    Future<(String?, bool)> gate(
      List<LibraryProfile> profiles, {
      bool picker = true,
    }) async {
      final w = await _watch(
        profiles: FakeProfiles(profiles: profiles, pins: {1: '1234'}),
        preferences: _prefs(picker: picker),
      );
      final privacy = await w.privacy();
      expect(privacy['locked'], w.gate == 'locked');
      expect(privacy['scope'], isNotNull);
      return (w.gate, privacy['keep']! as bool);
    }

    test('who may see the library', () async {
      expect(await gate([adult, kidPin]), (null, true), reason: 'no PIN');
      expect(await gate([adultPin, adult]), ('locked', false));
      // The choice is made; the PIN is asked again on the next start.
      expect(await gate([adultPin, adult], picker: false), (null, false));
      expect(await gate([kidPin, adult]), (null, true), reason: 'BUG-082');
    });

    test('no profiles: open, and nobody to name', () async {
      final w = await _watch();
      expect(w.gate, isNull);
      expect(await w.privacy(), {'keep': true, 'locked': false});
    });

    test('not loaded, first start', () async {
      final s = AppServices(
        library: FakeLibrary.demo(scanStepDelay: Duration.zero),
        secureStore: MemorySecureStore(),
        sync: FakeDeviceSync.demo(),
      );
      addTearDown(s.dispose);
      final early = WatchLibrary(s);
      expect(early.gate, 'starting');
      expect(await early.privacy(), isEmpty);
      expect(await _no(early, 'home'), 'starting');
      await s.init();
      expect(early.gate, isNull);
      final first = await _watch(empty: true);
      expect(first.services.onboardingPending, isTrue);
      expect(await _no(first, 'home'), 'locked');
      await first.services.completeOnboarding();
      final home = await _page(first, 'home');
      expect(home['sections'], isEmpty);
      expect(home['continue'], isEmpty);
    });

    test('App Lock closes every page', () async {
      final w = await _watch(profiles: FakeProfiles.demo());
      final c = w.services.profileControl;
      final sam = c.all.firstWhere((p) => p.syncId == 'p-sam');
      expect(await c.switchTo(sam), PinCheck.ok);
      expect(c.mayLeaveApp, isTrue);
      await c.setAppLock(true);
      expect(c.mayLeaveApp, isFalse);
      expect((await _page(w, 'home'))['keep'], isFalse);
      c.onBackground();
      for (final (method, args) in [
        ('home', <String, Object?>{}),
        ('list', {'of': 'movies', 'offset': 0}),
        ('title', {'id': 'movie-harbor-lights'}),
        ('search', {'q': 'harbor'}),
        ('art', <String, Object?>{}),
      ]) {
        expect(await _no(w, method, args), 'locked');
      }
    });

    test('Search Lock closes the search alone', () async {
      final w = await _watch(profiles: FakeProfiles.demo());
      final c = w.services.profileControl;
      await c.setSearchLock(true);
      expect((await _page(w, 'home'))['search'], isTrue);
      c.onBackground();
      expect((await _page(w, 'home'))['search'], isFalse);
      expect(await _no(w, 'search', {'q': 'harbor'}), 'gone');
    });

    test('each profile and library has its own scope', () async {
      final w = await _watch(profiles: FakeProfiles.demo());
      final c = w.services.profileControl;
      final one = (await w.privacy())['scope'];
      expect(one, watchHash('fakelibrary|1|default'));
      expect((await _page(w, 'home'))['scope'], one);
      await c.switchTo(c.all.firstWhere((p) => p.syncId == 'p-sam'));
      expect((await w.privacy())['scope'], isNot(one));
    });
  });

  group('the «just watch» mode', () {
    late WatchLibrary w;

    setUp(() async {
      final library = FakeLibrary.demo(scanStepDelay: Duration.zero);
      await library.setFavorite('movie-harbor-lights', true);
      await library.setFavorite('show-moonlit-bureau', true);
      w = await _watch(
        library: library,
        profiles: FakeProfiles.demo(),
        preferences: _prefs(justWatch: 'p-sam'),
      );
      final c = w.services.profileControl;
      await c.switchTo(c.all.firstWhere((p) => p.syncId == 'p-sam'));
      expect(c.justWatchActive, isTrue);
    });

    test('only its one screen', () async {
      final home = await _page(w, 'home');
      expect(home['sections'], ['favorites']);
      expect(home['search'], isFalse);
      expect(_cards(home, 'continue'), isNotEmpty);
      final favorites = await _page(w, 'list', {
        'of': 'favorites',
        'offset': 0,
      });
      expect(_ids(favorites), {'movie-harbor-lights', 'show-moonlit-bureau'});
      for (final of in ['movies', 'shows', 'recent']) {
        expect(await _no(w, 'list', {'of': of, 'offset': 0}), 'gone');
      }
      expect(await _no(w, 'search', {'q': 'harbor'}), 'gone');
      expect(
        await _no(w, 'episodes', {
          'id': 'show-moonlit-bureau',
          'season': 1,
          'offset': 0,
        }),
        'gone',
      );
      final show = await _page(w, 'title', {'id': 'show-moonlit-bureau'});
      expect(show, isNot(contains('seasons')));
      expect((show['play']! as _Json)['id'], 'show-moonlit-bureau-s2e4');
      // The show of this one is not on the screen: only the episode is told.
      final page = await _page(w, 'title', {'id': 'show-signal-fires-s1e4'});
      expect(page.keys, ['card', 'play']);
      expect((page['card']! as _Json)['id'], 'show-signal-fires-s1e4');
      expect(page['play'], page['card']);
    });

    test('what may be started', () async {
      for (final id in [
        'movie-harbor-lights', // a favourite
        'movie-the-quiet-orbit', // Continue
        'show-signal-fires-s1e4', // Up Next
        'show-moonlit-bureau-s2e4', // chosen for a favourite show
      ]) {
        expect((await w.startable(id))?.id, id);
      }
      for (final id in ['movie-low-tide', 'show-moonlit-bureau-s1e1']) {
        expect(await w.services.library.item(id), isNotNull);
        expect(await w.startable(id), isNull);
        expect(await _no(w, 'title', {'id': id}), 'gone');
      }
    });

    test('the first episode of a favourite show nobody began', () async {
      final library = w.services.library as FakeLibrary;
      final shows = await library.shows().first;
      for (final s in shows) {
        await library.setFavorite(s.id, true);
      }
      for (final s in shows) {
        final play = (await _page(w, 'title', {'id': s.id}))['play']! as _Json;
        expect((await w.startable('${play['id']}'))?.id, play['id']);
      }
    });
  });
}

// SPDX-License-Identifier: MPL-2.0
//
// Handoff between Apple devices (UI-082): the key a title goes by, what is
// offered and when the offer ends, and what a title of another device opens
// here. The channel is mocked; the native side has tests of its own
// (TitleHandoffTests).

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/platform/app_links.dart';
import 'package:kinolune/platform/title_handoff.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/screens/show_detail_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' show PlayerScreen;
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

const _channel = MethodChannel('app.kinolune/title_handoff');
const _length = 6000000;
const _hour = 3600000;

const _items = [
  LibraryItem(
    id: 'm1',
    kind: ItemKind.movie,
    title: 'One',
    filePath: '/media/m1.mkv',
    tmdbId: 7,
    durationMs: _length,
  ),
  LibraryItem(
    id: 'm2',
    kind: ItemKind.movie,
    title: 'Two',
    filePath: '/media/m2.mkv',
    durationMs: _length,
  ),
  LibraryItem(
    id: 's1',
    kind: ItemKind.show,
    title: 'Three',
    filePath: '/media/s1',
    tmdbId: 42,
  ),
  // The same number as the film: kinds do not mix.
  LibraryItem(
    id: 's2',
    kind: ItemKind.show,
    title: 'Four',
    filePath: '/media/s2',
    tmdbId: 7,
  ),
  LibraryItem(
    id: 'e1',
    kind: ItemKind.episode,
    title: 'Five',
    filePath: '/media/s1/e1.mkv',
    showId: 's1',
    season: 2,
    episode: 5,
    durationMs: _length,
  ),
  LibraryItem(
    id: 't1',
    kind: ItemKind.track,
    title: 'Six',
    filePath: '/media/t1.mp3',
    tmdbId: 7,
  ),
];

/// What the native side was told.
class _System {
  final calls = <(String, Map<Object?, Object?>?)>[];

  Map<Object?, Object?>? get offered {
    final last = calls.lastOrNull;
    return last?.$1 == 'set' ? last!.$2 : null;
  }

  Future<Object?> handle(MethodCall call) async {
    calls.add((call.method, call.arguments as Map<Object?, Object?>?));
    return null;
  }
}

void main() {
  tearDown(AppLinkQueue.instance.reset);

  _System connect(WidgetTester t) {
    final system = _System();
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, system.handle);
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
    return system;
  }

  FakePlayerEngine newEngine() =>
      FakePlayerEngine(loadedDuration: const Duration(milliseconds: _length));

  /// An app of [_items], the engines of its players in order, and the service
  /// on a clock of its own.
  Future<
    ({
      AppServices services,
      List<FakePlayerEngine> engines,
      FakeDeviceSync sync,
      TitlePages pages,
      _System system,
      void Function(Duration) wait,
    })
  >
  app(WidgetTester t, {FakeProfiles? profiles}) async {
    final engines = <FakePlayerEngine>[];
    final sync = FakeDeviceSync.demo();
    final services = await demoServices(
      library: FakeLibrary.items(_items),
      sync: sync,
      profiles: profiles,
      engineFactory: ({bool video = true}) {
        final engine = newEngine();
        if (video) engines.add(engine);
        return engine;
      },
    );
    final system = connect(t);
    final pages = TitlePages();
    var now = DateTime(2030);
    final handoff = TitleHandoff(
      services,
      supported: true,
      pages: pages,
      clock: () => now,
    )..start();
    addTearDown(handoff.dispose);
    return (
      services: services,
      engines: engines,
      sync: sync,
      pages: pages,
      system: system,
      wait: (Duration d) => now = now.add(d),
    );
  }

  group('the key', () {
    final library = FakeLibrary.items(_items);

    test('is the one of the sync, both ways', () async {
      for (final (id, key) in [
        ('m1', 'tmdb:movie:7'),
        ('s1', 'tmdb:tv:42'),
        ('s2', 'tmdb:tv:7'),
        ('e1', 'tmdb:episode:42:2:5'),
      ]) {
        expect(await handoffKey(library, id), key);
        expect(isHandoffKey(key), isTrue);
        expect((await titleOfHandoffKey(library, key))!.id, id);
      }
    });

    test('is missing where nothing says what the title is', () async {
      for (final id in ['m2', 't1', 'gone', 'family:tmdb:movie:7']) {
        expect(await handoffKey(library, id), isNull, reason: id);
      }
    });

    test('finds nothing rather than something alike', () async {
      for (final key in [
        'tmdb:movie:42',
        'tmdb:episode:42:2:6',
        'tmdb:episode:42:1:5',
        'tmdb:episode:7:2:5',
        'tmdb:person:7',
        '',
      ]) {
        expect(await titleOfHandoffKey(library, key), isNull, reason: key);
      }
    });
  });

  group('the offer', () {
    testWidgets('of a page lasts while the page does', (t) async {
      final a = await app(t);
      expect(a.system.calls, isEmpty);
      final page = Object();
      a.pages.show(page, a.services, 'm1');
      await t.pump();
      expect(a.system.offered, {'key': 'tmdb:movie:7'});
      a.pages.hide(page);
      await t.pump();
      expect(a.system.calls.last.$1, 'clear');
    });

    testWidgets('is none for a title without a key or of the demo', (t) async {
      final a = await app(t);
      a.pages.show(Object(), a.services, 'm2');
      a.pages.show(Object(), await demoServices(), 'm1');
      await t.pump();
      expect(a.system.calls, isEmpty);
    });

    testWidgets('of a film says where it is, not every second', (t) async {
      final a = await app(t);
      a.pages.show(Object(), a.services, 's1');
      await t.pump();
      final film = newEngine();
      a.services.handoff.engineFactory(({bool video = true}) => film)();
      a.services.handoff.begin('m1', 0);
      await t.pump();
      // Nothing is open yet: still the page.
      expect(a.system.offered, {'key': 'tmdb:tv:42'});
      await film.open(['x'], start: const Duration(minutes: 5));
      await t.pump();
      expect(a.system.offered, {
        'key': 'tmdb:movie:7',
        'position': 300000,
        'at': DateTime(2030).millisecondsSinceEpoch,
        'rate': 1.0,
        'playing': true,
        'duration': _length,
      });

      var count = a.system.calls.length;
      for (var i = 0; i < 9; i++) {
        a.wait(const Duration(seconds: 1));
        film.advance(const Duration(seconds: 1));
      }
      await t.pump();
      expect(a.system.calls.length, count);
      a.wait(const Duration(seconds: 1));
      film.advance(const Duration(seconds: 1));
      await t.pump();
      expect(a.system.calls.length, ++count);
      expect(a.system.offered!['position'], 310000);

      // A seek and a pause at once.
      film.advance(const Duration(minutes: 1));
      await t.pump();
      expect(a.system.calls.length, ++count);
      expect(a.system.offered!['position'], 370000);
      film.emit((s) => s.copyWith(playing: false));
      await t.pump();
      expect(a.system.calls.length, ++count);
      expect(a.system.offered!['playing'], isFalse);

      // The end of the film is no place to go on from: the page again.
      film.finish();
      await t.pump();
      expect(a.system.offered, {'key': 'tmdb:tv:42'});
      a.services.handoff.end();
      await t.pump();
      expect(a.system.offered, {'key': 'tmdb:tv:42'});
    });

    testWidgets('ends with a PIN on the profile and comes back', (t) async {
      final a = await app(t, profiles: FakeProfiles());
      final control = a.services.profileControl;
      a.pages.show(Object(), a.services, 'm1');
      await t.pump();
      expect(a.system.offered, isNotNull);
      await control.setPin(control.active!.id, '2468');
      await t.pump();
      expect(a.system.calls.last.$1, 'clear');
      await control.setPin(control.active!.id, null);
      await t.pump();
      expect(a.system.offered, isNotNull);
    });

    testWidgets('ends with App Lock', (t) async {
      final a = await app(
        t,
        profiles: FakeProfiles(
          profiles: const [
            LibraryProfile(id: 1, syncId: 'default', name: 'Alex'),
            LibraryProfile(id: 2, syncId: 'p-sam', name: 'Sam'),
          ],
        ),
      );
      final control = a.services.profileControl;
      await control.setPin(2, '2468');
      a.pages.show(Object(), a.services, 'm1');
      await t.pump();
      expect(a.system.offered, isNotNull);
      await control.setAppLock(true);
      await t.pump();
      expect(a.system.calls.last.$1, 'clear');
    });

    testWidgets('is never of a kid', (t) async {
      final a = await app(
        t,
        profiles: FakeProfiles(
          profiles: const [
            LibraryProfile(id: 1, syncId: 'default', name: 'Kim', isKid: true),
          ],
        ),
      );
      a.pages.show(Object(), a.services, 'm1');
      await t.pump();
      expect(a.system.calls, isEmpty);
    });

    testWidgets('ends when a kid takes over during a film', (t) async {
      const kid = LibraryProfile(
        id: 2,
        syncId: 'p-kim',
        name: 'Kim',
        isKid: true,
      );
      final a = await app(
        t,
        profiles: FakeProfiles(
          profiles: const [
            LibraryProfile(id: 1, syncId: 'default', name: 'Alex'),
            kid,
          ],
        ),
      );
      final film = newEngine();
      a.services.handoff.engineFactory(({bool video = true}) => film)();
      a.services.handoff.begin('m1', 0);
      await film.open(['x']);
      await t.pump();
      expect(a.system.offered!['key'], 'tmdb:movie:7');
      await a.services.profileControl.switchTo(kid);
      await t.pump();
      expect(a.system.calls.last.$1, 'clear');
      // The film goes on, and says nothing.
      a.wait(const Duration(minutes: 1));
      film.advance(const Duration(minutes: 1));
      await t.pump();
      expect(a.system.calls.last.$1, 'clear');
      a.services.handoff.end();
      await t.pump();
    });

    testWidgets('follows the pages of the app', (t) async {
      setSurface(t, const Size(1280, 800));
      final a = await app(t);
      final pages = TitlePages.instance;
      await t.pumpWidget(testApp(a.services));
      await settle(t);
      expect(pages.frontOf(a.services), isNull);
      final shell = t.state<AppShellState>(
        find.byType(AppShell, skipOffstage: false),
      );
      openAppLink(shell, const ItemLink('s1')).ignore();
      await settle(t);
      expect(pages.frontOf(a.services), 's1');
      // Another section, and back.
      shell.select(Section.movies);
      await settle(t);
      expect(pages.frontOf(a.services), isNull);
      shell.select(Section.home);
      await settle(t);
      expect(pages.frontOf(a.services), 's1');
      shell.navigatorOf(Section.home)!.popUntil((r) => r.isFirst);
      await settle(t);
      expect(pages.frontOf(a.services), isNull);
    });
  });

  group('a title of another device', () {
    final at = DateTime(2025).millisecondsSinceEpoch;

    Future<void> open(WidgetTester t, String link) async {
      openAppLink(
        t.state<AppShellState>(find.byType(AppShell, skipOffstage: false)),
        AppLink.parse(link)!,
      ).ignore();
      await settle(t);
    }

    Future<void> close(WidgetTester t) async {
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    }

    test('is a link', () {
      final page = AppLink.parse('kinolune://handoff?key=tmdb:tv:42');
      expect((page! as TitleHandoffLink).key, 'tmdb:tv:42');
      expect((page as TitleHandoffLink).film, isNull);
      final film = AppLink.parse(
        'kinolune://handoff?key=tmdb:episode:42:2:5&t=70000&at=1005000',
      );
      expect((film! as TitleHandoffLink).film, (ms: 70000, at: 1005000));
      for (final bad in ['', '?key=', '?key=m1', '/x?key=tmdb:tv:42']) {
        expect(AppLink.parse('kinolune://handoff$bad'), isNull, reason: bad);
      }
    });

    testWidgets('opens its page', (t) async {
      setSurface(t, const Size(1280, 800));
      final a = await app(t);
      await t.pumpWidget(testApp(a.services, section: Section.movies));
      await settle(t);
      await open(t, 'kinolune://handoff?key=tmdb:movie:7');
      expect(find.byType(MovieDetailScreen), findsOneWidget);
      await open(t, 'kinolune://handoff?key=tmdb:tv:42');
      expect(find.byType(ShowDetailScreen), findsOneWidget);
      expect(find.byType(PlayerScreen), findsNothing);
      await close(t);
    });

    testWidgets('that is not here says so and opens nothing', (t) async {
      setSurface(t, const Size(1280, 800));
      final a = await app(t);
      await t.pumpWidget(testApp(a.services, section: Section.movies));
      await settle(t);
      await open(t, 'kinolune://handoff?key=tmdb:movie:42&t=5000&at=$at');
      expect(find.byKey(const ValueKey('handoff-not-here')), findsOneWidget);
      expect(find.byType(PlayerScreen), findsNothing);
      expect(find.byType(MovieDetailScreen), findsNothing);
      await close(t);
    });

    testWidgets('plays from its position', (t) async {
      setSurface(t, const Size(1280, 800));
      final a = await app(t);
      await a.services.library.saveProgress(
        Progress(
          itemId: 'm1',
          positionMs: 600000,
          durationMs: _length,
          updatedAt: DateTime.fromMillisecondsSinceEpoch(at - _hour),
        ),
      );
      await t.pumpWidget(testApp(a.services));
      await settle(t);
      await open(t, 'kinolune://handoff?key=tmdb:movie:7&t=1800000&at=$at');
      expect(a.engines.last.calls.first, 'open:1:0:1800000:true');
      await close(t);
    });

    testWidgets('does not undo what was watched here since', (t) async {
      setSurface(t, const Size(1280, 800));
      final a = await app(t);
      await a.services.library.saveProgress(
        Progress(
          itemId: 'm1',
          positionMs: 2400000,
          durationMs: _length,
          updatedAt: DateTime.fromMillisecondsSinceEpoch(at + _hour),
        ),
      );
      await t.pumpWidget(testApp(a.services));
      await settle(t);
      await open(t, 'kinolune://handoff?key=tmdb:movie:7&t=1800000&at=$at');
      expect(a.engines.last.calls.first, 'open:1:0:2400000:true');
      await close(t);
    });

    testWidgets('the newest of it and the sync wins', (t) async {
      final a = await app(t);
      final item = (await a.services.library.item('m1'))!;
      Future<int> start(int stamp, {required bool remote}) {
        a.sync.points['m1'] = ResumeHint(
          positionMs: 3000000,
          durationMs: _length,
          deviceId: 'kdemo-tv',
          remote: remote,
          stampMs: stamp,
        );
        return a.services.handoff.startPosition(
          item,
          1800000,
          requestedAtMs: at,
        );
      }

      expect(await start(at - 1, remote: true), 1800000);
      expect(await start(at + 1, remote: true), 3000000);
      expect(await start(at + 1, remote: false), 3000000);
    });

    testWidgets('goes on in the player that has it open', (t) async {
      setSurface(t, const Size(1280, 800));
      final a = await app(t);
      await t.pumpWidget(testApp(a.services));
      await settle(t);
      await open(t, 'kinolune://handoff?key=tmdb:movie:7&t=60000&at=$at');
      expect(find.byType(PlayerScreen), findsOneWidget);
      final later = DateTime.now().millisecondsSinceEpoch + _hour;
      // Progress saved here is older than what comes now.
      await a.services.library.saveProgress(
        Progress(
          itemId: 'm1',
          positionMs: 60000,
          durationMs: _length,
          updatedAt: DateTime.fromMillisecondsSinceEpoch(at),
        ),
      );
      a.engines.last.emit((s) => s.copyWith(playing: false));
      await open(t, 'kinolune://handoff?key=tmdb:movie:7&t=1800000&at=$later');
      expect(find.byType(PlayerScreen), findsOneWidget);
      expect(a.engines.last.state.value.position.inMilliseconds, 1800000);
      expect(a.engines.last.state.value.playing, isTrue);
      await close(t);
    });

    testWidgets('two in a row: one player, of the last', (t) async {
      setSurface(t, const Size(1280, 800));
      final a = await app(t);
      await t.pumpWidget(testApp(a.services));
      await settle(t);
      final shell = t.state<AppShellState>(
        find.byType(AppShell, skipOffstage: false),
      );
      for (final key in ['tmdb:movie:7', 'tmdb:episode:42:2:5']) {
        final link = 'kinolune://handoff?key=$key&t=1800000&at=$at';
        openAppLink(shell, AppLink.parse(link)!).ignore();
      }
      await settle(t, 30);
      expect(find.byType(PlayerScreen, skipOffstage: false), findsOneWidget);
      expect(a.services.handoff.playingItemId, 'e1');
      // The first one may not have got as far as an engine.
      expect(a.engines.where((e) => !e.disposed), hasLength(1));
      expect(a.engines.last.calls.first, 'open:1:0:1800000:true');
      await close(t);
    });

    testWidgets('takes the place of another film', (t) async {
      setSurface(t, const Size(1280, 800));
      final a = await app(t);
      await t.pumpWidget(testApp(a.services));
      await settle(t);
      await open(t, 'kinolune://handoff?key=tmdb:movie:7&t=60000&at=$at');
      await open(
        t,
        'kinolune://handoff?key=tmdb:episode:42:2:5&t=1800000&at=$at',
      );
      await settle(t);
      expect(a.engines, hasLength(2));
      expect(a.engines.first.disposed, isTrue);
      expect(find.byType(PlayerScreen), findsOneWidget);
      expect(a.services.handoff.playingItemId, 'e1');
      expect(a.engines.last.calls.first, 'open:1:0:1800000:true');
      await close(t);
    });
  });
}

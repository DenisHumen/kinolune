// SPDX-License-Identifier: MPL-2.0
//
// The library for Siri, Shortcuts and Spotlight (UI-077): what of it goes to
// the system, that only changes go, and when all of it goes away. The channel
// is mocked; the native side has tests of its own (SystemIndexTests).

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/platform/system_index.dart';
import 'package:kinolune/services/app_services.dart';

import 'support/test_app.dart';

const _channel = MethodChannel('app.kinolune/system_index');

LibraryItem _film(
  String id, {
  String? title,
  String? original,
  int? year,
  String? poster,
}) => LibraryItem(
  id: id,
  kind: ItemKind.movie,
  title: title ?? id,
  originalTitle: original,
  year: year,
  filePath: '/media/$id.mkv',
  posterUrl: poster,
);

/// The native side: the catalog it would hold.
class _System {
  final titles = <String, Map<Object?, Object?>>{};
  List<Object?> suggested = const [];
  final calls = <String>[];
  final updates = <Map<Object?, Object?>>[];

  /// The next call of this name fails.
  String? failing;

  Future<Object?> handle(MethodCall call) async {
    calls.add(call.method);
    if (failing == call.method) {
      failing = null;
      throw PlatformException(code: call.method);
    }
    switch (call.method) {
      case 'supported':
        return true;
      case 'state':
        return [
          for (final t in titles.values)
            {
              for (final MapEntry(:key, :value) in t.entries)
                if (value != null) key: value,
            },
        ];
      case 'clear':
        titles.clear();
        suggested = const [];
      case 'update':
        final change = call.arguments as Map<Object?, Object?>;
        updates.add(change);
        (change['remove'] as List?)?.forEach(titles.remove);
        final taken = <String>[];
        for (final item in (change['items'] as List? ?? const [])) {
          final t = Map<Object?, Object?>.of(item as Map<Object?, Object?>);
          final id = t['id']! as String;
          final picture = t.remove('poster');
          if (picture != null) {
            taken.add(id);
          } else if (titles[id]?['art'] != t['art']) {
            t['art'] = null;
          }
          titles[id] = t;
        }
        suggested = change['suggested'] as List? ?? suggested;
        return taken;
    }
    return null;
  }
}

void main() {
  Future<void> settle(WidgetTester t) =>
      t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));

  void connect(WidgetTester t, _System system) {
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, system.handle);
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
  }

  Future<SystemIndex> started(
    WidgetTester t,
    AppServices services,
    _System system, {
    Future<Object?> Function(String url, {required bool fetch})? poster,
  }) async {
    connect(t, system);
    final index = SystemIndex(
      services,
      supported: true,
      delay: const Duration(milliseconds: 10),
      pause: const Duration(milliseconds: 10),
      retry: const Duration(milliseconds: 50),
      poster: poster ?? (_, {required fetch}) async => null,
    );
    addTearDown(index.dispose);
    await t.runAsync(index.start);
    await settle(t);
    return index;
  }

  FakeLibrary libraryOf(AppServices s) => s.library as FakeLibrary;

  testWidgets('films and shows go, episodes and tracks do not', (t) async {
    final services = await demoServices();
    final system = _System();
    await started(t, services, system);
    final (films, shows) = (await t.runAsync(
      () async => (
        await services.library.movies().first,
        await services.library.shows().first,
      ),
    ))!;
    expect(system.titles.keys.toSet(), {
      for (final i in films.followedBy(shows)) i.id,
    });
    expect(system.titles[shows.first.id]!['show'], isTrue);
    // Nothing but what the system shows: no path, no address, no progress.
    expect(system.titles['movie-harbor-lights']!.keys, {
      'id',
      'title',
      'original',
      'year',
      'show',
      'art',
    });
    // What was started comes first in «Play …».
    expect(system.suggested.take(5), contains('movie-the-quiet-orbit'));
    expect(system.suggested.toSet().length, system.suggested.length);
  });

  testWidgets('only a change goes over, and a restart sends nothing', (
    t,
  ) async {
    final services = await demoServices();
    final system = _System();
    final first = await started(t, services, system);
    system.updates.clear();

    await t.runAsync(
      () async => libraryOf(services).addItems([
        _film('m-new', title: 'New One', original: 'New One', year: 2031),
      ]),
    );
    await settle(t);
    final sent = [
      for (final u in system.updates) ...(u['items'] as List? ?? const []),
    ];
    expect([for (final i in sent) (i as Map)['id']], ['m-new']);
    // The same name twice is one.
    expect(system.titles['m-new']!['original'], isNull);

    // The catalog stays when the app closes.
    first.dispose();
    await settle(t);
    expect(system.calls, isNot(contains('clear')));
    system.updates.clear();
    await started(t, services, system);
    expect(system.updates.where((u) => u.containsKey('items')), isEmpty);
  });

  testWidgets('a title that left the library leaves the system', (t) async {
    final services = await demoServices();
    final system = _System();
    system.titles['m-gone'] = {'id': 'm-gone', 'title': 'Gone', 'show': false};
    await started(t, services, system);
    expect(system.titles, isNot(contains('m-gone')));
    expect(system.titles, isNotEmpty);
  });

  testWidgets('a big library goes in small batches', (t) async {
    final services = await demoServices(empty: true);
    libraryOf(services).addItems([for (var i = 0; i < 250; i++) _film('m$i')]);
    final system = _System();
    await started(t, services, system);
    expect(system.titles, hasLength(250));
    expect(
      [
        for (final u in system.updates)
          if (u['items'] case final List<Object?> items) items.length,
      ],
      [100, 100, 50],
    );
    expect(system.suggested, hasLength(SystemIndex.suggestions));
  });

  testWidgets('posters follow the names and are taken once', (t) async {
    final services = await demoServices(empty: true);
    libraryOf(services).addItems([
      _film('here', poster: 'https://img/here.jpg'),
      _film('far', poster: 'https://img/far.jpg'),
      _film('none', poster: 'https://img/none.jpg'),
      _film('bare'),
    ]);
    final asked = <(String, bool)>[];
    final system = _System();
    await started(
      t,
      services,
      system,
      poster: (url, {required fetch}) async {
        asked.add((url, fetch));
        if (url.endsWith('here.jpg')) return '/cache/here';
        return url.endsWith('far.jpg') && fetch ? '/cache/far' : null;
      },
    );
    expect(system.titles['here']!['art'], isNotNull);
    expect(system.titles['far']!['art'], isNotNull);
    expect(system.titles['none']!['art'], isNull);
    expect((system.updates.first['items']! as List).length, 4);
    expect(
      (system.updates.first['items']! as List).any(
        (i) => (i as Map).containsKey('poster'),
      ),
      isFalse,
    );
    // Only what is not on the device is fetched.
    expect(asked, isNot(contains(('https://img/here.jpg', true))));

    asked.clear();
    await t.runAsync(
      () async => libraryOf(services).addItems([_film('later')]),
    );
    await settle(t);
    expect(system.titles, contains('later'));
    expect(asked, isEmpty);
  });

  testWidgets('big pictures do not pile up in one message', (t) async {
    final services = await demoServices(empty: true);
    libraryOf(services).addItems([
      for (var i = 0; i < 5; i++) _film('m$i', poster: 'https://img/$i.jpg'),
    ]);
    final system = _System();
    await started(
      t,
      services,
      system,
      poster: (_, {required fetch}) async =>
          Uint8List(SystemIndex.posterBytes ~/ 2),
    );
    expect(
      [
        for (final u in system.updates)
          if (u['items'] case final List<Object?> items)
            if ((items.first! as Map).containsKey('poster')) items.length,
      ],
      [2, 2, 1],
    );
    expect(system.titles.values.map((t) => t['art']), everyElement(isNotNull));
  });

  group('nothing stays outside the app', () {
    testWidgets('with a PIN of the profile; without it all is back', (t) async {
      final services = await demoServices(profiles: FakeProfiles());
      final control = services.profileControl;
      final system = _System();
      await started(t, services, system);
      expect(system.titles, isNotEmpty);

      await t.runAsync(() => control.setPin(control.active!.id, '2468'));
      await settle(t);
      expect(system.titles, isEmpty);
      expect(system.suggested, isEmpty);
      system.updates.clear();
      await t.runAsync(
        () async => libraryOf(services).addItems([_film('secret')]),
      );
      await settle(t);
      expect(system.updates, isEmpty);

      await t.runAsync(() => control.setPin(control.active!.id, null));
      await settle(t);
      expect(system.titles, contains('secret'));
    });

    for (final (name, lock) in [
      ('App Lock', (AppServices s) => s.profileControl.setAppLock(true)),
      ('Search Lock', (AppServices s) => s.profileControl.setSearchLock(true)),
    ]) {
      testWidgets('with $name', (t) async {
        // The PIN is a parent's, not of the profile in use.
        final services = await demoServices(
          profiles: FakeProfiles(
            profiles: const [
              LibraryProfile(id: 1, syncId: 'default', name: 'Alex'),
              LibraryProfile(id: 2, syncId: 'p-sam', name: 'Sam'),
            ],
          ),
        );
        final control = services.profileControl;
        await t.runAsync(() => control.setPin(2, '2468'));
        expect(control.active!.id, 1);
        final system = _System();
        await started(t, services, system);
        expect(system.titles, isNotEmpty);
        await t.runAsync(() => lock(services));
        await settle(t);
        expect(system.titles, isEmpty);
      });
    }

    testWidgets('of a kid, also what an earlier run left', (t) async {
      final services = await demoServices(
        profiles: FakeProfiles(
          profiles: const [
            LibraryProfile(id: 1, syncId: 'default', name: 'Kim', isKid: true),
          ],
        ),
      );
      final system = _System();
      system.titles['m-left'] = {'id': 'm-left', 'title': 'x', 'show': false};
      await started(t, services, system);
      expect(system.titles, isEmpty);
      expect(system.updates, isEmpty);
    });

    testWidgets('of the profile before', (t) async {
      final services = await demoServices(
        profiles: FakeProfiles(
          profiles: const [
            LibraryProfile(id: 1, syncId: 'default', name: 'Alex'),
            LibraryProfile(id: 2, syncId: 'p-sam', name: 'Sam'),
          ],
        ),
      );
      final control = services.profileControl;
      final system = _System();
      await started(t, services, system);
      expect(system.calls, isNot(contains('clear')));
      await t.runAsync(() => control.switchTo(control.all.last));
      await settle(t);
      expect(system.calls, contains('clear'));
      expect(system.titles, isNotEmpty);
    });

    testWidgets('also when the first try fails', (t) async {
      final services = await demoServices(profiles: FakeProfiles());
      final control = services.profileControl;
      final system = _System();
      await started(t, services, system);
      system.failing = 'clear';
      await t.runAsync(() => control.setPin(control.active!.id, '2468'));
      await settle(t);
      expect(system.calls.where((c) => c == 'clear').length, 2);
      expect(system.titles, isEmpty);
    });
  });

  testWidgets('a failed batch comes again with the next change', (t) async {
    final services = await demoServices(empty: true);
    libraryOf(services).addItems([_film('a')]);
    final system = _System()..failing = 'update';
    await started(t, services, system);
    expect(system.titles, isEmpty);
    await t.runAsync(() async => libraryOf(services).addItems([_film('b')]));
    await settle(t);
    expect(system.titles.keys, {'a', 'b'});
  });

  testWidgets('where the system has no such index nothing is read', (t) async {
    final services = await demoServices();
    final calls = <String>[];
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call.method);
      return false;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
    final index = SystemIndex(services, supported: true);
    await t.runAsync(index.start);
    await settle(t);
    index.dispose();
    expect(calls, ['supported']);
  });
}

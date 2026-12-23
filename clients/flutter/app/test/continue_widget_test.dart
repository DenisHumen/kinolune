// SPDX-License-Identifier: MPL-2.0
//
// The home screen widget of an iPhone and iPad (UI-040): what of the
// Continue row goes to it, when it is written and when it goes away. The
// channel is mocked; the files have tests of their own (RunnerTests).

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/platform/continue_widget.dart';
import 'package:kinolune/screens/home_feed.dart';
import 'package:kinolune/services/app_services.dart';

import 'support/test_app.dart';

Progress _p(String id, int pos, {int dur = 100000, int at = 1000}) => Progress(
  itemId: id,
  positionMs: pos,
  durationMs: dur,
  updatedAt: DateTime.fromMillisecondsSinceEpoch(at),
);

LibraryItem _item(
  String id, {
  ItemKind kind = ItemKind.movie,
  String? title,
  int? season,
  int? episode,
  String? poster,
}) => LibraryItem(
  id: id,
  kind: kind,
  title: title ?? id,
  filePath: '/media/$id.mkv',
  season: season,
  episode: episode,
  posterUrl: poster,
);

/// The native side: the snapshot it would hold.
class _Container {
  List<Map<Object?, Object?>>? items;
  final posters = <String, Uint8List>{};
  int publishes = 0;

  /// Posters cannot be stored.
  bool refusesPosters = false;
  int clears = 0;

  List<Object?> get ids => [for (final i in items ?? const []) i['id']];

  Future<Object?> handle(MethodCall call) async {
    switch (call.method) {
      case 'supported':
        return true;
      case 'clear':
        clears++;
        items = null;
        posters.clear();
      case 'publish':
        publishes++;
        final args = call.arguments as Map<Object?, Object?>;
        items = (args['items']! as List).cast<Map<Object?, Object?>>();
        if (!refusesPosters) {
          posters.addAll((args['posters']! as Map).cast<String, Uint8List>());
        }
        return [
          for (final i in items!)
            if (i['poster'] case final String name
                when !posters.containsKey(name))
              name,
        ];
    }
    return null;
  }
}

class _Account extends ChangeNotifier {
  bool signedIn = true;
  void signOut() {
    signedIn = false;
    notifyListeners();
  }
}

void main() {
  group('continueCards', () {
    test('a film and an episode, without Twitch records', () {
      final show = _item(
        's1',
        kind: ItemKind.show,
        title: 'The Show',
        poster: 'https://img/show.jpg',
      );
      final cards = continueCards([
        ContinueEntry(
          kind: ContinueKind.movie,
          id: 'm1',
          title: 'One',
          progress: _p('m1', 30000),
          item: _item('m1', title: 'One', poster: 'https://img/one.jpg'),
        ),
        ContinueEntry(
          kind: ContinueKind.twitchVod,
          id: 'twitch:vod:42',
          title: 'Record',
          progress: _p('twitch:vod:42', 9000),
        ),
        ContinueEntry(
          kind: ContinueKind.episode,
          id: 'e1',
          title: 'The Show',
          progress: _p('e1', 100),
          item: _item('e1', kind: ItemKind.episode, season: 1, episode: 2),
          show: show,
        ),
      ]);
      expect(cards.map((c) => c.id), ['m1', 'e1']);
      expect(cards[0].percent, 30);
      expect(cards[0].season, isNull);
      expect(cards[1].title, 'The Show');
      expect((cards[1].season, cards[1].episode), (1, 2));
      // Just started is still a line, not an empty bar.
      expect(cards[1].percent, 1);
      expect(cards[1].artUrl, 'https://img/show.jpg');
      expect(cards[0].poster, isNot(cards[1].poster));
      // Nothing but what the widget draws leaves the app: no path, no URL.
      expect(cards[0].toMap().keys, {
        'id',
        'title',
        'season',
        'episode',
        'percent',
        'poster',
      });
      expect(cards[0].poster, matches(r'^p[0-9a-f]{16}$'));
    });

    test('no more than the largest widget has', () {
      final row = [
        for (var i = 0; i < 20; i++)
          ContinueEntry(
            kind: ContinueKind.movie,
            id: 'm$i',
            title: 'm$i',
            progress: _p('m$i', 5000),
            item: _item('m$i'),
          ),
      ];
      expect(continueCards(row), hasLength(ContinueWidget.limit));
    });

    test('the poster of a source keeps its name over restarts', () {
      ContinueCard card(String url) =>
          ContinueCard(id: 'm', title: 'm', artSeed: 'm', artUrl: url);
      expect(
        card('http://127.0.0.1:5001/a/1').poster,
        card('http://127.0.0.1:6002/b/1').poster,
      );
      expect(
        card('https://img/1.jpg').poster,
        isNot(card('https://img/2.jpg').poster),
      );
      expect(card('').poster, isNull);
    });
  });

  testWidgets('drawn art becomes a PNG of 2:3', (t) async {
    final png = await t.runAsync(
      () => ContinueWidget.renderPoster(
        const ContinueCard(id: 'm', title: 'm', artSeed: 'm', artUrl: 'demo:m'),
      ),
    );
    final size = ByteData.sublistView(png!, 16, 24);
    expect(size.getUint32(0), ContinueWidget.posterWidth);
    expect(size.getUint32(4), ContinueWidget.posterHeight);
  });

  const channel = MethodChannel('app.kinolune/continue_widget');

  Future<void> settle(WidgetTester t) =>
      t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));

  Future<(ContinueWidget, _Container)> started(
    WidgetTester t,
    AppServices services, {
    _Account? account,
    bool refusesPosters = false,
    Duration delay = const Duration(milliseconds: 10),
  }) async {
    final container = _Container()..refusesPosters = refusesPosters;
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, container.handle);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final widget = ContinueWidget(
      services,
      supported: true,
      account: account,
      signedIn: account == null ? null : () => account.signedIn,
      delay: delay,
      poster: (_) async => Uint8List.fromList([1]),
    );
    await t.runAsync(widget.start);
    await settle(t);
    return (widget, container);
  }

  testWidgets('the row is written, its posters follow, then its changes', (
    t,
  ) async {
    final services = await demoServices();
    final library = services.library as FakeLibrary;
    final (widget, container) = await started(t, services);
    expect(container.ids, contains('movie-the-quiet-orbit'));
    final names = {
      for (final i in container.items!)
        if (i['poster'] case final String name) name,
    };
    expect(names, isNotEmpty);
    expect(container.posters.keys.toSet(), names);

    // The same percent again: no write.
    final before = container.publishes;
    Future<void> watch(int ms) => library.saveProgress(
      Progress(
        itemId: 'movie-harbor-lights',
        positionMs: ms,
        durationMs: 6000000,
        updatedAt: DateTime(2031),
      ),
    );
    await t.runAsync(() => watch(1800000));
    await settle(t);
    expect(container.ids.first, 'movie-harbor-lights');
    expect(container.items!.first['percent'], 30);
    final after = container.publishes;
    expect(after, greaterThan(before));
    await t.runAsync(() => watch(1801000));
    await settle(t);
    expect(container.publishes, after);

    // Leaving the library takes it away.
    await t.runAsync(() async => widget.dispose());
    await settle(t);
    expect(container.items, isNull);
  });

  testWidgets('a poster that is not taken is not sent over and over', (
    t,
  ) async {
    final services = await demoServices();
    final (widget, container) = await started(
      t,
      services,
      refusesPosters: true,
    );
    expect(container.items, isNotNull);
    final publishes = container.publishes;
    await settle(t);
    expect(container.publishes, publishes);
    widget.dispose();
  });

  testWidgets('in the background a change does not wait for the timer', (
    t,
  ) async {
    final services = await demoServices();
    final (widget, container) = await started(
      t,
      services,
      delay: const Duration(minutes: 1),
    );
    expect(container.publishes, 0);
    addTearDown(() {
      t.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    await t.runAsync(
      () async => t.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.hidden),
    );
    await settle(t);
    expect(container.items, isNotNull);

    // The player saves the place after the app has left the screen.
    await t.runAsync(
      () => services.library.saveProgress(
        Progress(
          itemId: 'movie-harbor-lights',
          positionMs: 1800000,
          durationMs: 6000000,
          updatedAt: DateTime(2031),
        ),
      ),
    );
    await settle(t);
    expect(container.ids.first, 'movie-harbor-lights');
    widget.dispose();
  });

  testWidgets('App Lock and a PIN of the profile empty the widget', (t) async {
    final profiles = FakeProfiles();
    final services = await demoServices(profiles: profiles);
    final control = services.profileControl;
    final (widget, container) = await started(t, services);
    expect(container.items, isNotNull);

    await t.runAsync(() => control.setPin(control.active!.id, '2468'));
    await settle(t);
    expect(container.items, isNull);
    expect(container.posters, isEmpty);

    // A change of the row under the PIN writes nothing.
    final publishes = container.publishes;
    await t.runAsync(
      () => services.library.saveProgress(
        Progress(
          itemId: 'movie-harbor-lights',
          positionMs: 1800000,
          durationMs: 6000000,
          updatedAt: DateTime(2031),
        ),
      ),
    );
    await settle(t);
    expect(container.publishes, publishes);
    widget.dispose();
  });

  testWidgets('a start behind App Lock removes what was left', (t) async {
    final services = await demoServices(profiles: FakeProfiles());
    final control = services.profileControl;
    await t.runAsync(() async {
      await control.setPin(control.active!.id, '2468');
      await control.setAppLock(true);
    });
    final (widget, container) = await started(t, services);
    expect(container.clears, 1);
    expect(container.publishes, 0);
    widget.dispose();
  });

  testWidgets('a kid profile has no widget (UI-078)', (t) async {
    final services = await demoServices(
      profiles: FakeProfiles(
        profiles: const [
          LibraryProfile(id: 1, syncId: 'default', name: 'Alex'),
          LibraryProfile(id: 2, syncId: 'p-mia', name: 'Mia', isKid: true),
        ],
      ),
    );
    final control = services.profileControl;
    final (widget, container) = await started(t, services);
    expect(container.items, isNotNull);

    await t.runAsync(() => control.switchTo(control.all.last));
    await settle(t);
    expect(container.items, isNull);
    expect(container.posters, isEmpty);
    widget.dispose();
  });

  testWidgets('a profile switch and a sign-out take the old row away', (
    t,
  ) async {
    final services = await demoServices(
      profiles: FakeProfiles(
        profiles: const [
          LibraryProfile(id: 1, syncId: 'default', name: 'Alex'),
          LibraryProfile(id: 2, syncId: 'p-sam', name: 'Sam'),
        ],
      ),
    );
    final control = services.profileControl;
    final account = _Account();
    final (widget, container) = await started(t, services, account: account);
    var clears = container.clears;

    await t.runAsync(() => control.switchTo(control.all.last));
    expect(control.active!.name, 'Sam');
    await settle(t);
    expect(container.clears, greaterThan(clears));
    clears = container.clears;

    await t.runAsync(() async => account.signOut());
    await settle(t);
    expect(container.clears, greaterThan(clears));
    // The library stays on the device, and so does its row.
    expect(container.items, isNotNull);
    widget.dispose();
  });

  testWidgets('without the App Group nothing is written', (t) async {
    final services = await demoServices();
    final calls = <String>[];
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return false;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final widget = ContinueWidget(services, supported: true);
    await t.runAsync(widget.start);
    await settle(t);
    widget.dispose();
    expect(calls, ['supported']);
  });
}

// SPDX-License-Identifier: MPL-2.0
//
// The menu of the app's icon (UI-078): the Dock of a Mac and the quick
// actions of an iPhone. What it holds, in which language, and when the titles
// leave it. The channels are mocked; the menus have tests in RunnerTests.

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/integration/player.dart';
import 'package:kinolune/platform/app_links.dart';
import 'package:kinolune/platform/continue_widget.dart';
import 'package:kinolune/platform/system_shortcuts.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:pa_player/pa_player.dart'
    show MediaSessionInfo, MediaSessionKind;

import 'support/test_app.dart';

const _channel = MethodChannel('app.kinolune/shortcuts');
const _widgetChannel = MethodChannel('app.kinolune/continue_widget');

ContinueCard _card(String id, {int? season, int? episode}) => ContinueCard(
  id: id,
  title: 'Title $id',
  artSeed: id,
  season: season,
  episode: episode,
);

void main() {
  /// What the menu holds now.
  Map<Object?, Object?>? menu;
  late int sends;

  List<Map<Object?, Object?>> items() =>
      (menu!['items']! as List).cast<Map<Object?, Object?>>();
  List<Object?> of(String key) => [for (final i in items()) i[key]];
  List<Object?> titles() => [
    for (final i in items())
      if (i['kind'] == 'title') i['title'],
  ];

  void mock(WidgetTester t) {
    menu = null;
    sends = 0;
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      if (call.method == 'set') {
        sends++;
        menu = call.arguments as Map<Object?, Object?>;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
  }

  Future<void> settle(WidgetTester t) =>
      t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));

  testWidgets('the Dock has three titles, Search and the words of the player', (
    t,
  ) async {
    mock(t);
    final services = await demoServices();
    services.locale.value = const Locale('en');
    final shortcuts = SystemShortcuts(services, dock: true, supported: true);
    expect(await shortcuts.start(), isTrue);
    expect(of('kind'), ['search']);

    shortcuts.show([
      _card('m1'),
      _card('e 1', season: 2, episode: 5),
      _card('m2'),
      _card('m3'),
    ]);
    await t.pump();
    expect(of('kind'), ['title', 'title', 'title', 'search']);
    expect(titles(), ['Title m1', 'Title e 1', 'Title m2']);
    expect(items()[0]['subtitle'], isNull);
    expect(items()[1]['subtitle'], 'S2 · E5');
    expect((menu!['play'], menu!['pause']), ('Play', 'Pause'));
    // Every item opens something.
    final links = [for (final l in of('link')) AppLink.parse(l! as String)];
    expect((links[1]! as PlayLink).id, 'e 1');
    expect((links.last! as SearchLink).query, isEmpty);

    // The same again is no news.
    final before = sends;
    shortcuts.show([
      _card('m1'),
      _card('e 1', season: 2, episode: 5),
      _card('m2'),
    ]);
    await t.pump();
    expect(sends, before);

    services.locale.value = const Locale('ru');
    await t.pump();
    expect(items().last['title'], 'Поиск');

    shortcuts.dispose();
    await t.pump();
    expect(of('kind'), ['search']);
  });

  testWidgets('the icon of an iPhone has the last title and Downloads', (
    t,
  ) async {
    mock(t);
    final shortcuts = SystemShortcuts(
      await demoServices(),
      dock: false,
      supported: true,
    );
    expect(await shortcuts.start(), isTrue);
    shortcuts.show([_card('m1'), _card('m2')]);
    await t.pump();
    expect(of('kind'), ['title', 'search', 'downloads']);
    expect(titles(), ['Title m1']);
    expect(
      AppLink.parse(items().last['link']! as String),
      isA<DownloadsLink>(),
    );
    expect(menu!.containsKey('pause'), isFalse);
    shortcuts.dispose();
  });

  testWidgets('Play/Pause of the Dock reaches the player', (t) async {
    mock(t);
    final session = SystemMediaSession(enabled: false);
    final got = <MediaSessionCommand>[];
    final claim = session.claim((c, _) => got.add(c));
    claim.update(
      const MediaSessionInfo(
        kind: MediaSessionKind.video,
        title: 'Harbor Lights',
        playing: true,
      ),
    );
    final shortcuts = SystemShortcuts(
      await demoServices(),
      session: session,
      dock: true,
      supported: true,
    );
    await shortcuts.start();
    await t.binding.defaultBinaryMessenger.handlePlatformMessage(
      _channel.name,
      _channel.codec.encodeMethodCall(const MethodCall('togglePlay')),
      (_) {},
    );
    expect(got, [MediaSessionCommand.pause]);
    claim.release();
    shortcuts.dispose();
  });

  testWidgets('where the system has no such menu nothing is followed', (
    t,
  ) async {
    final services = await demoServices();
    final none = SystemShortcuts(services, supported: false);
    expect(await none.start(), isFalse);
    // No native side: an old runner.
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      _channel,
      (_) async => throw MissingPluginException(),
    );
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
    final silent = SystemShortcuts(services, dock: true, supported: true);
    expect(await silent.start(), isFalse);
    silent.show([_card('m1')]);
    silent.dispose();
  });

  group('with the Continue row', () {
    /// There is no container for the widget: the menu does not need it.
    Future<(ContinueWidget, List<String>)> started(
      WidgetTester t,
      AppServices services,
    ) async {
      mock(t);
      final calls = <String>[];
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_widgetChannel, (call) async {
        calls.add(call.method);
        return false;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(_widgetChannel, null),
      );
      final widget = ContinueWidget(
        services,
        supported: true,
        shortcuts: SystemShortcuts(services, dock: true, supported: true),
        delay: const Duration(milliseconds: 10),
      );
      await t.runAsync(widget.start);
      await settle(t);
      return (widget, calls);
    }

    testWidgets('a PIN takes the titles away and leaves Search', (t) async {
      final services = await demoServices(profiles: FakeProfiles());
      final control = services.profileControl;
      final (widget, calls) = await started(t, services);
      expect(titles(), hasLength(SystemShortcuts.dockTitles));

      await t.runAsync(() => control.setPin(control.active!.id, '2468'));
      await settle(t);
      expect(of('kind'), ['search']);
      widget.dispose();
      expect(calls, ['supported']);
    });

    testWidgets('a kid profile shows no titles', (t) async {
      final services = await demoServices(
        profiles: FakeProfiles(
          profiles: const [
            LibraryProfile(id: 1, syncId: 'default', name: 'Alex'),
            LibraryProfile(id: 2, syncId: 'p-mia', name: 'Mia', isKid: true),
          ],
        ),
      );
      final control = services.profileControl;
      final (widget, _) = await started(t, services);
      expect(titles(), isNotEmpty);

      await t.runAsync(() => control.switchTo(control.all.last));
      expect(control.active!.isKid, isTrue);
      await settle(t);
      expect(of('kind'), ['search']);
      widget.dispose();
    });
  });
}

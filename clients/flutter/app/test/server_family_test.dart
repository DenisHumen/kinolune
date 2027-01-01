// SPDX-License-Identifier: MPL-2.0
//
// SRV-025 in the app: one library of all the user's own Kinolune servers.
// Two servers (NAS and PC) with fake family data: Dune is on both, Arrival
// only on the NAS, a home video only on the PC. On phone, desktop and TV,
// in ru, en and uk: Movies shows one Dune card with two sources (the
// picker names both servers); the PC is switched off — its home video
// stays (UI-085); it comes back — nothing jumps. Also: Home rows and
// search show the servers' titles once; «Настройки → Сервер → Объединить
// серверы» gives both servers one key with each other as peers, shows the
// members connected, asks the owner's password when the source is not
// the owner, and removes a member by giving the other a new key.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/fakes/fake_server_family.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/profiles/profile_controller.dart';
import 'package:kinolune/screens/family_sources_sheet.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/screens/search_sources.dart';
import 'package:kinolune/screens/search_model.dart';
import 'package:kinolune/screens/server_family_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/image_cache_control.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/discovery.dart';
import 'package:kinolune/sources/server_family.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/start/late_sources.dart' show NoServerFamilyLink;
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

const _dune = 438631;
const _arrival = 329865;
const _duneCard = '${familyItemPrefix}tmdb:movie:$_dune';
const _arrivalCard = '${familyItemPrefix}tmdb:movie:$_arrival';
const _homeCard = '${familyItemPrefix}srv-pc:Home/Birthday.mkv';

const _sizes = {
  FormFactor.phone: Size(390, 844),
  FormFactor.desktop: Size(1280, 900),
  FormFactor.tv: Size(960, 540),
};

class _Env {
  _Env(this.services, this.link, this.nas, this.pc);

  final AppServices services;
  final FakeServerFamilyLink link;
  final FakeFamilyServer nas;
  final FakeFamilyServer pc;

  ServerFamily get family => services.serverFamily!;
}

Future<_Env> _env({
  Locale locale = const Locale('en'),
  bool pcOwner = true,
  LibraryProfiles? profiles,
}) async {
  final lib = FakeLibrary(scanStepDelay: Duration.zero);
  final manager = FakeSourceManager(lib);
  for (final (name, address) in const [
    ('NAS', 'https://192.168.1.50:8487'),
    ('PC', 'https://192.168.1.60:8487'),
  ]) {
    await manager.create(
      SourceDraft(
        type: SourceType.kinolune,
        name: name,
        address: address,
        username: 'Owner',
      ),
    );
  }
  final added = DateTime(2026, 11, 30);
  final nas = FakeFamilyServer(
    sourceId: 'src-1',
    serverId: 'srv-nas',
    name: 'NAS',
    address: 'https://192.168.1.50:8487',
    titles: [
      FakeFamilyTitle(
        'Dune',
        year: 2021,
        tmdbId: _dune,
        path: 'Movies/Dune (2021)/Dune.2021.mkv',
        addedAt: added,
      ),
      FakeFamilyTitle(
        'Arrival',
        year: 2016,
        tmdbId: _arrival,
        path: 'Movies/Arrival (2016)/Arrival.mkv',
        addedAt: added,
      ),
    ],
  );
  final pc = FakeFamilyServer(
    sourceId: 'src-2',
    serverId: 'srv-pc',
    name: 'PC',
    address: 'https://192.168.1.60:8487',
    sourceIsOwner: pcOwner,
    titles: [
      FakeFamilyTitle(
        'Dune',
        year: 2021,
        tmdbId: _dune,
        path: 'Films/Dune 4K.mkv',
        addedAt: added,
      ),
      FakeFamilyTitle('Birthday', path: 'Home/Birthday.mkv', addedAt: added),
    ],
  );
  final link = FakeServerFamilyLink([nas, pc]);
  final prefs = MemoryPreferences();
  await prefs.write(Preferences.onboardingDone, 'true');
  final s = AppServices(
    library: lib,
    secureStore: MemorySecureStore(),
    preferences: prefs,
    playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    sourceManager: manager,
    discovery: const StaticSourceDiscovery([]),
    sync: FakeDeviceSync.demo(),
    clock: () => demoNow,
    imageCache: demoImageCache(),
    serverFamily: ServerFamily(link),
    profileStore: profiles,
  );
  await s.init();
  await s.setLocale(locale);
  await s.serverFamily!.refreshAll();
  return _Env(s, link, nas, pc);
}

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await settle(tester, 2);
  await tester.tap(f);
  await settle(tester, 6);
}

Finder _card(String id) => find.byKey(ValueKey(id));

/// Two titles; each call reads one more poster.
class _SlowPosters extends NoServerFamilyLink {
  final waits = <Duration>[];

  @override
  Future<FamilyCatalogSnapshot> catalog(
    ItemKind kind, {
    Duration posterWait = const Duration(seconds: 2),
  }) async {
    final read = waits.length;
    waits.add(posterWait);
    return FamilyCatalogSnapshot(
      servers: const [],
      morePosters: read < 2,
      titles: [
        for (var i = 1; i <= 2; i++)
          FamilyTitle(
            key: 'tmdb:movie:$i',
            kind: kind,
            title: 'T$i',
            tmdbId: i,
            sources: const [],
            posterPath: i <= read ? '/c/$i.jpg' : null,
          ),
      ],
    );
  }
}

/// The system goes through these one by one.
void _lifecycle(WidgetTester t, List<AppLifecycleState> states) =>
    states.forEach(t.binding.handleAppLifecycleStateChanged);

void main() {
  setUpAll(loadAppFonts);

  for (final form in [FormFactor.phone, FormFactor.desktop, FormFactor.tv]) {
    for (final lang in ['ru', 'en', 'uk']) {
      testWidgets('Movies on ${form.name} in $lang: one card per work, two '
          'sources, a server that is off keeps its titles', (tester) async {
        final l = lookupAppLocalizations(Locale(lang));
        final env = await _env(locale: Locale(lang));
        setSurface(
          tester,
          _sizes[form]!,
          dpr: form == FormFactor.desktop ? 1 : 2,
        );
        await tester.pumpWidget(
          testApp(env.services, formFactor: form, section: Section.movies),
        );
        await settle(tester);

        // One card for Dune (on both servers), Arrival and the home video.
        expect(_card(_duneCard), findsOneWidget);
        expect(_card(_arrivalCard), findsOneWidget);
        expect(_card(_homeCard), findsOneWidget);
        expect(env.family.titleOf(_duneCard)!.sources, hasLength(2));
        await capture(tester, 'srv-025/movies-${form.name}-$lang');

        // The sources picker names both servers.
        await _tap(tester, _card(_duneCard));
        expect(find.byType(FamilySourcesDialog), findsOneWidget);
        expect(find.text(l.familySourcesPick(2)), findsOneWidget);
        expect(
          find.byKey(const ValueKey('family-source-srv-nas')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('family-source-srv-pc')),
          findsOneWidget,
        );
        await capture(tester, 'srv-025/sources-${form.name}-$lang');
        await tester.tapAt(const Offset(4, 4)); // closes the picker
        await settle(tester, 4);
        expect(find.byType(FamilySourcesDialog), findsNothing);

        // The PC goes off: its home video stays, without an error (UI-085).
        env.pc.online = false;
        await env.family.refreshAll();
        await settle(tester);
        expect(_card(_homeCard), findsOneWidget);
        expect(_card(_duneCard), findsOneWidget);
        expect(_card(_arrivalCard), findsOneWidget);
        expect(env.family.titleOf(_duneCard)!.sources, hasLength(1));
        expect(find.byType(SnackBar), findsNothing);
        expect(tester.takeException(), isNull);

        // It comes back: so does the video.
        env.pc.online = true;
        await env.family.refreshAll();
        await settle(tester);
        expect(_card(_homeCard), findsOneWidget);
        expect(env.family.titleOf(_duneCard)!.sources, hasLength(2));
      });
    }
  }

  group('a title the scan has not reached yet (BUG-415)', () {
    final l = lookupAppLocalizations(const Locale('en'));
    const path = 'Movies/Arrival (2016)/Arrival.mkv';

    Future<_Env> show(WidgetTester tester) async {
      final env = await _env();
      setSurface(tester, _sizes[FormFactor.desktop]!);
      await tester.pumpWidget(testApp(env.services, section: Section.movies));
      await settle(tester);
      env.link.calls.clear();
      return env;
    }

    /// The library has it from now on. No TMDB id: its card stays the
    /// server's, as for a page opened before the list is read again.
    void scanned(_Env env) {
      (env.services.library as FakeLibrary).addItems(const [
        LibraryItem(
          id: 'm-own',
          kind: ItemKind.movie,
          title: 'Arrival',
          filePath: '/other/Arrival.mkv',
        ),
      ]);
      env.link.items[path] = 'm-own';
    }

    bool played(_Env env) => env.link.calls.any((c) => c.startsWith('play '));

    testWidgets('opens its ordinary page, and nothing plays', (tester) async {
      final env = await show(tester);
      scanned(env);
      await _tap(tester, _card(_arrivalCard));
      expect(find.byType(MovieDetailScreen), findsOneWidget);
      expect(find.byType(FamilySourcesDialog), findsNothing);
      expect(played(env), isFalse);
      // The rest of the server is looked at after it.
      expect(env.link.calls, contains('check src-1'));
      await tester.pumpWidget(const SizedBox());
      // The notice about the new title has its own pause.
      await settle(tester, 20);
    });

    testWidgets('a long wait is shown, and can be left', (tester) async {
      final env = await show(tester);
      scanned(env);
      final scan = Completer<void>();
      env.link.scanning = scan.future;
      await tester.ensureVisible(_card(_arrivalCard));
      await tester.tap(_card(_arrivalCard));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text(l.familyOpening), findsOneWidget);
      // Closed: the page does not jump out later.
      await tester.tapAt(const Offset(4, 4));
      await settle(tester, 4);
      expect(find.text(l.familyOpening), findsNothing);
      scan.complete();
      await settle(tester, 4);
      expect(find.byType(MovieDetailScreen), findsNothing);
      // Pressed again and waited for.
      env.link.scanning = Future.delayed(const Duration(seconds: 1));
      await tester.tap(_card(_arrivalCard));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 800));
      await settle(tester, 6);
      expect(find.text(l.familyOpening), findsNothing);
      expect(find.byType(MovieDetailScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      // The notice about the new title has its own pause.
      await settle(tester, 20);
    });

    testWidgets('when it does not come, the person chooses', (tester) async {
      final env = await show(tester);
      await _tap(tester, _card(_arrivalCard));
      expect(find.byType(FamilySourcesDialog), findsOneWidget);
      expect(played(env), isFalse);
      await _tap(tester, find.byKey(const ValueKey('family-source-srv-nas')));
      expect(env.link.calls, contains('play srv-nas $path'));
    });
  });

  test('news of a server make it looked at at once (BUG-415)', () async {
    final env = await _env();
    env.link.calls.clear();
    await env.family.refreshAll();
    bool checked() => env.link.calls.any((c) => c.startsWith('check '));
    expect(checked(), isFalse, reason: 'nothing new');
    // Off and on again: its titles are no news.
    env.pc.online = false;
    await env.family.refreshAll();
    env.pc.online = true;
    await env.family.refreshAll();
    expect(checked(), isFalse);
    env.nas.titles.add(
      const FakeFamilyTitle('Alien', tmdbId: 348, path: 'Movies/Alien.mkv'),
    );
    await env.family.refreshAll();
    expect(env.link.calls, contains('check src-1'));
    expect(env.link.calls, isNot(contains('check src-2')));
  });

  test('what was deleted does not come back as a card of the server '
      '(BUG-759)', () async {
    final env = await _env();
    await env.family.refreshAll();
    List<String> movies() => [
      for (final i in env.family.merge(ItemKind.movie, const [])) i.title,
    ];
    expect(movies(), contains('Arrival'));
    var told = 0;
    env.family.addListener(() => told++);
    const own = LibraryItem(
      id: 'm1',
      kind: ItemKind.movie,
      title: 'Arrival',
      year: 2016,
      tmdbId: _arrival,
      filePath: 'https://nas:8487/Movies/Arrival.mkv',
    );
    env.family.deleted([own]);
    expect(told, 1);
    expect(movies(), isNot(contains('Arrival')));
    // The server still names it.
    await env.family.refreshAll();
    expect(movies(), isNot(contains('Arrival')));
    // It has looked at its folder; later the film is put there again.
    final film = env.nas.titles.firstWhere((t) => t.tmdbId == _arrival);
    env.nas.titles.remove(film);
    await env.family.refreshAll();
    expect(movies(), isNot(contains('Arrival')));
    env.nas.titles.add(film);
    await env.family.refreshAll();
    expect(movies(), contains('Arrival'));
  });

  testWidgets('BUG-731: nothing is read while the app is not on the screen', (
    t,
  ) async {
    final link = FakeServerFamilyLink([]);
    final family = ServerFamily(link)..startAutoRefresh();
    addTearDown(
      () => t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
    );
    await t.pump(const Duration(minutes: 1));
    expect(link.calls, ['catalog movie', 'catalog show']);

    // Music goes on with the phone locked.
    link.calls.clear();
    _lifecycle(t, const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]);
    await t.pump(const Duration(minutes: 5));
    expect(link.calls, isEmpty);

    // Back: at once, not a minute later.
    _lifecycle(t, const [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]);
    await t.pump();
    expect(link.calls, ['catalog movie', 'catalog show']);
    family.dispose();
  });

  test('titles come first, posters after them (BUG-415)', () async {
    final link = _SlowPosters();
    final family = ServerFamily(link);
    addTearDown(family.dispose);
    final seen = <int>[];
    family.addListener(
      () => seen.add(
        family.titles(ItemKind.movie).where((t) => t.posterPath != null).length,
      ),
    );
    await family.refresh(ItemKind.movie);
    expect(seen, [0, 1, 2]);
    expect(link.waits.first, lessThan(const Duration(seconds: 5)));

    // A title of the library without a picture borrows the server's.
    const own = LibraryItem(
      id: 'm1',
      kind: ItemKind.movie,
      title: 'T1',
      filePath: 'https://nas:8487/F/1.mkv',
      tmdbId: 1,
    );
    final shown = family.withPosters(ItemKind.movie, [own]).single;
    expect(shown.id, 'm1');
    expect(shown.posterUrl, endsWith('/1.jpg'));
  });

  test(
    'a limited profile sees no title only a server names (BUG-487)',
    () async {
      const parent = LibraryProfile(id: 1, syncId: 'default', name: 'Alex');
      const kid = LibraryProfile(
        id: 2,
        syncId: 'p-mia',
        name: 'Mia',
        isKid: true,
      );
      final env = await _env(
        profiles: FakeProfiles(profiles: const [parent, kid]),
      );
      final s = env.services;
      final search = familyLibrarySearchSource(s.library, env.family);
      final pages = <Set<String>>[];
      final sub = s.queries
          .watchQuery(const LibraryQuery(ItemKind.movie))
          .listen((p) => pages.add({for (final i in p.items) i.title}));
      addTearDown(sub.cancel);

      Future<Set<String>> library() async => {
        for (final i in (await s.queries.query(
          const LibraryQuery(ItemKind.movie),
        )).items)
          i.title,
      };
      Future<Set<String>> found() async => {
        for (final h in await search.search('dune', 5))
          for (final i in h.items.cast<LibraryItem>()) i.title,
      };

      expect(await library(), containsAll(['Dune', 'Birthday']));
      expect(await found(), contains('Dune'));
      final dune = env.family
          .titles(ItemKind.movie)
          .firstWhere((t) => t.title == 'Dune');
      expect(env.family.titleOf(dune.itemId), isNotNull);

      expect(await s.profileControl.switchTo(kid), PinCheck.ok);
      expect(await library(), isNot(anyElement(isIn(['Dune', 'Birthday']))));
      expect(await found(), isEmpty);
      expect(env.family.titleOf(dune.itemId), isNull);
      await pumpEventQueue();
      expect(
        pages.last,
        isNot(contains('Birthday')),
        reason: 'the open list changes with the profile',
      );

      expect(await s.profileControl.switchTo(parent), PinCheck.ok);
      expect(await library(), containsAll(['Dune', 'Birthday']));
    },
  );

  testWidgets('Home rows and search show the servers\' titles once', (
    tester,
  ) async {
    final env = await _env(locale: const Locale('ru'));
    setSurface(tester, _sizes[FormFactor.desktop]!);
    await tester.pumpWidget(testApp(env.services));
    await settle(tester);
    // Not the empty library: the servers' titles are on Home.
    expect(find.byKey(const ValueKey('home-find-sources')), findsNothing);
    expect(find.text('Dune'), findsWidgets);
    await capture(tester, 'srv-025/home-desktop-ru');

    final results = await env.services.serverFamily!.link.search('dune');
    expect(results.titles, hasLength(1), reason: 'one card');
    expect(results.titles.single.sources, hasLength(2));
  });

  for (final lang in ['ru', 'en', 'uk']) {
    testWidgets('Settings → Server → Merge servers in $lang: both join one '
        'family, members are shown, one is removed by a new key', (
      tester,
    ) async {
      final l = lookupAppLocalizations(Locale(lang));
      final env = await _env(locale: Locale(lang));
      setSurface(tester, _sizes[FormFactor.desktop]!);
      await tester.pumpWidget(testApp(env.services, section: Section.settings));
      await settle(tester);
      await openAdvancedSettings(tester);
      final tile = find.byKey(const ValueKey('settings-server-family'));
      await tester.scrollUntilVisible(tile, 300, scrollable: settingsContent());
      await _tap(tester, tile);
      expect(find.byType(ServerFamilyScreen), findsOneWidget);
      expect(find.text(l.familyIntro), findsOneWidget);
      expect(find.text(l.familyNotInFamily), findsNWidgets(2));
      await capture(tester, 'srv-025/merge-before-$lang');

      await _tap(tester, find.byKey(const ValueKey('family-pick-src-1')));
      await _tap(tester, find.byKey(const ValueKey('family-pick-src-2')));
      await _tap(tester, find.byKey(const ValueKey('family-merge')));
      expect(env.nas.key, isNotNull);
      expect(env.pc.key, env.nas.key, reason: 'one family key');
      expect(env.nas.peers, ['192.168.1.60:8487']);
      expect(env.pc.peers, ['192.168.1.50:8487']);
      expect(find.text(l.familyMerged), findsOneWidget);
      expect(find.byKey(const ValueKey('family-member-src-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('family-member-src-2')), findsOneWidget);
      expect(find.text(l.familyConnected), findsWidgets);
      await capture(tester, 'srv-025/merge-done-$lang');

      // Removing the PC: the NAS gets a new key, the PC leaves.
      final old = env.nas.key;
      // Nothing is left to choose, nothing dead to press (DSN-054).
      expect(find.text(l.familyPickHint), findsNothing);
      expect(find.byKey(const ValueKey('family-merge')), findsNothing);
      await _tap(tester, find.byKey(const ValueKey('family-member-src-2')));
      await _tap(tester, find.byKey(const ValueKey('family-remove-src-2')));
      await _tap(tester, find.byKey(const ValueKey('family-remove-confirm')));
      expect(env.nas.key, isNot(old));
      expect(env.pc.key, isNull);
      expect(env.link.calls, contains('leave PC'));
      expect(find.text(l.familyRemoved), findsOneWidget);
    });
  }

  for (final lang in ['ru', 'en', 'uk']) {
    testWidgets('SYNC-019: a member that is gone is shown in $lang and can be '
        'forgotten', (tester) async {
      final l = lookupAppLocalizations(Locale(lang));
      final env = await _env(locale: Locale(lang));
      for (final (a, b) in [(env.nas, env.pc), (env.pc, env.nas)]) {
        a
          ..key = 'one family key for both'
          ..peers = [b.peerAddress];
      }
      env.link.extraMembers.addAll([
        FamilyMemberState(
          serverId: 'srv-dacha',
          name: 'Dacha',
          silentSince: DateTime(2026, 11, 3),
          lagOps: 40,
        ),
        const FamilyMemberState(
          serverId: 'srv-old',
          name: 'Old box',
          connected: true,
          lagOps: 12,
        ),
      ]);
      setSurface(tester, _sizes[FormFactor.desktop]!);
      await tester.pumpWidget(testApp(env.services, section: Section.settings));
      await settle(tester);
      await openAdvancedSettings(tester);
      final tile = find.byKey(const ValueKey('settings-server-family'));
      await tester.scrollUntilVisible(tile, 300, scrollable: settingsContent());
      await _tap(tester, tile);

      expect(find.textContaining('2026'), findsOneWidget);
      expect(find.textContaining(l.familyLag(12)), findsOneWidget);
      // One that is connected would come back at once.
      await _tap(tester, find.byKey(const ValueKey('family-other-srv-old')));
      expect(find.byKey(const ValueKey('family-forget-srv-old')), findsNothing);
      await capture(tester, 'sync-019/members-$lang');
      await _tap(tester, find.byKey(const ValueKey('family-other-srv-dacha')));
      await _tap(tester, find.byKey(const ValueKey('family-forget-srv-dacha')));
      await _tap(tester, find.byKey(const ValueKey('family-forget-confirm')));
      expect(env.link.calls, contains('remove srv-dacha on NAS'));
      expect(find.text('Dacha'), findsNothing);
      expect(find.text('Old box'), findsOneWidget);
    });
  }

  testWidgets('a source that is not the owner asks the owner\'s password', (
    tester,
  ) async {
    final en = lookupAppLocalizations(const Locale('en'));
    final env = await _env(pcOwner: false);
    setSurface(tester, _sizes[FormFactor.desktop]!);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: kLocalizationsDelegates,
        locale: const Locale('en'),
        home: Services(
          services: env.services,
          child: const ServerFamilyScreen(),
        ),
      ),
    );
    await settle(tester);
    await _tap(tester, find.byKey(const ValueKey('family-pick-src-1')));
    await _tap(tester, find.byKey(const ValueKey('family-pick-src-2')));
    await _tap(tester, find.byKey(const ValueKey('family-merge')));
    expect(find.text(en.familyOwnerTitle('PC')), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('family-owner-name')),
      'Owner',
    );
    await tester.enterText(
      find.byKey(const ValueKey('family-owner-password')),
      'wrong',
    );
    await _tap(tester, find.byKey(const ValueKey('family-owner-sign-in')));
    expect(find.text(en.familyFailed('PC')), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('family-owner-password')),
      'owner password',
    );
    await _tap(tester, find.byKey(const ValueKey('family-owner-sign-in')));
    expect(env.link.calls, contains('sign in PC'));
    expect(env.pc.key, env.nas.key);
    expect(env.pc.key, isNotNull);
  });

  test('a server whose family is in its config file cannot join', () async {
    final link = FakeServerFamilyLink([
      FakeFamilyServer(
        sourceId: 'src-1',
        serverId: 'a',
        name: 'NAS',
        address: 'https://nas:8487',
        configFamily: true,
      ),
    ]);
    final admin = await link.admin('src-1');
    expect((await admin.status()).managed, FamilyManaged.config);
    expect(
      () => admin.join('k' * 32, const []),
      throwsA(isA<FamilyException>()),
    );
  });

  test(
    'items of a server that is off stay in the app library (UI-085)',
    () async {
      final link = FakeServerFamilyLink([
        FakeFamilyServer(
          sourceId: 'src-1',
          serverId: 'srv-nas',
          name: 'NAS',
          address: 'https://nas:8487',
        ),
      ]);
      final family = ServerFamily(link);
      const own = LibraryItem(
        id: '7',
        kind: ItemKind.movie,
        title: 'Scanned from the NAS',
        filePath: 'https://nas:8487/Films/x.mkv',
      );
      const local = LibraryItem(
        id: '8',
        kind: ItemKind.movie,
        title: 'On this computer',
        filePath: '/home/me/y.mkv',
      );
      await family.refreshAll();
      expect(family.merge(ItemKind.movie, [own, local]), [own, local]);
      link.servers.single.online = false;
      await family.refreshAll();
      expect(family.merge(ItemKind.movie, [own, local]), [own, local]);
      family.dispose();
    },
  );

  test('search: a film of the server without a TMDB id is one card '
      '(BUG-198)', () async {
    const own = LibraryItem(
      id: 'm5',
      kind: ItemKind.movie,
      title: 'Impact',
      filePath: 'https://nas:8487/Movies/Impact (1949).mkv',
    );
    final family = ServerFamily(
      FakeServerFamilyLink([
        FakeFamilyServer(
          sourceId: 'src-1',
          serverId: 'srv-nas',
          name: 'NAS',
          address: 'https://nas:8487',
          titles: [
            FakeFamilyTitle(
              'Impact',
              path: 'Movies/Impact (1949).mkv',
              addedAt: DateTime(2026),
            ),
            FakeFamilyTitle(
              'Impact Zone',
              path: 'Movies/Impact Zone.mkv',
              addedAt: DateTime(2026),
            ),
          ],
        ),
      ]),
    );
    await family.refreshAll();
    final found = await familyLibrarySearchSource(
      FakeLibrary.items(const [own]),
      family,
    ).search('impact', 10);
    final movies = found.singleWhere((h) => h.section == SearchSection.movies);
    expect(
      [for (final i in movies.items.cast<LibraryItem>()) i.title],
      ['Impact', 'Impact Zone'],
    );
    family.dispose();
  });

  test(
    'BUG-480: with a server joined «See all» stays when more was found',
    () async {
      final family = ServerFamily(FakeServerFamilyLink(const []));
      await family.refreshAll();
      Future<SearchHits> movies(int limit) async =>
          (await familyLibrarySearchSource(
            FakeLibrary.items([
              for (var i = 0; i < 3; i++)
                LibraryItem(
                  id: 'm$i',
                  kind: ItemKind.movie,
                  title: 'Comet $i',
                  filePath: '/v/Comet $i.mkv',
                ),
            ]),
            family,
          ).search('comet', limit)).singleWhere(
            (h) => h.section == SearchSection.movies,
          );
      final cut = await movies(2);
      expect(cut.items, hasLength(2));
      expect(cut.more, isTrue);
      expect((await movies(3)).more, isFalse);
      family.dispose();
    },
  );

  // The card plays a copy from this device, and nobody has a TMDB id.
  test('a film that is here and on the server is one card', () async {
    const here = LibraryItem(
      id: 'm6',
      kind: ItemKind.movie,
      title: 'Safety Last!',
      year: 1923,
      filePath: '/var/downloads/a1b2.mkv',
    );
    const remake = LibraryItem(
      id: 'm7',
      kind: ItemKind.movie,
      title: 'Metropolis',
      year: 2001,
      filePath: '/var/downloads/c3d4.mkv',
    );
    final family = ServerFamily(
      FakeServerFamilyLink([
        FakeFamilyServer(
          sourceId: 'src-1',
          serverId: 'srv-nas',
          name: 'NAS',
          address: 'https://nas:8487',
          titles: [
            FakeFamilyTitle(
              'Safety Last',
              year: 1923,
              path: 'Films/Safety Last (1923).mkv',
              addedAt: DateTime(2026),
            ),
            FakeFamilyTitle(
              'Metropolis',
              year: 1927,
              path: 'Films/Metropolis (1927).mkv',
              addedAt: DateTime(2026),
            ),
          ],
        ),
      ]),
    );
    await family.refreshAll();
    final all = family.merge(ItemKind.movie, const [here, remake]);
    expect(
      [for (final i in all) (i.title, i.year)],
      [('Safety Last!', 1923), ('Metropolis', 2001), ('Metropolis', 1927)],
    );
    family.dispose();
  });

  // LIB-034: the same file on both servers is not a question.
  testWidgets('one file on two servers is one choice, played from the next '
      'server when the first has gone', (tester) async {
    final env = await _env();
    for (final s in [env.nas, env.pc]) {
      s.titles.removeWhere((t) => t.tmdbId == _dune);
      s.titles.add(
        FakeFamilyTitle(
          'Dune',
          year: 2021,
          tmdbId: _dune,
          path: '${s.name}/Dune.mkv',
          contentId: '10:00000000000000aa',
        ),
      );
    }
    await env.family.refreshAll();
    final title = env.family.titleOf(_duneCard)!;
    expect(title.sources, hasLength(2));
    expect(title.choices, hasLength(1));
    setSurface(tester, _sizes[FormFactor.desktop]!, dpr: 1);
    await tester.pumpWidget(
      testApp(
        env.services,
        formFactor: FormFactor.desktop,
        section: Section.movies,
      ),
    );
    await settle(tester);
    env.nas.online = false; // The card does not know it yet.
    await _tap(tester, _card(_duneCard));
    expect(find.byKey(const ValueKey('family-source-srv-pc')), findsNothing);
    await _tap(tester, find.byKey(const ValueKey('family-source-srv-nas')));
    expect(env.link.calls.where((c) => c.startsWith('play ')), [
      'play srv-nas NAS/Dune.mkv',
      'play srv-pc PC/Dune.mkv',
    ]);
    await tester.pumpWidget(const SizedBox());
    await settle(tester, 2);
  });
}

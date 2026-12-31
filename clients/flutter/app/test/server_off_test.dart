// SPDX-License-Identifier: MPL-2.0
//
// UI-085, as the owner met it on 29 December: the power went out, the home
// server is off, and Movies said «No movies yet» with six episodes on the
// device. The cards of the server stay, without colour; what is downloaded
// keeps its colour; a notice says which server it is and leads to the
// downloads; all of it is as before when the server answers.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_offline.dart';
import 'package:kinolune/fakes/fake_server_family.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/offline/offline_downloads.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/downloads_screen.dart';
import 'package:kinolune/screens/family_sources_sheet.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/availability.dart';
import 'package:kinolune/sources/server_family.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/widgets/reach_art.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

const _address = 'https://192.168.1.50:8487';

/// Everything of it is on the server.
class _Library extends FakeLibrary implements LibraryReach {
  _Library(super.items) : super.items();

  String only = '';

  @override
  Future<Set<String>> unreachable(Set<String> down) async => {
    if (down.contains(only)) ...['m-1', 'm-2', 's-1', 's-2', 'e-1', 'e-2'],
  };
}

LibraryItem _item(
  String id,
  ItemKind kind,
  String title, {
  String? show,
  int? episode,
}) => LibraryItem(
  id: id,
  kind: kind,
  title: title,
  year: show == null ? 1995 : null,
  showId: show,
  season: episode == null ? null : 1,
  episode: episode,
  filePath: '$_address/Films/$title.mkv',
  backdropUrl: 'demo:backdrop/$id',
  posterUrl: 'demo:poster/$id',
  durationMs: 100 * 60000,
  addedAt: DateTime(2026, 12),
);

void main() {
  setUpAll(loadAppFonts);
  final l = lookupAppLocalizations(const Locale('ru'));
  late FakeAvailability monitor;
  late FakeFamilyServer server;
  late AppServices s;

  TargetAvailability target(Availability a, String id) => TargetAvailability(
    id: 'source:$id',
    kind: 'kinolune',
    name: 'Home server',
    status: a,
  );

  Future<void> open(
    WidgetTester t, {
    FormFactor device = FormFactor.desktop,
    Section section = Section.movies,
    bool downloads = true,
  }) async {
    final lib = _Library([
      _item('m-1', ItemKind.movie, 'Alpha Station'),
      _item('m-2', ItemKind.movie, 'Blue Harbour'),
      _item('s-1', ItemKind.show, 'Armitage'),
      _item('e-1', ItemKind.episode, 'Episode 4', show: 's-1', episode: 4),
      _item('s-2', ItemKind.show, 'Cold Lamp'),
      _item('e-2', ItemKind.episode, 'Pilot', show: 's-2', episode: 1),
    ]);
    final manager = FakeSourceManager(lib);
    final id = (await manager.create(
      const SourceDraft(
        type: SourceType.kinolune,
        name: 'Home server',
        address: _address,
        username: 'owner',
      ),
    )).id;
    lib.only = id;
    monitor = FakeAvailability([target(Availability.available, id)]);
    server = FakeFamilyServer(
      sourceId: id,
      serverId: 'srv',
      name: 'Home server',
      address: _address,
      titles: [
        // Not read by the scan of this device yet.
        FakeFamilyTitle('Distant Shore', year: 2020, path: 'Films/d.mkv'),
      ],
    );
    final backend = FakeOfflineBackend();
    if (downloads) {
      await backend.download(const OfflineTarget.item('e-1'));
      backend.advance(1);
    }
    s = AppServices(
      library: lib,
      secureStore: MemorySecureStore(),
      playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
      sourceManager: manager,
      availability: monitor,
      serverFamily: ServerFamily(FakeServerFamilyLink([server])),
      offline: OfflineController(backend),
      clock: () => DateTime(2026, 12, 29, 22, 6),
    );
    await s.init();
    s.locale.value = const Locale('ru');
    await s.offline!.start();
    await s.serverFamily!.refreshAll();
    setSurface(
      t,
      device == FormFactor.phone ? const Size(390, 844) : const Size(1280, 800),
      dpr: device == FormFactor.phone ? 2 : 1,
    );
    await t.pumpWidget(testApp(s, formFactor: device, section: section));
    await settle(t, 10);
  }

  Future<void> power(WidgetTester t, {required bool on}) async {
    server.online = on;
    monitor.targets = [
      target(
        on ? Availability.available : Availability.unavailable,
        server.sourceId,
      ),
    ];
    await s.serverFamily!.refreshAll();
    await t.pump(const Duration(seconds: 11));
    await settle(t, 8);
  }

  Future<void> close(WidgetTester t) async {
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  final notice = find.byKey(const ValueKey('server-off-notice'));
  Finder card(String id) => find.byKey(ValueKey(id));
  bool grey(WidgetTester t, String id) => t
      .widget<ReachArt>(
        find.descendant(of: card(id), matching: find.byType(ReachArt)).first,
      )
      .away;

  for (final device in [FormFactor.desktop, FormFactor.phone]) {
    testWidgets('${device.name}: the films stay, and it is said why', (
      t,
    ) async {
      await open(t, device: device);
      const shore = '${familyItemPrefix}srv:Films/d.mkv';
      for (final id in ['m-1', 'm-2', shore]) {
        expect(card(id), findsOneWidget);
        expect(grey(t, id), isFalse);
      }
      expect(notice, findsNothing);

      await power(t, on: false);
      expect(find.text(l.libraryNoMovies), findsNothing);
      for (final id in ['m-1', 'm-2', shore]) {
        expect(card(id), findsOneWidget, reason: id);
        expect(grey(t, id), isTrue, reason: id);
      }
      expect(notice, findsOneWidget);
      expect(find.text(l.outOfReachTitle('Home server')), findsOneWidget);
      await capture(t, 'ui-085-server-off-${device.name}');

      // A film only the server knows of opens no list of servers.
      await t.ensureVisible(card(shore));
      await t.tap(card(shore));
      await settle(t, 8);
      expect(find.byType(FamilySourcesDialog), findsNothing);
      expect(find.text(l.outOfReachServer('Home server')), findsOneWidget);
      expect(monitor.retried, contains('source:${server.sourceId}'));

      await power(t, on: true);
      expect(notice, findsNothing);
      for (final id in ['m-1', 'm-2', shore]) {
        expect(grey(t, id), isFalse);
      }
      await close(t);
    });
  }

  testWidgets('a show with a downloaded episode keeps its colour, and the '
      'notice leads to the downloads', (t) async {
    await open(t, section: Section.shows);
    await power(t, on: false);
    expect(grey(t, 's-1'), isFalse);
    expect(grey(t, 's-2'), isTrue);
    await capture(t, 'ui-085-server-off-shows');
    await t.tap(find.byKey(const ValueKey('server-off-downloads')));
    await settle(t, 10);
    expect(find.byType(DownloadsScreen), findsOneWidget);
    await close(t);
  });

  testWidgets('Home keeps its rows; with nothing downloaded the notice only '
      'says to wait', (t) async {
    await open(t, section: Section.home, downloads: false);
    expect(find.byKey(const ValueKey('home-empty')), findsNothing);
    await power(t, on: false);
    expect(find.byKey(const ValueKey('home-empty')), findsNothing);
    expect(find.byKey(const ValueKey('home-list')), findsOneWidget);
    expect(notice, findsOneWidget);
    expect(find.text(l.outOfReachWait), findsOneWidget);
    expect(find.byKey(const ValueKey('server-off-downloads')), findsNothing);
    await capture(t, 'ui-085-server-off-home');
    await close(t);
  });

  testWidgets('without a network no server is blamed (BUG-458)', (t) async {
    await open(t, device: FormFactor.phone);
    server.online = false;
    monitor.targets = [target(Availability.noNetwork, server.sourceId)];
    await s.serverFamily!.refreshAll();
    await t.pump(const Duration(seconds: 11));
    await settle(t, 8);
    expect(notice, findsOneWidget);
    expect(find.text(l.availabilityLineNoNetwork), findsOneWidget);
    expect(find.text(l.outOfReachNoNetworkHere), findsOneWidget);
    expect(find.text(l.outOfReachTitle('Home server')), findsNothing);
    await power(t, on: true);
    expect(notice, findsNothing);
    await close(t);
  });

  test('a film another server has too is the card of that server', () async {
    FakeFamilyServer has(String id, String address) => FakeFamilyServer(
      sourceId: id,
      serverId: 'srv-$id',
      name: id,
      address: address,
      titles: [FakeFamilyTitle('Dune', tmdbId: 1, path: 'Films/Dune.mkv')],
    );
    final off = has('1', 'https://a:8487'), on = has('2', 'https://b:8487');
    final family = ServerFamily(FakeServerFamilyLink([off, on]));
    const own = LibraryItem(
      id: '7',
      kind: ItemKind.movie,
      title: 'Dune',
      tmdbId: 1,
      filePath: 'https://a:8487/Films/Dune.mkv',
    );
    await family.refreshAll();
    off.online = false;
    await family.refreshAll();
    final shown = family.merge(ItemKind.movie, [own]);
    expect(shown.single.id, startsWith(familyItemPrefix));
    expect(family.onlyOn({'1'}), isEmpty);
    // Both are off: the library's own card again, once.
    on.online = false;
    await family.refreshAll();
    expect(family.merge(ItemKind.movie, [own]), [own]);
    family.dispose();
  });
}

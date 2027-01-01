// SPDX-License-Identifier: MPL-2.0
//
// UI-085: a film whose only server is off. Its card loses the colour after
// ten seconds of silence, says so to a screen reader and comes back by
// itself; a short break changes nothing. The page names the server, and
// «Смотреть» does not start what cannot play. A downloaded copy and a
// folder of this device without a network play as always.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/library/out_of_reach.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/availability.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/widgets/reach_art.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' show PlayerScreen;
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

TargetAvailability _target(
  String id,
  Availability status, {
  String kind = 'smb',
}) => TargetAvailability(
  id: 'source:$id',
  kind: kind,
  name: 'NAS',
  status: status,
);

void main() {
  setUpAll(loadAppFonts);

  group('the lookup', () {
    late FakeAvailability monitor;
    late StreamController<void> changes;
    late ValueNotifier<int> downloads;
    late Set<String> here;
    late List<Set<String>> asked;
    late OutOfReach reach;
    var fired = 0;

    void setUpReach() {
      monitor = FakeAvailability([_target('1', Availability.available)]);
      changes = StreamController.broadcast();
      downloads = ValueNotifier(0);
      here = {};
      asked = [];
      fired = 0;
      reach = OutOfReach(
        availability: monitor,
        unreachable: (down) async {
          asked.add(down);
          return {
            if (down.contains('1')) ...['a', 'b'],
            if (down.contains('2')) 'c',
          };
        },
        changes: () => changes.stream,
        downloaded: downloads,
        isDownloaded: (id) => here.contains(id),
      )..addListener(() => fired++);
    }

    testWidgets('off after ten seconds, back at once', (t) async {
      setUpReach();
      await t.pump();
      expect(reach.value, isEmpty);
      monitor.targets = [_target('1', Availability.unavailable)];
      await t.pump(const Duration(seconds: 9));
      expect(reach.value, isEmpty);
      await t.pump(const Duration(seconds: 2));
      expect(reach.value, {'a', 'b'});
      expect(reach.down, {'1'});
      monitor.targets = [_target('1', Availability.slow)];
      await t.pump();
      expect(reach.value, isEmpty);
      reach.dispose();
    });

    testWidgets('a short break shows nothing', (t) async {
      setUpReach();
      await t.pump();
      for (var i = 0; i < 5; i++) {
        monitor.targets = [_target('1', Availability.unavailable)];
        await t.pump(const Duration(seconds: 8));
        monitor.targets = [_target('1', Availability.available)];
        await t.pump(const Duration(seconds: 3));
      }
      expect(fired, 0);
      expect(asked, isEmpty);
      reach.dispose();
    });

    testWidgets('a downloaded film stays; the library is asked again', (
      t,
    ) async {
      setUpReach();
      here = {'b'};
      monitor.targets = [
        _target('1', Availability.unavailable),
        _target('2', Availability.unavailable),
      ];
      await t.pump();
      await t.pump(const Duration(seconds: 11));
      expect(reach.value, {'a', 'c'});
      here = {};
      downloads.value++;
      await t.pump();
      expect(reach.value, {'a', 'b', 'c'});
      final before = asked.length;
      changes.add(null);
      await t.pump();
      expect(asked.length, before + 1);
      reach.dispose();
    });

    testWidgets('no network: servers are off, a folder here is not', (t) async {
      setUpReach();
      monitor.targets = [
        _target('1', Availability.noNetwork, kind: 'local'),
        _target('2', Availability.noNetwork),
      ];
      await t.pump();
      await t.pump(const Duration(seconds: 11));
      expect(reach.down, {'2'});
      reach.dispose();
    });

    testWidgets('a refused password is out of reach too (BUG-517)', (t) async {
      setUpReach();
      monitor.targets = [_target('1', Availability.noAccess)];
      await t.pump();
      await t.pump(const Duration(seconds: 11));
      expect(reach.down, {'1'});
      expect(reach.value, {'a', 'b'});
      final before = fired;
      monitor.targets = [_target('1', Availability.unavailable)];
      await t.pump();
      expect(fired, before + 1, reason: 'the words change');
      reach.dispose();
    });
  });

  group('the app', () {
    final l = lookupAppLocalizations(const Locale('en'));
    late FakeAvailability monitor;
    late String nas;
    late AppServices s;
    late LibraryItem film;

    Future<void> open(
      WidgetTester t, {
      FormFactor device = FormFactor.phone,
      SourceType type = SourceType.smb,
    }) async {
      final address = type == SourceType.smb
          ? 'smb://nas/media'
          : 'https://nas:8487';
      final now = DateTime(2026, 11, 14, 12);
      film = LibraryItem(
        id: 'm-alpha',
        kind: ItemKind.movie,
        title: 'Alpha Station',
        year: 1995,
        filePath: '$address/Alpha Station.mkv',
        durationMs: 100 * 60000,
        addedAt: now,
      );
      final lib = _Library([film]);
      final manager = FakeSourceManager(lib);
      nas = (await manager.create(
        SourceDraft(type: type, name: 'NAS', address: address),
      )).id;
      lib.only = nas;
      monitor = FakeAvailability([_target(nas, Availability.available)]);
      s = AppServices(
        library: lib,
        secureStore: MemorySecureStore(),
        playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
        sourceManager: manager,
        availability: monitor,
        clock: () => now,
      );
      await s.init();
      s.locale.value = const Locale('en');
      device == FormFactor.tv
          ? setSurface(t, const Size(1920, 1080), dpr: 1)
          : setSurface(t, const Size(390, 844), dpr: 2);
      await t.pumpWidget(
        testApp(s, formFactor: device, section: Section.movies),
      );
      await settle(t, 8);
    }

    Future<void> close(WidgetTester t) async {
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    }

    for (final device in [FormFactor.phone, FormFactor.tv]) {
      testWidgets('${device.name}: the card loses its colour and has it back', (
        t,
      ) async {
        final semantics = t.ensureSemantics();
        await open(t, device: device);
        final mark = find.byKey(const ValueKey('out-of-reach-mark'));
        expect(mark, findsNothing);
        monitor.targets = [_target(nas, Availability.unavailable)];
        await t.pump(const Duration(seconds: 11));
        await settle(t, 6);
        expect(mark, findsWidgets);
        final fresh = find.byKey(const ValueKey('badge-new-m-alpha'));
        if (fresh.evaluate().isNotEmpty) {
          expect(
            t.getRect(fresh).overlaps(t.getRect(mark.first)),
            isFalse,
            reason: '«New» stands aside for the sign',
          );
        }
        expect(
          find.bySemanticsLabel(RegExp('Alpha Station.*${l.outOfReachMark}')),
          findsWidgets,
        );
        // «New» stands beside the sign, not over it.
        final isNew = find.byKey(const ValueKey('badge-new-m-alpha'));
        if (device == FormFactor.phone) expect(isNew, findsOneWidget);
        for (final e in isNew.evaluate()) {
          final badge = find.byElementPredicate((x) => x == e);
          for (final m in mark.evaluate()) {
            final sign = find.byElementPredicate((x) => x == m);
            expect(t.getRect(badge).overlaps(t.getRect(sign)), isFalse);
          }
        }
        monitor.targets = [_target(nas, Availability.available)];
        await settle(t, 6);
        expect(mark, findsNothing);
        semantics.dispose();
        await close(t);
      });
    }

    for (final type in [SourceType.smb, SourceType.kinolune]) {
      testWidgets('the page names the server; nothing starts; it comes back '
          '(${type.name}, BUG-760)', (t) async {
        await open(t, type: type);
        Navigator.of(t.element(find.byType(AppShell))).push(
          MaterialPageRoute<void>(
            builder: (_) => MovieDetailScreen(item: film),
          ),
        );
        await settle(t, 10);
        expect(find.text(l.outOfReachServer('NAS')), findsNothing);
        monitor.targets = [_target(nas, Availability.unavailable)];
        await t.pump(const Duration(seconds: 11));
        await settle(t, 6);
        expect(find.text(l.outOfReachServer('NAS')), findsOneWidget);
        await t.tap(find.text(l.commonPlay));
        await settle(t, 8);
        expect(find.byType(MovieDetailScreen), findsOneWidget);
        expect(find.byType(PlayerScreen), findsNothing);
        expect(find.text(l.outOfReachServer('NAS')), findsNWidgets(2));
        expect(monitor.retried, contains('source:$nas'));
        monitor.targets = [_target(nas, Availability.available)];
        await settle(t, 8);
        expect(find.byKey(const ValueKey('out-of-reach-notice')), findsNothing);
        await close(t);
      });
    }

    testWidgets('a refused password says so and asks for it (BUG-517)', (
      t,
    ) async {
      await open(t);
      monitor.targets = [_target(nas, Availability.noAccess)];
      await t.pump(const Duration(seconds: 11));
      await settle(t, 6);
      expect(find.text(l.availabilityLineNoAccess('NAS')), findsOneWidget);
      expect(find.text(l.availabilityReasonPassword), findsOneWidget);
      Navigator.of(t.element(find.byType(AppShell))).push(
        MaterialPageRoute<void>(builder: (_) => MovieDetailScreen(item: film)),
      );
      await settle(t, 10);
      final words = find.text(
        '${l.availabilityLineNoAccess('NAS')}. ${l.availabilityReasonPassword}',
      );
      expect(words, findsOneWidget);
      await t.tap(find.text(l.commonPlay));
      await settle(t, 8);
      expect(words, findsNWidgets(2));
      await t.tap(find.byKey(const ValueKey('out-of-reach-fix')).last);
      await settle(t, 8);
      expect(find.text(l.sourcesEditTitle), findsOneWidget);
      await close(t);
    });
  });

  test('without colour is grey, and full colour is as it was', () {
    final grey = outOfReachMatrix(1);
    expect(grey.sublist(0, 3), grey.sublist(5, 8));
    expect(grey.sublist(5, 8), grey.sublist(10, 13));
    final full = outOfReachMatrix(0);
    expect(full.sublist(0, 3), [1, 0, 0]);
  });
}

/// Every title is on the source [only].
class _Library extends FakeLibrary implements LibraryReach {
  _Library(super.items) : super.items();

  String? only;

  @override
  Future<Set<String>> unreachable(Set<String> down) async =>
      down.contains(only) ? const {'m-alpha'} : const {};
}

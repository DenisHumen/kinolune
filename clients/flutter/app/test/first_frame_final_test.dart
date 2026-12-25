// SPDX-License-Identifier: MPL-2.0
//
// UI-076: the first frame of Home is final for what is on this device. The
// parts of Home that read the library on their own answer late here; the
// frame waits for them, and nothing on the page changes afterwards.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/app.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/start/first_frame.dart';
import 'package:kinolune/start/start_trace.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

const _late = Duration(milliseconds: 60);

/// Films only, whose rows, favorites, books and notices come [_late].
class _LateLibrary extends FakeLibrary implements LibraryAnimeDb {
  _LateLibrary()
    : super.items([
        for (var i = 0; i < 30; i++)
          LibraryItem(
            id: 'm$i',
            kind: ItemKind.movie,
            title: 'Film $i',
            filePath: '/films/m$i.mkv',
            addedAt: DateTime(2026, 1, 1 + i),
          ),
      ]);

  Future<T> _slow<T>(T v) => Future.delayed(_late, () => v);

  @override
  Stream<List<LibraryItem>> recentlyAdded({
    ItemKind kind = ItemKind.movie,
    int limit = 20,
  }) => super.recentlyAdded(kind: kind, limit: limit).asyncMap(_slow);

  @override
  Stream<List<LibraryItem>> favorites({bool pinnedOnly = false}) =>
      super.favorites(pinnedOnly: pinnedOnly).asyncMap(_slow);

  @override
  Stream<List<Audiobook>> audiobooks() => super.audiobooks().asyncMap(_slow);

  @override
  Future<int> framesToSend() => _slow(3);

  @override
  String? animeDbBundledPath;
  @override
  bool animeDataUpdates = false;
  @override
  bool animeFrameSearch = false;
  @override
  Future<AnimeDbStatus?> animeDbStatus() async => null;
  @override
  Future<AnimeDbRefresh> refreshAnimeDb({bool force = false}) async =>
      AnimeDbRefresh.upToDate;
}

/// Every text of the page with its place.
Map<String, Offset> _page(WidgetTester t) {
  final out = <String, Offset>{};
  for (final e in find.byType(Text).evaluate()) {
    final text = (e.widget as Text).data;
    if (text != null) {
      out[text] = (e.renderObject! as RenderBox).localToGlobal(Offset.zero);
    }
  }
  return out;
}

void main() {
  setUpAll(loadAppFonts);
  final notice = find.byKey(const ValueKey('home-frame-search-notice'));

  for (final seen in [true, false]) {
    testWidgets('Home does not change after its first frame '
        '(${seen ? 'nothing to say' : 'with a notice'})', (t) async {
      setSurface(t, const Size(1280, 1400));
      final prefs = MemoryPreferences()
        ..values[Preferences.onboardingDone] = 'true';
      if (seen) prefs.values[Preferences.animeFrameSearchNotice] = 'seen';
      final s = AppServices(
        library: _LateLibrary(),
        secureStore: MemorySecureStore(),
        preferences: prefs,
      );
      await s.initFirst();
      final trace = StartTrace.instance;
      t.binding
        ..resetFirstFrameSent()
        // The clock of a test starts anew, that of the frames does not.
        ..resetEpoch();
      var drawn = false;
      unawaited(
        drawFirstScreen(
          () =>
              runApp(KinoluneApp(services: s, formFactor: FormFactor.desktop)),
          trace: trace,
          // Not the clock of a busy computer.
          atMost: const Duration(minutes: 1),
          partsAtMost: const Duration(minutes: 1),
        ).then((_) => drawn = true),
      );
      for (var i = 0; i < 200 && !drawn; i++) {
        await t.pump(const Duration(milliseconds: 4));
      }
      expect(drawn, isTrue);
      expect(FirstFramePart.allRead, isTrue);
      await t.pump();

      final recent = find.byKey(const ValueKey('home-shelf-recent'));
      expect(recent, findsOneWidget);
      expect(
        t.getTopLeft(recent).dy,
        lessThan(
          t.getTopLeft(find.byKey(const ValueKey('home-row-movies'))).dy,
        ),
      );
      expect(notice, seen ? findsNothing : findsOneWidget);
      final first = _page(t);
      await settle(t, 20);
      expect(_page(t), first);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }
}

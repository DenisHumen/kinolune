// SPDX-License-Identifier: MPL-2.0
//
// SRV-012: "Optimize for download" of a title on the user's Kinolune
// server. The download sheet offers the original or an optimized copy at
// 8 or 4 Mbit/s with its picture and size; the chosen bit rate goes to the
// core; while the server prepares the copy the button and the Downloads
// screen say so, then the copy downloads like any other. Titles of other
// sources download at once, without the sheet. Phone and desktop, ru, en
// and uk.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_offline.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/offline/offline_downloads.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/detail_actions.dart' show DetailRoundButton;
import 'package:kinolune/screens/downloads_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

final _now = DateTime(2026, 12, 2, 20);

const _path = 'https://nas.local:8487/Films/Movies/Arrival (2016)/Arrival.mkv';

LibraryItem _movie(String id, String title) => LibraryItem(
  id: id,
  kind: ItemKind.movie,
  title: title,
  year: 2016,
  filePath: _path,
  streamUri: 'http://127.0.0.1:1/t/1/Movies/$id.mkv',
  addedAt: _now,
  // Two hours: about 3.4 GiB at 4 Mbit/s.
  durationMs: 2 * 3600 * 1000,
);

Future<(AppServices, FakeOfflineBackend)> _services(Locale locale) async {
  final lib = FakeLibrary.items([
    _movie('m1', 'Arrival'),
    _movie('m2', 'Blade Runner'),
  ]);
  final backend = FakeOfflineBackend(
    titles: {'m1': 'Arrival', 'm2': 'Blade Runner'},
  );
  // Arrival is on a Kinolune server, Blade Runner on a share.
  backend.optimizable.add('m1');
  final s = AppServices(
    library: lib,
    secureStore: MemorySecureStore(),
    preferences: MemoryPreferences(),
    playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    clock: () => _now,
    offline: OfflineController(backend),
  );
  await s.init();
  await s.setLocale(locale);
  return (s, backend);
}

const _sizes = {
  FormFactor.phone: Size(390, 844),
  FormFactor.desktop: Size(1280, 800),
};

Future<void> _openMovie(
  WidgetTester t,
  AppServices s,
  FormFactor form,
  String title,
) async {
  setSurface(t, _sizes[form]!, dpr: form == FormFactor.phone ? 2 : 1);
  await t.pumpWidget(testApp(s, formFactor: form, section: Section.movies));
  await settle(t, 10);
  await t.tap(find.text(title).first);
  await settle(t, 10);
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

/// DSN-038: the movie page's «Скачать» is a round button; its label (the
/// tooltip, screen readers) follows the copy.
String _offlineLabel(WidgetTester t) => t
    .widget<DetailRoundButton>(
      find.descendant(
        of: find.byKey(const ValueKey('offline-button')),
        matching: find.byType(DetailRoundButton),
      ),
    )
    .label;

void main() {
  setUpAll(loadAppFonts);

  for (final form in _sizes.keys) {
    for (final lang in ['ru', 'en', 'uk']) {
      testWidgets('${form.name} $lang: an optimized copy of a server title', (
        t,
      ) async {
        final l = lookupAppLocalizations(Locale(lang));
        final (s, backend) = await _services(Locale(lang));
        await _openMovie(t, s, form, 'Arrival');
        final button = find.byKey(const ValueKey('offline-button'));
        await t.ensureVisible(button);
        await t.tap(button);
        await settle(t, 6);

        // The sheet: the original and two optimized copies.
        expect(find.byKey(const ValueKey('offline-quality-sheet')), findsOne);
        expect(find.text(l.offlineQualityTitle), findsOne);
        expect(find.text(l.offlineQualityOriginal), findsOne);
        expect(find.text(l.offlineQualityOptimized('8')), findsOne);
        expect(find.text(l.offlineQualityOptimized('4')), findsOne);
        expect(find.textContaining('1080p'), findsOne);
        expect(find.textContaining('720p'), findsOne);
        expect(find.text(l.offlineQualityNote), findsOne);
        await t.tap(find.byKey(const ValueKey('offline-quality-4000')));
        await settle(t, 6);
        expect(backend.requested.single.id, 'm1');
        expect(backend.requested.single.optimizeKbps, 4000);

        // The server prepares the copy, then it downloads.
        expect(_offlineLabel(t), l.offlineStatePreparing);
        backend.advance(.5);
        await settle(t, 4);
        expect(_offlineLabel(t), contains('50'));
        backend.advance(1);
        await settle(t, 4);
        expect(_offlineLabel(t), l.offlineDownloaded);
        await _close(t);
      });
    }
  }

  testWidgets('the original from the sheet, and no sheet off a server', (
    t,
  ) async {
    final (s, backend) = await _services(const Locale('en'));
    await _openMovie(t, s, FormFactor.desktop, 'Arrival');
    await t.tap(find.byKey(const ValueKey('offline-button')));
    await settle(t, 6);
    await t.tap(find.byKey(const ValueKey('offline-quality-original')));
    await settle(t, 6);
    expect(backend.requested.single.optimizeKbps, isNull);
    await _close(t);

    await _openMovie(t, s, FormFactor.desktop, 'Blade Runner');
    await t.tap(find.byKey(const ValueKey('offline-button')));
    await settle(t, 6);
    expect(find.byKey(const ValueKey('offline-quality-sheet')), findsNothing);
    expect(backend.requested, hasLength(2));
    expect(backend.requested.last.optimizeKbps, isNull);
    await _close(t);
  });

  testWidgets('the Downloads screen tells the server prepares the copy', (
    t,
  ) async {
    final (s, backend) = await _services(const Locale('ru'));
    final l = lookupAppLocalizations(const Locale('ru'));
    await s.offline!.download(
      const OfflineTarget.item('m1', optimizeKbps: 8000),
    );
    setSurface(t, const Size(1280, 800));
    await t.pumpWidget(testApp(s));
    await settle(t, 4);
    final nav = t.state<NavigatorState>(find.byType(Navigator).first);
    // Not awaited: the route stays open.
    // ignore: unawaited_futures
    nav.push(MaterialPageRoute<void>(builder: (_) => const DownloadsScreen()));
    await settle(t, 6);
    expect(find.textContaining(l.offlineStatePreparing), findsOne);
    expect(find.textContaining(l.offlineOptimizedLabel('8')), findsOne);
    expect(backend.items.single.optimizeKbps, 8000);
    await _close(t);
  });
}

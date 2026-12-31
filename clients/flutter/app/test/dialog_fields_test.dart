// SPDX-License-Identifier: MPL-2.0
//
// BUG-446: a window with fields of text closes over some frames, and the
// keyboard that goes down lays it out again meanwhile.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/flavor.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/features/music/scrobbling.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

/// Only there: the rows are shown when the core can scrobble.
class _Backend implements ScrobbleBackend {
  @override
  bool get hasProjectLastfmKey => false;

  @override
  Future<ScrobbleStatus> configure({
    String? lastfmSessionKey,
    String? lastfmApiKey,
    String? lastfmSecret,
    String? listenbrainzToken,
  }) async => const ScrobbleStatus();

  @override
  Future<ScrobbleStatus> flush() async => const ScrobbleStatus();

  @override
  Object? noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  setUpAll(loadAppFonts);

  Future<AppServices> open(WidgetTester t) async {
    setSurface(t, const Size(402, 874), dpr: 2);
    final services = AppServices(
      library: FakeLibrary.demo(scanStepDelay: Duration.zero),
      secureStore: MemorySecureStore(),
      scrobbleBackend: _Backend(),
    );
    await services.init();
    await services.setShowAdvancedSettings(true);
    services.locale.value = const Locale('ru');
    await t.pumpWidget(
      testApp(
        services,
        formFactor: FormFactor.phone,
        section: Section.settings,
      ),
    );
    await settle(t);
    await openSettingsGroup(t, 'playback');
    return services;
  }

  /// Closes the window by [button] while the keyboard goes down.
  Future<void> close(WidgetTester t, String button) async {
    await t.tap(find.widgetWithText(KButton, button).last);
    for (var up = 260.0; up >= 0; up -= 26) {
      t.view.viewInsets = FakeViewPadding(bottom: up * 2);
      await t.pump(const Duration(milliseconds: 16));
    }
    await settle(t);
    expect(t.takeException(), isNull);
  }

  for (final (row, field) in [
    // A store build does not ask for a key of one's own (PKG-013).
    if (AppFlavor.keylessServices)
      ('Ключ API Last.fm', 'scrobble-lastfm-api-key'),
    ('ListenBrainz', 'scrobble-listenbrainz-token'),
  ]) {
    testWidgets('«$row» can be closed with the keyboard up', (t) async {
      final services = await open(t);
      addTearDown(t.view.resetViewInsets);
      final tile = find.text(row).last;
      await t.scrollUntilVisible(
        tile,
        200,
        scrollable: pageScrollables().first,
      );
      await showClear(t, tile);
      await settle(t, 4);
      if (field.contains('token')) {
        await t.tap(find.text('Подключить').last);
      } else {
        await t.tap(tile);
      }
      await settle(t);
      expect(find.byKey(ValueKey(field)), findsOneWidget);
      t.view.viewInsets = const FakeViewPadding(bottom: 520);
      await settle(t);
      await t.enterText(find.byKey(ValueKey(field)), 'abc');
      await close(t, 'Отмена');
      expect(find.byKey(ValueKey(field)), findsNothing);
      await t.pumpWidget(const SizedBox());
      services.scrobbling.dispose();
      await settle(t, 2);
    });
  }

  testWidgets('the equalizer says its units in words of the language and '
      'its name once', (t) async {
    final services = await open(t);
    final tile = find.byKey(const ValueKey('settings-music-equalizer'));
    await t.scrollUntilVisible(tile, 200, scrollable: pageScrollables().first);
    await showClear(t, tile);
    await settle(t, 4);
    await t.tap(tile);
    await settle(t);
    // The name of the page and of the switch.
    expect(find.text('Эквалайзер'), findsNWidgets(2));
    await t.tap(find.byKey(const ValueKey('eq-enabled')));
    await settle(t, 4);
    await t.tap(find.byKey(const ValueKey('eq-preset-rock')));
    await settle(t, 4);
    await t.scrollUntilVisible(
      find.text('16 кГц'),
      200,
      scrollable: pageScrollables().last,
    );
    expect(find.text('1 кГц'), findsOneWidget);
    expect(find.text('−2.0 дБ'), findsOneWidget);
    expect(find.text('+4.0 дБ'), findsWidgets);
    await t.pumpWidget(const SizedBox());
    services.scrobbling.dispose();
    await settle(t, 2);
  });

  testWidgets('the switch of the rare settings is a row for VoiceOver, not '
      'the whole page', (t) async {
    final semantics = t.ensureSemantics();
    final services = await open(t);
    final row = find.byKey(const ValueKey('settings-advanced-playback'));
    await showClear(t, row);
    await settle(t, 4);
    final node = t.getSemantics(
      find.descendant(of: row, matching: find.byType(KFocusable)).first,
    );
    expect(node.rect.height, lessThan(140));
    semantics.dispose();
    await t.pumpWidget(const SizedBox());
    services.scrobbling.dispose();
    await settle(t, 2);
  });
}

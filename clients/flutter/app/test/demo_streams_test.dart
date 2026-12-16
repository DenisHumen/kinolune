// SPDX-License-Identifier: MPL-2.0
//
// BUG-125: the demo library's streams may be listened to again, as the real
// ones: Music scrolled down and back builds its blocks anew.
// BUG-159: the message of a build without a player engine is drawn in the
// real app, whose localizations are those of `material_ui`.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/library/library_queries.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' show PlayerUnavailableView;

import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);

  test('streams of the demo library and pairs of them, twice', () async {
    final library = FakeLibrary.demo(scanStepDelay: Duration.zero);
    final favorites = library.favorites();
    expect(await favorites.first, await favorites.first);
    final pair = combineLatest2(
      favorites,
      library.continueWatching(),
      (a, b) => (a.length, b.length),
    );
    expect(await pair.first, await pair.first);
  });

  for (final (form, size) in [
    (FormFactor.phone, const Size(393, 852)),
    (FormFactor.desktop, const Size(1280, 800)),
  ]) {
    testWidgets('Music, down and back (${form.name})', (t) async {
      setSurface(t, size);
      final s = await demoServices();
      await t.pumpWidget(testApp(s, formFactor: form, section: Section.music));
      await settle(t);
      final page = find.byType(Scrollable).first;
      for (final dy in [-1500.0, -1500.0, -1500.0, 1500.0, 1500.0, 1500.0]) {
        await t.drag(page, Offset(0, dy), warnIfMissed: false);
        await settle(t, 4);
        expect(t.takeException(), isNull);
      }
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('no player engine: a message, not a red screen', (t) async {
    setSurface(t, const Size(393, 852));
    final s = await demoServices();
    await t.pumpWidget(testApp(s, formFactor: FormFactor.phone));
    await settle(t);
    Navigator.of(
      t.element(find.byType(Scaffold).first),
      rootNavigator: true,
    ).push(
      MaterialPageRoute<void>(
        builder: (context) => PlayerUnavailableView(
          title: 'Sample clip',
          onBack: () => Navigator.of(context).pop(),
        ),
      ),
    );
    await settle(t);
    expect(t.takeException(), isNull);
    expect(find.text('Sample clip'), findsOneWidget);
    await capture(t, 'player-unavailable');
    await t.tap(find.byKey(const ValueKey('player-unavailable-back')));
    await settle(t);
    expect(find.byType(PlayerUnavailableView), findsNothing);
    await t.pumpWidget(const SizedBox());
  });
}

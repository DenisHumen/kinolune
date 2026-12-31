// SPDX-License-Identifier: MPL-2.0
//
// PKG-013: what a reviewer of a store reads in the settings: nothing that is
// not finished, and no word of updates, which the store does by itself.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/flavor.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/subtitles/opensubtitles_section.dart';
import 'package:kinolune/widgets/kinolune_plus.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_trakt.dart';
import 'support/test_app.dart';

class _NoKeys extends FakeLibrary {
  _NoKeys() : super(scanStepDelay: Duration.zero);

  @override
  bool get openSubtitlesHasProjectKey => false;
}

void main() {
  testWidgets('the settings of a store build name only what is ready', (
    t,
  ) async {
    // On sale: only then the achievements are offered at all.
    debugKinolunePlusLaunched = true;
    addTearDown(() => debugKinolunePlusLaunched = null);
    setSurface(t, const Size(402, 2600));
    await t.pumpWidget(
      testApp(
        await demoServices(),
        formFactor: FormFactor.phone,
        section: Section.settings,
      ),
    );
    await settle(t, 10);
    await openSettingsGroup(t, 'about');
    await settle(t, 10);
    await openAdvancedSettings(t);
    await settle(t, 10);
    final words = [
      for (final e in find.byType(Text).evaluate())
        (e.widget as Text).data ?? '',
    ].join('\n').toLowerCase();
    expect(words, contains('storage'));
    expect(words, isNot(contains('beta')));
    for (final word in ['experimental', 'not finished', 'update']) {
      expect(words, AppFlavor.isFull ? contains(word) : isNot(contains(word)));
    }
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('a store build does not name Trakt without a key of its own', (
    t,
  ) async {
    setSurface(t, const Size(402, 2600));
    for (final configured in [false, true]) {
      final services = await demoServices();
      services.trakt = FakeTrakt()..configured = configured;
      await t.pumpWidget(
        testApp(
          services,
          formFactor: FormFactor.phone,
          section: Section.settings,
        ),
      );
      await settle(t, 10);
      await openSettingsGroup(t, 'devices');
      await settle(t, 10);
      // Without a key it is among the rare settings (BUG-447).
      if (AppFlavor.isFull && !configured) {
        await openAdvancedSettings(t);
        await settle(t, 10);
      }
      expect(
        find.byKey(const ValueKey('settings-section-trakt')),
        // The full build keeps the own app among the rare rows (BUG-502).
        configured ? findsOneWidget : findsNothing,
      );
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    }
  });

  testWidgets('no OpenSubtitles key: a store build says where the subtitles '
      'are and asks for nothing', (t) async {
    setSurface(t, const Size(402, 900));
    final services = await demoServices(library: _NoKeys());
    await t.pumpWidget(testApp(services, formFactor: FormFactor.phone));
    await settle(t, 10);
    t
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => const OnlineSubtitlesScreen(),
          ),
        );
    await settle(t, 10);
    await capture(t, 'subtitles-online');
    expect(
      find.byKey(const ValueKey('subtitles-online-subdl-only')),
      AppFlavor.isFull ? findsNothing : findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('opensubtitles-key')),
      AppFlavor.isFull ? findsOneWidget : findsNothing,
    );
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  test('a store build does not name Last.fm without a key', () async {
    final scrobbling = (await demoServices()).scrobbling;
    expect(scrobbling.needsOwnLastfmKey, isTrue);
    expect(scrobbling.offersLastfm, AppFlavor.isFull);
  });
}

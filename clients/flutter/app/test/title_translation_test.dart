// SPDX-License-Identifier: MPL-2.0
//
// META-041: titles translated for the search — the switch in Settings (on
// by default, remembered), the size of the models and their deletion, no
// download over mobile data, and the reason in the review inbox. With
// KINOLUNE_SCREENSHOTS_DIR set the frames are written there.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/review/review_inbox_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

final ru = lookupAppLocalizations(const Locale('ru'));

class _Translating extends FakeLibrary implements LibraryTitleTranslation {
  _Translating({this.bytes = 0, this.fails = false})
    : super.demo(scanStepDelay: Duration.zero);

  int bytes;
  final bool fails;

  @override
  bool titleTranslation = false;
  @override
  bool Function() mayDownloadTitleModels = () => false;

  @override
  Future<TitleModels> titleModels() async =>
      TitleModels(bytes: bytes, downloadBytes: 12810369);

  @override
  Future<void> deleteTitleModels() async {
    if (fails) throw StateError('busy');
    bytes = 0;
  }
}

void main() {
  setUpAll(loadAppFonts);

  final tile = find.byKey(const ValueKey('settings-title-translation'));
  final delete = find.byKey(const ValueKey('settings-title-models-delete'));

  Future<void> open(
    WidgetTester t,
    AppServices services, {
    FormFactor formFactor = FormFactor.desktop,
  }) async {
    services.locale.value = const Locale('ru');
    await t.pumpWidget(
      testApp(services, formFactor: formFactor, section: Section.settings),
    );
    await settle(t);
    // DSN-029: in the «library» group of Settings.
    if (formFactor == FormFactor.phone) await openSettingsGroup(t, 'library');
    await t.ensureVisible(tile);
    await settle(t, 2);
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  testWidgets('the switch is on by default, says the size, is remembered', (
    t,
  ) async {
    setSurface(t, const Size(1280, 800));
    final library = _Translating();
    final services = await demoServices(
      advancedSettings: true,
      library: library,
    );
    expect(services.titleTranslation.value, isTrue);
    expect(library.titleTranslation, isTrue);
    expect(library.mayDownloadTitleModels(), isTrue);
    await open(t, services);
    expect(find.text(ru.settingsTitleTranslation), findsOneWidget);
    expect(find.textContaining('13 МБ'), findsOneWidget);
    expect(delete, findsNothing, reason: 'nothing to delete');

    await t.tap(tile);
    await settle(t, 2);
    expect(library.titleTranslation, isFalse);
    expect(
      await services.preferences.read(Preferences.titleTranslation),
      'false',
    );
    await t.tap(tile);
    await settle(t, 2);
    expect(library.titleTranslation, isTrue);
    expect(
      await services.preferences.read(Preferences.titleTranslation),
      isNull,
    );
    await close(t);
  });

  testWidgets('downloaded models are shown with their size and deleted', (
    t,
  ) async {
    setSurface(t, const Size(1280, 800));
    final services = await demoServices(
      advancedSettings: true,
      library: _Translating(bytes: 18046308),
    );
    await open(t, services);
    expect(find.text(ru.settingsTitleModelsSize('18 МБ')), findsOneWidget);
    await t.ensureVisible(delete);
    await settle(t, 2);
    await t.tap(delete);
    await settle(t, 4);
    expect(find.text(ru.settingsTitleModelsDeleted), findsOneWidget);
    expect(delete, findsNothing);
    await close(t);
  });

  // BUG-269: the shell keeps Settings alive, so the size was read once.
  testWidgets('models downloaded while Settings is open can be deleted', (
    t,
  ) async {
    setSurface(t, const Size(1280, 800));
    final library = _Translating();
    final services = await demoServices(
      advancedSettings: true,
      library: library,
    );
    await open(t, services);
    expect(delete, findsNothing);

    library
      ..bytes = 18046308
      ..recognitionStatus = library.recognitionStatus.copyWith(
        lastCheck: DateTime(2026, 12, 23),
      );
    await settle(t, 4);
    expect(find.text(ru.settingsTitleModelsSize('18 МБ')), findsOneWidget);
    await close(t);
  });

  testWidgets('a failed deletion is said and the models stay', (t) async {
    setSurface(t, const Size(1280, 800));
    final services = await demoServices(
      advancedSettings: true,
      library: _Translating(bytes: 18046308, fails: true),
    );
    await open(t, services);
    await t.ensureVisible(delete);
    await settle(t, 2);
    await t.tap(delete);
    await settle(t, 4);
    expect(find.text(ru.settingsTitleModelsNotDeleted), findsOneWidget);
    expect(delete, findsOneWidget);
    await close(t);
  });

  test('the review inbox says the work was found by a translation', () {
    const s = MatchSignals(
      provider: 'translation',
      title: 0.9,
      tier: 'variant',
      matchedTitle: 'Cyborgs',
    );
    expect(reviewWhy(ru, s), contains(ru.reviewWhyTranslated));
    expect(
      reviewSignals(ru, s).map((x) => x.text),
      contains(ru.reviewWhyTranslated),
    );
  });

  for (final (name, ff, size) in <(String, FormFactor, Size)>[
    ('desktop', FormFactor.desktop, const Size(1280, 800)),
    ('phone', FormFactor.phone, const Size(390, 844)),
  ]) {
    testWidgets('screenshots on $name', (t) async {
      setSurface(t, size, dpr: name == 'phone' ? 2 : 1);
      final services = await demoServices(
        advancedSettings: true,
        library: _Translating(bytes: 18046308),
      );
      await open(t, services, formFactor: ff);
      await Scrollable.ensureVisible(t.element(tile), alignment: 0.4);
      await settle(t, 4);
      expect(delete, findsOneWidget);
      expect(t.takeException(), isNull);
      await capture(t, 'title-translation-$name');
      await close(t);
    });
  }
}

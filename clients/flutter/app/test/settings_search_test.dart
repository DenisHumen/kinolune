// SPDX-License-Identifier: MPL-2.0
//
// BUG-064: the settings search finds every section by its own title, in
// every app language, so a section whose title is missing from its search
// terms cannot slip in again; «Плеер»/«Media3»/«Звук»/«passthrough» find
// «Воспроизведение».

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/screens/settings_screen.dart' show SettingsGroup;
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/settings_tiles.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

const _locales = ['ru', 'en', 'uk'];

Finder get _field => find.byKey(const ValueKey('settings-search'));

Finder _titled(String title) => find.byWidgetPredicate(
  (w) => w is SettingsSection && w.title == title,
  skipOffstage: false,
);

/// The titles of every section on the page, built or not yet scrolled to.
List<String> _titles() => [
  for (final e in find.byType(SettingsSection, skipOffstage: false).evaluate())
    (e.widget as SettingsSection).title,
];

/// DSN-029: the titles of every section, group by group.
Future<List<String>> _allTitles(WidgetTester t) async {
  final all = <String>{};
  for (final g in SettingsGroup.values) {
    if (find.byKey(ValueKey('settings-group-${g.name}')).evaluate().isEmpty) {
      continue;
    }
    await openSettingsGroup(t, g.name);
    all.addAll(_titles());
  }
  return all.toList();
}

Future<AppServices> _open(WidgetTester t, String locale) async {
  final s = await demoServices(preferences: MemoryPreferences());
  s.locale.value = Locale(locale);
  await s.setShowAdvancedSettings(true);
  setSurface(t, const Size(1280, 800));
  await t.pumpWidget(testApp(s, section: Section.settings));
  await settle(t, 8);
  return s;
}

Future<void> _search(WidgetTester t, String text) async {
  await t.enterText(_field, text);
  await settle(t, 4);
}

void main() {
  setUpAll(loadAppFonts);

  for (final locale in _locales) {
    testWidgets('$locale: every section is found by its own title', (t) async {
      await _open(t, locale);
      final titles = await _allTitles(t);
      // Simple and rare sections of every group.
      expect(titles.length, greaterThanOrEqualTo(12), reason: '$titles');
      final missed = <String>[];
      for (final title in titles) {
        await _search(t, title);
        if (_titled(title).evaluate().isEmpty) missed.add(title);
        // A part of the title, the way people type, finds it too.
        final word = title.split(RegExp(r'[\s,·]+')).first;
        if (word.length >= 3) {
          await _search(t, word.toLowerCase());
          if (_titled(title).evaluate().isEmpty) missed.add('$title ($word)');
        }
      }
      expect(missed, isEmpty, reason: 'not found by search: $missed');
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('$locale: player, Media3, sound, passthrough → playback', (
      t,
    ) async {
      await _open(t, locale);
      final l = lookupAppLocalizations(Locale(locale));
      for (final query in [
        l.settingsAndroidPlayer,
        'Media3',
        'media3',
        l.settingsAudioOutput,
        'passthrough',
        l.settingsAudioOutputDecode,
      ]) {
        await _search(t, query);
        expect(
          _titled(l.settingsPlaybackTitle),
          findsOneWidget,
          reason: '«$query» did not find ${l.settingsPlaybackTitle}',
        );
      }
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }
}

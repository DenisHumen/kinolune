// SPDX-License-Identifier: MPL-2.0
//
// Settings v2 (DSN-029; before: UI-041): the top level is a short list of
// groups; every section of the old long page lives in exactly one group;
// a group shows its simple sections first and the rare ones behind
// «Дополнительно» (each group remembers its own, ADR-0232; the old single
// switch, when it was on, opens every group); the search finds every section,
// simple or rare, rare rows included; a desktop shows two panes, a phone and a TV
// push a group page; the TV remote reaches everything. With
// KINOLUNE_SCREENSHOTS_DIR set the frames are written there:
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots \
//     flutter test test/settings_basic_advanced_test.dart

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/settings_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/settings_tiles.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_trakt.dart';
import 'support/test_app.dart';

final _en = lookupAppLocalizations(const Locale('en'));
final _ru = lookupAppLocalizations(const Locale('ru'));

/// Every section of the demo build, by group: the simple ones, then the
/// rare ones behind «Дополнительно». The demo has no profiles (core-less),
/// no Trakt, no server, no haptics/sounds on desktop.
const _simple = {
  'library': ['library'],
  'playback': ['playback'],
  'interface': ['language', 'tv-mode', 'appearance'],
  'profile': ['recommendations'],
  'devices': ['devices'],
  'twitch': ['twitch'],
  'about': ['about'],
};
const _rare = {
  'library': ['metadata', 'network', 'connections'],
  'playback': ['shows', 'trailers', 'music', 'scrobble'],
  // LIB-032: with «Персональные подборки» the group has a simple section.
  'profile': ['privacy'],
  'about': ['storage'],
};

/// Every `settings-section-*` on the page, built or not yet scrolled to.
Set<String> _sections() => {
  for (final e
      in find
          .byWidgetPredicate(
            (w) =>
                w.key is ValueKey<String> &&
                (w.key! as ValueKey<String>).value.startsWith(
                  'settings-section-',
                ),
            skipOffstage: false,
          )
          .evaluate())
    (e.widget.key! as ValueKey<String>).value.substring(
      'settings-section-'.length,
    ),
};

Finder _section(String name) =>
    find.byKey(ValueKey('settings-section-$name'), skipOffstage: false);

Finder _group(String name) => find.byKey(ValueKey('settings-group-$name'));

Finder get _switch =>
    find.byKey(const ValueKey('settings-advanced'), skipOffstage: false);

Future<void> _open(
  WidgetTester t,
  AppServices s, {
  FormFactor ff = FormFactor.desktop,
  Size size = const Size(1280, 800),
  double dpr = 1,
}) async {
  setSurface(t, size, dpr: dpr);
  await t.pumpWidget(testApp(s, formFactor: ff, section: Section.settings));
  await settle(t, 8);
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

Future<void> _tapSwitch(WidgetTester t) async {
  await t.ensureVisible(_switch);
  await settle(t, 3);
  await t.tap(_switch);
  await settle(t, 6);
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('desktop: the groups and the first group side by side', (
    t,
  ) async {
    final s = await demoServices(preferences: MemoryPreferences());
    await _open(t, s);
    final groups = [
      for (final g in SettingsGroup.values)
        if (_group(g.name).evaluate().isNotEmpty) g.name,
    ];
    expect(groups, _simple.keys.toList());
    expect(groups.length, lessThanOrEqualTo(8));
    // Library & sources first and open: the main thing to set up.
    expect(_sections(), {'library'});
    expect(find.byKey(const ValueKey('settings-group-title')), findsOneWidget);
    expect(_switch, findsOneWidget);
    expect(s.advancedSettingsGroups.value, isEmpty);
    await _close(t);
  });

  testWidgets('every section lives in one group; rare ones behind the switch', (
    t,
  ) async {
    final prefs = MemoryPreferences();
    final s = await demoServices(preferences: prefs);
    await _open(t, s);
    final seen = <String>{};
    for (final g in _simple.keys) {
      await t.tap(_group(g));
      await settle(t, 6);
      expect(_sections(), _simple[g]!.toSet(), reason: g);
      seen.addAll(_sections());
      expect(_switch, _rare.containsKey(g) ? findsOneWidget : findsNothing);
    }
    // The switch of one group opens the rare sections of that group only.
    await t.tap(_group('about'));
    await settle(t, 6);
    await _tapSwitch(t);
    expect(s.advancedSettingsGroups.value, {SettingsGroup.about});
    expect(await prefs.read(Preferences.settingsAdvancedGroups), 'about');
    expect(_sections(), {..._simple['about']!, ..._rare['about']!});
    for (final g in _simple.keys) {
      if (g == 'about') continue;
      await t.tap(_group(g));
      await settle(t, 6);
      expect(_sections(), _simple[g]!.toSet(), reason: '$g stays closed');
      if (_rare.containsKey(g)) {
        expect(t.widget<SettingsSwitchTile>(_switch).value, isFalse);
      }
    }
    // Each group's own switch opens its rare sections, after the switch.
    for (final g in _rare.keys) {
      await t.tap(_group(g));
      await settle(t, 6);
      if (g != 'about') await _tapSwitch(t);
      final all = {..._simple[g]!, ..._rare[g]!};
      expect(_sections(), all, reason: g);
      seen.addAll(_sections());
      final switchY = t.getTopLeft(_switch).dy;
      for (final r in _rare[g]!) {
        expect(t.getTopLeft(_section(r)).dy, greaterThan(switchY), reason: r);
      }
    }
    // Nothing lost: every section of the old page (demo build) is reachable.
    expect(seen, {
      for (final v in _simple.values) ...v,
      for (final v in _rare.values) ...v,
    });
    expect(
      await prefs.read(Preferences.settingsAdvancedGroups),
      'library,playback,profile,about',
    );
    await _close(t);

    // A new start with the same preferences keeps each group as it was.
    final again = await demoServices(preferences: prefs);
    expect(again.advancedSettingsGroups.value, {
      SettingsGroup.library,
      SettingsGroup.playback,
      SettingsGroup.profile,
      SettingsGroup.about,
    });
    await _open(t, again);
    expect(_section('metadata'), findsOneWidget);
    await _tapSwitch(t);
    expect(_section('metadata'), findsNothing);
    expect(again.advancedSettingsGroups.value, {
      SettingsGroup.playback,
      SettingsGroup.profile,
      SettingsGroup.about,
    });
    // Closing the library's switch leaves the other groups open.
    await t.tap(_group('playback'));
    await settle(t, 6);
    expect(_section('music'), findsOneWidget);
    await _close(t);
  });

  testWidgets('the old single switch: on opens every group, off none', (
    t,
  ) async {
    // UI-041 / first DSN-029 build: one 'true' for all groups.
    final on = MemoryPreferences();
    await on.write(Preferences.settingsAdvanced, 'true');
    final s = await demoServices(preferences: on);
    expect(s.advancedSettingsGroups.value, SettingsGroup.values.toSet());
    expect(await on.read(Preferences.settingsAdvanced), isNull);
    expect(
      await on.read(Preferences.settingsAdvancedGroups),
      SettingsGroup.values.map((g) => g.name).join(','),
    );
    await _open(t, s);
    for (final g in _rare.keys) {
      await t.tap(_group(g));
      await settle(t, 6);
      expect(_sections(), {..._simple[g]!, ..._rare[g]!}, reason: g);
    }
    // Moved once: closing one group now stays closed after a restart.
    await t.tap(_group('library'));
    await settle(t, 6);
    await _tapSwitch(t);
    await _close(t);
    final again = await demoServices(preferences: on);
    expect(
      again.advancedSettingsGroups.value,
      SettingsGroup.values.toSet()..remove(SettingsGroup.library),
    );

    // 'false' (or nothing) opens none and is cleaned up.
    final off = MemoryPreferences();
    await off.write(Preferences.settingsAdvanced, 'false');
    final s2 = await demoServices(preferences: off);
    expect(s2.advancedSettingsGroups.value, isEmpty);
    expect(await off.read(Preferences.settingsAdvanced), isNull);
    expect(await off.read(Preferences.settingsAdvancedGroups), isNull);
    final none = await demoServices(preferences: MemoryPreferences());
    expect(none.advancedSettingsGroups.value, isEmpty);

    // Unknown names in the stored list are skipped.
    final odd = MemoryPreferences();
    await odd.write(Preferences.settingsAdvancedGroups, 'gone, playback,');
    final s3 = await demoServices(preferences: odd);
    expect(s3.advancedSettingsGroups.value, {SettingsGroup.playback});
  });

  testWidgets('search finds a rare setting with the switch off', (t) async {
    final s = await demoServices(preferences: MemoryPreferences());
    await _open(t, s);
    final field = find.byKey(const ValueKey('settings-search'));
    await t.enterText(field, _en.settingsImageCache.toLowerCase());
    await settle(t, 4);
    expect(_section('storage'), findsOneWidget);
    expect(_section('library'), findsNothing);
    expect(_switch, findsNothing);
    expect(s.advancedSettingsGroups.value, isEmpty);

    // Another rare row, by a word of its title.
    await t.enterText(field, 'RSA');
    await settle(t, 4);
    expect(_section('network'), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-ssh-rsa-keys')), findsOneWidget);

    // Simple sections are found too, and a group by its name.
    await t.enterText(field, _en.settingsLanguagesSound);
    await settle(t, 4);
    expect(_section('language'), findsOneWidget);
    await t.enterText(field, _en.settingsGroupPlayback);
    await settle(t, 4);
    expect(_sections(), containsAll(['playback', 'shows', 'music']));

    await t.enterText(field, 'zzzz-no-such-setting');
    await settle(t, 4);
    expect(find.byKey(const ValueKey('settings-search-empty')), findsOneWidget);
    expect(_sections(), isEmpty);

    // Clearing the field brings the group back.
    await t.tap(find.byKey(const ValueKey('settings-search-clear')));
    await settle(t, 4);
    expect(_section('library'), findsOneWidget);
    expect(_section('storage'), findsNothing);
    expect(_switch, findsOneWidget);
    await _close(t);
  });

  testWidgets('phone: a group opens on its own page, Back returns', (t) async {
    final s = await demoServices(preferences: MemoryPreferences());
    await _open(t, s, ff: FormFactor.phone, size: const Size(390, 844));
    expect(_sections(), isEmpty);
    expect(_group('library'), findsOneWidget);
    await t.tap(_group('playback'));
    await settle(t, 10);
    expect(find.byType(SettingsGroupScreen), findsOneWidget);
    expect(_section('playback'), findsOneWidget);
    // «Дополнительно» here opens Playback's rare sections only.
    await _tapSwitch(t);
    expect(_section('music'), findsOneWidget);
    expect(s.advancedSettingsGroups.value, {SettingsGroup.playback});
    // The bar scrolled away with the switch: back to the top first.
    await t.ensureVisible(find.byTooltip(_en.commonBack));
    await settle(t, 3);
    await t.tap(find.byTooltip(_en.commonBack));
    await settle(t, 10);
    expect(find.byType(SettingsGroupScreen), findsNothing);
    expect(_group('playback'), findsOneWidget);
    await t.tap(_group('library'));
    await settle(t, 10);
    expect(_section('library'), findsOneWidget);
    expect(_section('metadata'), findsNothing);
    expect(t.widget<SettingsSwitchTile>(_switch).value, isFalse);
    await _close(t);
  });

  testWidgets('TV: the remote opens a group and turns the switch on', (
    t,
  ) async {
    final s = await demoServices(preferences: MemoryPreferences());
    await _open(t, s, ff: FormFactor.tv, size: const Size(1920, 1080));
    bool on(Finder f) {
      final ctx = FocusManager.instance.primaryFocus?.context;
      if (ctx == null) return false;
      return find
          .descendant(of: f, matching: find.byWidget(ctx.widget))
          .evaluate()
          .isNotEmpty;
    }

    // From the search field (↓ leaves it) down to Playback.
    await t.tap(find.byKey(const ValueKey('settings-search')));
    await settle(t, 3);
    for (var i = 0; i < 20 && !on(_group('playback')); i++) {
      await pressKey(t, LogicalKeyboardKey.arrowDown);
    }
    expect(on(_group('playback')), isTrue, reason: 'never reached Playback');
    await pressKey(t, LogicalKeyboardKey.select);
    await settle(t, 10);
    expect(find.byType(SettingsGroupScreen), findsOneWidget);
    for (var i = 0; i < 60 && !on(_switch); i++) {
      await pressKey(t, LogicalKeyboardKey.arrowDown);
    }
    expect(on(_switch), isTrue, reason: 'focus never reached the switch');
    await pressKey(t, LogicalKeyboardKey.select);
    await settle(t, 6);
    expect(s.advancedSettingsGroups.value, {SettingsGroup.playback});
    expect(_section('music'), findsOneWidget);
    // Back to the groups: Library's rare sections stay closed.
    await pressKey(t, LogicalKeyboardKey.escape);
    await settle(t, 10);
    expect(find.byType(SettingsGroupScreen), findsNothing);
    for (var i = 0; i < 20 && !on(_group('library')); i++) {
      await pressKey(t, LogicalKeyboardKey.arrowUp);
    }
    expect(on(_group('library')), isTrue, reason: 'never reached Library');
    await pressKey(t, LogicalKeyboardKey.select);
    await settle(t, 10);
    expect(_section('library'), findsOneWidget);
    expect(_section('metadata'), findsNothing);
    await _close(t);
  });

  testWidgets('devices: the own Trakt app sits behind the group switch', (
    t,
  ) async {
    final s = await demoServices(
      preferences: MemoryPreferences(),
      trakt: FakeTrakt(),
    );
    await _open(t, s);
    await t.tap(_group('devices'));
    await settle(t, 6);
    final ownClient = find.byKey(
      const ValueKey('settings-trakt-client-id'),
      skipOffstage: false,
    );
    expect(ownClient, findsNothing);
    // The group has no rare section of its own, yet the switch is here and
    // names what it opens.
    expect(_switch, findsOneWidget);
    expect(
      find.textContaining(_en.traktOwnClientTitle, skipOffstage: false),
      findsOneWidget,
    );
    await _tapSwitch(t);
    expect(ownClient, findsOneWidget);
    expect(s.advancedSettingsGroups.value, {SettingsGroup.devices});
    // Closed again, the search still finds the own app's rows.
    await _tapSwitch(t);
    expect(ownClient, findsNothing);
    await t.enterText(
      find.byKey(const ValueKey('settings-search')),
      _en.traktOwnClientTitle.toLowerCase(),
    );
    await settle(t, 4);
    expect(ownClient, findsOneWidget);
    s.traktSync?.dispose();
    await _close(t);
  });

  testWidgets('a group page does not repeat its title on its section', (
    t,
  ) async {
    final s = await demoServices(preferences: MemoryPreferences());
    await _open(t, s, ff: FormFactor.phone, size: const Size(390, 844));
    await t.tap(_group('twitch'));
    await settle(t, 10);
    expect(_section('twitch'), findsOneWidget);
    // The page header only, not the panel's title again.
    expect(find.text(_en.settingsTwitchTitle), findsOneWidget);
    await _close(t);
  });

  testWidgets('narrow window and tablet: one list, group pages, no overflow', (
    t,
  ) async {
    // A desktop window too narrow for a phone-wide right pane.
    final s = await demoServices(preferences: MemoryPreferences());
    await _open(t, s, size: const Size(820, 1000));
    expect(_sections(), isEmpty, reason: 'two panes would be too narrow');
    await t.tap(_group('library'));
    await settle(t, 10);
    expect(_section('library'), findsOneWidget);
    expect(t.takeException(), isNull);
    await _close(t);

    // A portrait tablet.
    final tab = await demoServices(preferences: MemoryPreferences());
    await _open(
      t,
      tab,
      ff: FormFactor.phone,
      size: const Size(820, 1180),
      dpr: 2,
    );
    await t.tap(_group('library'));
    await settle(t, 10);
    expect(_section('library'), findsOneWidget);
    expect(t.takeException(), isNull);
    await _close(t);
  });

  testWidgets('first run on a phone: «Add source» above the groups', (t) async {
    final s = await demoServices(preferences: MemoryPreferences(), empty: true);
    // Skipped the first-run setup (UI-004) without adding a source.
    await s.completeOnboarding();
    await _open(t, s, ff: FormFactor.phone, size: const Size(390, 844));
    final add = find.byKey(const ValueKey('settings-add-first-source'));
    expect(s.sources, isEmpty);
    expect(add, findsOneWidget);
    expect(t.getTopLeft(add).dy, lessThan(t.getTopLeft(_group('library')).dy));
    await _close(t);

    final demo = await demoServices(preferences: MemoryPreferences());
    await _open(t, demo, ff: FormFactor.phone, size: const Size(390, 844));
    expect(demo.sources, isNotEmpty);
    expect(add, findsNothing);
    await _close(t);
  });

  for (final (name, ff, size, dpr) in <(String, FormFactor, Size, double)>[
    ('desktop', FormFactor.desktop, const Size(1280, 800), 1),
    ('phone', FormFactor.phone, const Size(390, 844), 2),
    ('tv', FormFactor.tv, const Size(1920, 1080), 1),
  ]) {
    testWidgets('screenshots on $name', (t) async {
      final s = await demoServices(preferences: MemoryPreferences());
      s.locale.value = const Locale('ru');
      await _open(t, s, ff: ff, size: size, dpr: dpr);
      expect(find.text(_ru.settingsGroupLibrary), findsWidgets);
      await capture(t, '01-groups-$name');
      await t.ensureVisible(_group('about'));
      await settle(t, 3);
      await t.tap(_group('about'));
      await settle(t, 10);
      await capture(t, '02-group-$name');
      await _tapSwitch(t);
      await capture(t, '03-more-$name');
      await _close(t);
    });
  }
}

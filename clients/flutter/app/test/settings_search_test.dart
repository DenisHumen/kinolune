// SPDX-License-Identifier: MPL-2.0
//
// DSN-054: the search of Settings finds every row of every group by its
// name, the settings named so stand first, and a TV says what was looked
// for. Fields with a remote: the page opens lit, OK opens the field. The
// user's own Trakt app is kept with its id alone.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_offline.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/offline/offline_downloads.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/settings_keys_screen.dart';
import 'package:kinolune/screens/settings_screen.dart';
import 'package:kinolune/screens/track_settings_screen.dart';
import 'package:kinolune/platform/system_transparency.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/subtitles/opensubtitles_section.dart';
import 'package:kinolune/twitch/live_notifications.dart';
import 'package:kinolune/widgets/settings_field.dart';
import 'package:kinolune/widgets/settings_page.dart';
import 'package:kinolune/widgets/settings_tiles.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_trakt.dart';
import 'support/test_app.dart';

final _ru = lookupAppLocalizations(const Locale('ru'));

Finder _key(String k) => find.byKey(ValueKey(k), skipOffstage: false);

Future<AppServices> _open(
  WidgetTester t, {
  FormFactor ff = FormFactor.desktop,
  Size size = const Size(1280, 800),
  bool advanced = true,
  bool rich = false,
}) async {
  setSurface(t, size);
  final offline = rich ? OfflineController(FakeOfflineBackend()) : null;
  await offline?.refresh();
  final s = await demoServices(
    preferences: MemoryPreferences(),
    advancedSettings: advanced,
    trakt: FakeTrakt(),
    profiles: rich ? FakeProfiles() : null,
    offline: offline,
  );
  if (rich) {
    await s.liveNotifications.setEnabled(true);
    await s.liveNotifications.setQuietHours(
      const LiveQuietHours().copyWith(on: true),
    );
  }
  s.locale.value = const Locale('ru');
  await t.pumpWidget(testApp(s, formFactor: ff, section: Section.settings));
  await settle(t, 10);
  return s;
}

Future<void> _close(WidgetTester t, AppServices s) async {
  s.traktSync?.dispose();
  await t.pumpWidget(const SizedBox());
  await settle(t, 3);
}

Future<void> _search(WidgetTester t, String text) async {
  await t.enterText(_key('settings-search'), text);
  await settle(t, 3);
}

/// The names of the rows drawn now: a row the search left out is not.
Set<String> _names(WidgetTester t, {Finder? inside}) {
  final names = <String>{};
  void add(Finder tiles, String Function(Widget w) name) {
    final all = inside == null
        ? tiles
        : find.descendant(of: inside, matching: tiles, skipOffstage: false);
    for (final e in all.evaluate()) {
      final box = e.renderObject;
      if (box is RenderBox && box.hasSize && box.size.height > 0) {
        names.add(name(e.widget));
      }
    }
  }

  add(
    find.byType(SettingsTile, skipOffstage: false),
    (w) => (w as SettingsTile).title,
  );
  add(
    find.byType(SettingsField, skipOffstage: false),
    (w) => (w as SettingsField).label,
  );
  return names;
}

/// Whether the focused node sits inside the widget keyed [k].
bool _lit(String k) {
  var found = false;
  FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
    found = e.widget.key == ValueKey(k);
    return !found;
  });
  return found;
}

Future<void> _push(WidgetTester t, Widget page) async {
  final nav = t.state<NavigatorState>(find.byType(Navigator).last);
  // ignore: unawaited_futures
  nav.push(MaterialPageRoute<void>(builder: (_) => page));
  await settle(t, 12);
}

void main() {
  setUpAll(loadAppFonts);

  for (final (name, ff, size) in [
    ('computer', FormFactor.desktop, const Size(1280, 6000)),
    ('phone', FormFactor.phone, const Size(390, 6000)),
    ('TV', FormFactor.tv, const Size(960, 6000)),
  ]) {
    testWidgets('every row of every group is found by its name: $name', (
      t,
    ) async {
      final s = await _open(t, ff: ff, size: size, rich: true);
      final rows = <String, String>{};
      for (final g in SettingsGroup.values) {
        if (_key('settings-group-${g.name}').evaluate().isEmpty) continue;
        await t.tap(_key('settings-group-${g.name}'));
        await settle(t, 10);
        final body = _key('settings-body-${g.name}');
        if (body.evaluate().isEmpty) continue; // a page of its own
        for (final n in _names(t, inside: body)) {
          // «Дополнительно» is the switch of the group, not a setting.
          if (n != _ru.settingsGroupMore) rows[n] = g.name;
        }
        if (find.byType(SettingsGroupScreen).evaluate().isNotEmpty) {
          t.state<NavigatorState>(find.byType(Navigator).last).pop();
          await settle(t, 8);
        }
      }
      expect(rows.length, greaterThan(30));
      final lost = <String>[];
      for (final MapEntry(key: row, value: group) in rows.entries) {
        await _search(t, row);
        if (!_names(t).contains(row)) lost.add('$group: $row');
      }
      expect(lost, isEmpty);
      await _close(t, s);
    });
  }

  testWidgets('a word finds only the rows that have it', (t) async {
    final s = await _open(t, rich: true, advanced: false);
    await _search(t, 'тихие часы');
    expect(_names(t), {_ru.settingsTwitchLiveQuietHours});
    await _search(t, _ru.settingsRemoteAllowed);
    if (s.sync.available) expect(_names(t), {_ru.settingsRemoteAllowed});
    // What stands in a menu or behind a row brings that row only.
    await _search(t, _ru.tracksDownmix);
    expect(_names(t), {_ru.settingsLanguagesSound});
    await _search(t, 'ollama');
    expect(_names(t), {_ru.settingsKeysTitle});
    await _close(t, s);
  });

  testWidgets('what is named so stands over what speaks of it', (t) async {
    final s = await _open(t, advanced: false);
    await _search(t, 'суб');
    final style = t.getTopLeft(find.text(_ru.subtitlesStyleTitle)).dy;
    final sound = t.getTopLeft(find.text(_ru.settingsLanguagesSound)).dy;
    expect(style, lessThan(sound));
    await _close(t, s);
  });

  testWidgets('TV: the search is the last row until something is looked for', (
    t,
  ) async {
    final s = await _open(t, ff: FormFactor.tv, size: const Size(960, 540));
    final field = find.byKey(const ValueKey('settings-search'));
    final groups = find.byKey(const ValueKey('settings-groups'));
    expect(t.getTopLeft(field).dy, greaterThan(t.getBottomLeft(groups).dy - 1));
    // The rows stand in the right half (docs/design/tv-mode.md 10.11).
    expect(t.getRect(groups).left, closeTo(440, 2));
    expect(t.getRect(groups).right, closeTo(920, 2));
    await t.tap(field);
    await t.enterText(field, 'звук');
    await settle(t, 8);
    // At the top now, on the screen, and the letters still go into it.
    expect(t.getTopLeft(field).dy, inInclusiveRange(0, 200));
    expect(t.widget<TextField>(field).focusNode!.hasFocus, isTrue);
    await t.enterText(field, '');
    await settle(t, 8);
    expect(t.getTopLeft(field).dy, greaterThan(t.getBottomLeft(groups).dy - 1));
    await _close(t, s);
  });

  testWidgets('TV: the words of the row in focus stand whole beside it', (
    t,
  ) async {
    final s = await _open(t, ff: FormFactor.tv, size: const Size(960, 540));
    await t.tap(find.byKey(const ValueKey('settings-group-playback')));
    await settle(t, 20);
    final about = find.text(_ru.settingsContinuousPlaybackSubtitle);
    expect(about, findsOneWidget);
    for (var i = 0; i < 6 && about.evaluate().length < 2; i++) {
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      await settle(t, 2);
    }
    // In its row on one line, and beside the rows.
    expect(about, findsNWidgets(2));
    await _close(t, s);
  });

  testWidgets('TV: the mode has its living pictures and its glass', (t) async {
    final s = await _open(t, ff: FormFactor.tv, size: const Size(960, 540));
    await t.tap(find.byKey(const ValueKey('settings-group-interface')));
    await settle(t, 20);
    final section = find.byKey(const ValueKey('settings-section-tv-mode'));
    await t.ensureVisible(section);
    await settle(t, 4);
    await capture(t, 'settings-tv-mode-tv');
    // One switch of the glass on a page, not two.
    expect(
      find.byKey(const ValueKey('settings-reduce-transparency')),
      findsNothing,
    );
    final stills = find.byKey(const ValueKey('settings-tv-living-stills'));
    await t.ensureVisible(stills);
    await settle(t, 2);
    await t.tap(stills);
    await settle(t, 2);
    expect(s.tvMode.livingStills.value, isFalse);

    final glass = find.byKey(const ValueKey('settings-tv-glass'));
    await t.ensureVisible(glass);
    await settle(t, 2);
    await t.tap(glass);
    await settle(t, 6);
    // Itself, full, quiet.
    await t.tap(find.byKey(const ValueKey('settings-tv-glass-2')));
    await settle(t, 6);
    expect(s.reduceTransparencyMode.value, ReduceTransparencyMode.on);
    expect(find.text(_ru.tvGlassQuiet), findsOneWidget);
    await _close(t, s);
  });

  testWidgets('TV: the large sign says what was looked for', (t) async {
    final s = await _open(t, ff: FormFactor.tv, size: const Size(960, 540));
    String sign() =>
        t.widget<SettingsTvSign>(find.byType(SettingsTvSign)).title;
    expect(sign(), _ru.settingsGroupLibrary);
    await _search(t, 'суб');
    expect(sign(), 'суб');
    expect(
      t.widget<SettingsTvSign>(find.byType(SettingsTvSign)).lines.single,
      contains(_ru.settingsGroupPlayback),
    );
    await _search(t, '');
    expect(sign(), _ru.settingsGroupLibrary);
    await _close(t, s);
  });

  testWidgets('computer: the last short group does not leave half a page', (
    t,
  ) async {
    final s = await _open(t, advanced: false);
    await t.tap(_key('settings-group-about'));
    await settle(t, 10);
    final last = t.getRect(_key('settings-body-about'));
    expect(last.bottom, greaterThan(800 * .8));
    // The one before it is seen above, the lens is on the chosen one.
    expect(t.getRect(_key('settings-body-twitch')).bottom, greaterThan(100));
    final lens = t.widget<Semantics>(
      find
          .ancestor(
            of: _key('settings-group-about'),
            matching: find.byType(Semantics),
          )
          .first,
    );
    expect(lens.properties.selected, isTrue);
    await _close(t, s);
  });

  for (final (name, page, first) in [
    ('keys', const SettingsKeysScreen(), 'settings-tmdb-key'),
    ('OpenSubtitles', const OnlineSubtitlesScreen(), 'opensubtitles-login'),
  ]) {
    testWidgets('TV: the page of $name opens lit, OK opens the field', (
      t,
    ) async {
      final s = await _open(t, ff: FormFactor.tv, size: const Size(960, 540));
      await _push(t, page);
      final field = find.byKey(ValueKey(first));
      final row = find.ancestor(
        of: field,
        matching: find.byType(SettingsField),
      );
      bool within(Finder f) =>
          FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<SettingsField>() ==
          t.widget(f);
      bool typing() => t
          .widget<EditableText>(
            find.descendant(of: field, matching: find.byType(EditableText)),
          )
          .focusNode
          .hasFocus;
      expect(within(row), isTrue);
      expect(typing(), isFalse, reason: 'the keyboard stays down');
      await pressKey(t, LogicalKeyboardKey.select);
      expect(typing(), isTrue);
      await t.enterText(field, 'abc');
      await pressKey(t, LogicalKeyboardKey.escape);
      expect(typing(), isFalse);
      expect(within(row), isTrue);
      expect(find.text(_ru.settingsFieldKept), findsOneWidget);
      // On to the next one, and back.
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      expect(within(row), isFalse);
      expect(typing(), isFalse);
      await pressKey(t, LogicalKeyboardKey.arrowUp);
      expect(within(row), isTrue);
      await _close(t, s);
    });
  }

  testWidgets('TV: the eye of a secret is a step to the right', (t) async {
    final s = await _open(t, ff: FormFactor.tv, size: const Size(960, 540));
    await _push(t, const SettingsKeysScreen());
    bool hidden() => t.widget<TextField>(_key('settings-tmdb-key')).obscureText;
    expect(hidden(), isTrue);
    await pressKey(t, LogicalKeyboardKey.arrowRight);
    await pressKey(t, LogicalKeyboardKey.select);
    expect(hidden(), isFalse);
    await pressKey(t, LogicalKeyboardKey.arrowLeft);
    await pressKey(t, LogicalKeyboardKey.select);
    expect(hidden(), isFalse);
    await _close(t, s);
  });

  testWidgets('TV: the white row of the languages keeps its corners', (
    t,
  ) async {
    final s = await _open(t, ff: FormFactor.tv, size: const Size(960, 540));
    await _push(t, const TrackSettingsScreen());
    // ignore: unawaited_futures
    pickLanguages(t.element(find.byType(TrackSettingsScreen)), ['rus']);
    await settle(t, 10);
    expect(_lit('tracks-language-rus'), isTrue);
    final row = t.getRect(_key('tracks-language-rus'));
    final list = t.getRect(
      find.ancestor(
        of: _key('tracks-language-rus'),
        matching: find.byType(ShaderMask),
      ),
    );
    expect(row.left, greaterThan(list.left + 2));
    expect(row.right, lessThan(list.right - 2));
    expect(row.top, greaterThan(list.top));
    await _close(t, s);
  });

  testWidgets('the own Trakt app: its id is enough', (t) async {
    final s = await _open(t);
    final trakt = s.trakt! as FakeTrakt;
    await openSettingsGroup(t, 'devices');
    final id = _key('settings-trakt-client-id');
    final secret = _key('settings-trakt-client-secret');
    await t.ensureVisible(secret);
    await settle(t, 3);

    // A secret without its id is not kept.
    await t.enterText(secret, 'hush');
    await leaveField(t);
    expect(trakt.ownClients, isEmpty);

    await t.enterText(secret, '');
    await leaveField(t);
    expect(trakt.ownClients, isEmpty);
    await t.enterText(id, ' my-app ');
    await leaveField(t);
    expect(trakt.ownClients, [('my-app', '')]);
    expect(find.text(_ru.traktOwnClientSaved), findsOneWidget);
    expect(find.text(_ru.traktOwnClientInUse), findsOneWidget);

    await t.enterText(secret, 'hush');
    await leaveField(t);
    expect(trakt.ownClients.last, ('my-app', 'hush'));

    // Both gone: the built-in app again.
    await t.enterText(secret, '');
    await leaveField(t);
    await t.enterText(id, '');
    await leaveField(t);
    expect(trakt.ownClients.last, ('', ''));
    expect(trakt.ownClient, isFalse);
    await _close(t, s);
  });
}

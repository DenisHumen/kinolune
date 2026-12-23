// SPDX-License-Identifier: MPL-2.0
//
// The compact Apple-like sidebar (DSN-035), the user's choice in Settings
// since DSN-053, on a desktop and a tablet in landscape: narrow panel, ~30 px rows (taller on a tablet), small grey
// section headers, a button that shrinks it to icons and back, remembered
// on the device. The TV menu is not touched. Goldens use the default test
// font, like test/home_golden_test.dart. Refresh deliberately:
//   flutter test --update-goldens test/sidebar_compact_test.dart

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/widgets/logo.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaGlass;

import 'support/test_app.dart';

final _sidebar = find.byKey(const ValueKey('nav-sidebar'));
final _toggle = find.byKey(const ValueKey('nav-sidebar-toggle'));

/// The glass panel of the sidebar.
Finder _panel() =>
    find.descendant(of: _sidebar, matching: find.byType(PaGlass)).first;

/// A text in the sidebar panel (not in the page next to it).
Finder _inSidebar(String text) =>
    find.descendant(of: _panel(), matching: find.text(text));

/// The row (its rounded fill) of a sidebar item.
Finder _row(String text) => find
    .ancestor(of: _inSidebar(text), matching: find.byType(AnimatedContainer))
    .first;

/// A collapsed row's hover tooltip: the widget, as it stays out of the
/// semantics tree (the row already says its name).
Finder _tooltip(String message) =>
    find.byWidgetPredicate((w) => w is Tooltip && w.message == message);

/// Demo services with «Боковая панель» on.
Future<AppServices> _withSidebar([MemoryPreferences? prefs]) async {
  final p = prefs ?? MemoryPreferences();
  await p.write(Preferences.navSidebar, 'true');
  return demoServices(preferences: p);
}

void main() {
  final targets = <(String, FormFactor, Size, double)>[
    ('desktop', FormFactor.desktop, const Size(1280, 800), 34),
    ('tablet', FormFactor.phone, const Size(1180, 820), 44),
  ];

  for (final (name, ff, size, maxRow) in targets) {
    testWidgets('$name: compact rows, headers, narrow panel', (t) async {
      setSurface(t, size);
      await t.pumpWidget(testApp(await _withSidebar(), formFactor: ff));
      await settle(t);

      final width = t.getSize(_panel()).width;
      expect(width, inInclusiveRange(196, 224));
      expect(_inSidebar('Library'), findsOneWidget);
      for (final label in ['Home', 'Movies', 'TV Shows', 'Search']) {
        final row = t.getSize(_row(label));
        expect(row.height, lessThan(maxRow), reason: label);
      }
      // The wordmark keeps its own size: nothing beside it shares the row
      // with the toggle (review of #758).
      final logo = find.descendant(
        of: _panel(),
        matching: find.byType(KinoluneLogo),
      );
      final box = find.ancestor(of: logo, matching: find.byType(FittedBox));
      expect(t.getSize(box.first).width, t.getSize(logo).width);
      // The rows sit tight: Movies right under the Library header.
      final gap =
          t.getTopLeft(_row('TV Shows')).dy - t.getTopLeft(_row('Movies')).dy;
      expect(gap, lessThanOrEqualTo(maxRow));

      await expectLater(
        find.byKey(screenshotKey),
        matchesGoldenFile('goldens/sidebar_compact_$name.png'),
      );
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }

  testWidgets('the toggle shrinks the sidebar to icons and back', (t) async {
    setSurface(t, const Size(1180, 820));
    final prefs = MemoryPreferences();
    final services = await _withSidebar(prefs);
    await t.pumpWidget(testApp(services, formFactor: FormFactor.phone));
    await settle(t);
    expect(_inSidebar('Movies'), findsOneWidget);

    await t.tap(_toggle);
    await settle(t, 6);
    expect(t.getSize(_panel()).width, lessThan(70));
    expect(_inSidebar('Movies'), findsNothing);
    expect(_inSidebar('Library'), findsNothing);
    expect(
      find.descendant(of: _panel(), matching: _tooltip('Movies')),
      findsOneWidget,
    );
    expect(await prefs.read(Preferences.sidebarCollapsed), 'true');
    await expectLater(
      find.byKey(screenshotKey),
      matchesGoldenFile('goldens/sidebar_compact_collapsed.png'),
    );

    // An icon still opens its section.
    await t.tap(find.descendant(of: _panel(), matching: _tooltip('Movies')));
    await settle(t, 6);
    expect(find.byKey(const ValueKey('nav-sidebar')), findsOneWidget);

    await t.tap(_toggle);
    await settle(t, 6);
    expect(t.getSize(_panel()).width, greaterThan(190));
    expect(_inSidebar('Movies'), findsOneWidget);
    expect(await prefs.read(Preferences.sidebarCollapsed), isNull);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('the shrunk sidebar is remembered', (t) async {
    setSurface(t, const Size(1180, 820));
    final prefs = MemoryPreferences();
    await prefs.write(Preferences.sidebarCollapsed, 'true');
    final services = await _withSidebar(prefs);
    await t.pumpWidget(testApp(services, formFactor: FormFactor.phone));
    await settle(t);
    expect(t.getSize(_panel()).width, lessThan(70));
    expect(_inSidebar('Movies'), findsNothing);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('icon rows say their name once to screen readers', (t) async {
    final semantics = t.ensureSemantics();
    setSurface(t, const Size(1180, 820));
    final prefs = MemoryPreferences();
    await prefs.write(Preferences.sidebarCollapsed, 'true');
    await t.pumpWidget(
      testApp(await _withSidebar(prefs), formFactor: FormFactor.phone),
    );
    await settle(t);
    final doubled = <String>[];
    var named = 0;
    void walk(SemanticsNode n) {
      final d = n.getSemanticsData();
      if (d.label.trim().isNotEmpty) named++;
      if (d.tooltip.isNotEmpty && d.label.contains(d.tooltip)) {
        doubled.add('${d.label} / ${d.tooltip}');
      }
      n.visitChildren((c) {
        walk(c);
        return true;
      });
    }

    walk(t.getSemantics(_panel()));
    expect(named, greaterThan(3));
    expect(doubled, isEmpty, reason: doubled.join('\n'));
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
    semantics.dispose();
  });

  testWidgets('the choice in Settings swaps the bar and the sidebar', (
    t,
  ) async {
    setSurface(t, const Size(1280, 800));
    final prefs = MemoryPreferences();
    final services = await demoServices(preferences: prefs);
    await t.pumpWidget(testApp(services));
    await settle(t);
    expect(find.byKey(const ValueKey('nav-desktop-bar')), findsOneWidget);
    expect(_sidebar, findsNothing);
    await services.setNavSidebar(true);
    await settle(t);
    expect(_sidebar, findsOneWidget);
    expect(find.byKey(const ValueKey('nav-desktop-bar')), findsNothing);
    expect(await prefs.read(Preferences.navSidebar), 'true');
    await services.setNavSidebar(false);
    await settle(t);
    expect(_sidebar, findsNothing);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('TV keeps its top menu, no sidebar toggle', (t) async {
    setSurface(t, const Size(960, 540));
    final prefs = MemoryPreferences();
    await prefs.write(Preferences.sidebarCollapsed, 'true');
    await t.pumpWidget(
      testApp(
        await demoServices(preferences: prefs),
        formFactor: FormFactor.tv,
      ),
    );
    await settle(t);
    expect(find.byKey(const ValueKey('nav-top-menu')), findsOneWidget);
    expect(_sidebar, findsNothing);
    expect(_toggle, findsNothing);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });
}

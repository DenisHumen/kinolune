// SPDX-License-Identifier: MPL-2.0
//
// BUG-449: what the walk through profiles and devices of an iPhone found.

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/app_localizations.dart';
import 'package:kinolune/profiles/profiles_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/settings_tiles.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  Future<void> open(WidgetTester t, Widget page) async {
    t.view
      ..physicalSize = const Size(393, 852)
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final services = await demoServices();
    await t.pumpWidget(testApp(services, section: Section.settings));
    await settle(t);
    Navigator.of(t.element(find.byType(Scaffold).first))
        .push(MaterialPageRoute<void>(builder: (_) => page));
    await settle(t, 6);
  }

  testWidgets('an age limit says what it hides only when there is one', (
    t,
  ) async {
    await open(t, const ProfileEditorScreen());
    await t.ensureVisible(find.byKey(const ValueKey('profile-max-age')));
    await settle(t);
    expect(find.text(en.profilesRatingLimitSubtitle), findsNothing);
    await t.tap(find.byKey(const ValueKey('profile-max-age-3')));
    await settle(t);
    expect(find.text(en.profilesRatingLimitSubtitle), findsOneWidget);
  });

  testWidgets('the ages are read in their order', (t) async {
    final handle = t.ensureSemantics();
    await open(t, const ProfileEditorScreen());
    await t.ensureVisible(find.byKey(const ValueKey('profile-max-age')));
    await settle(t);
    final read = <String>[];
    void walk(SemanticsNode node) {
      final label = node.label;
      if (label == en.profilesRatingNone || label.startsWith('Up to')) {
        read.add(label);
      }
      node
          .debugListChildrenInOrder(DebugSemanticsDumpOrder.traversalOrder)
          .forEach(walk);
    }

    walk(t.getSemantics(find.byType(Scaffold).last));
    expect(read, [
      en.profilesRatingNone,
      for (final a in [0, 6, 12, 16, 18]) en.profilesRatingUpTo(a),
    ]);
    handle.dispose();
  });

  testWidgets('a link row shows that it leaves the app', (t) async {
    await open(
      t,
      const Scaffold(
        body: SettingsLinkTile(
          icon: Icons.public,
          title: 'Page',
          url: 'https://example.org',
        ),
      ),
    );
    expect(find.byIcon(Icons.open_in_new_rounded), findsOneWidget);
    expect(find.byIcon(Icons.copy_rounded), findsNothing);
  });
}

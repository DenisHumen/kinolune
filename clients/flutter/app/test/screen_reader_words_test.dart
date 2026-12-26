// SPDX-License-Identifier: MPL-2.0
//
// BUG-402: a button says its name once, the chosen view of Films says that it
// is chosen, «Кто смотрит?» has one button for a person, and «О программе»
// claims only what is true in every build.

import 'dart:io';

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

/// Every node a screen reader can press.
List<SemanticsData> _pressable(WidgetTester t) {
  final out = <SemanticsData>[];
  void walk(SemanticsNode n) {
    final d = n.getSemanticsData();
    if (d.hasAction(SemanticsAction.tap)) out.add(d);
    n.visitChildren((c) {
      walk(c);
      return true;
    });
  }

  walk(
    t.binding.rootPipelineOwner.semanticsOwner?.rootSemanticsNode ??
        t.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!,
  );
  return out;
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('Films: the view buttons', (t) async {
    final handle = t.ensureSemantics();
    setSurface(t, const Size(1280, 800));
    final s = await demoServices();
    await t.pumpWidget(testApp(s, section: Section.movies));
    await settle(t, 10);
    final l = lookupAppLocalizations(const Locale('en'));

    void views({required bool list}) {
      for (final (key, label, selected) in [
        ('layout-grid', l.libraryViewGrid, !list),
        ('layout-list', l.libraryViewList, list),
        ('library-open-search', l.navSearch, null),
      ]) {
        final button = find.byKey(ValueKey(key));
        if (button.evaluate().isEmpty) {
          expect(key, 'library-open-search');
          continue;
        }
        expect(
          t.getSemantics(
            find.descendant(of: button, matching: find.byType(Icon)),
          ),
          isSemantics(
            label: label,
            tooltip: '',
            isButton: true,
            hasSelectedState: selected != null,
            isSelected: selected ?? false,
          ),
          reason: key,
        );
      }
    }

    views(list: false);
    await t.tap(find.byKey(const ValueKey('layout-list')));
    await settle(t, 6);
    views(list: true);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
    handle.dispose();
  });

  testWidgets('«Who is watching?»: every button has a name', (t) async {
    final handle = t.ensureSemantics();
    setSurface(t, const Size(1280, 800));
    final s = await demoServices(profiles: FakeProfiles.demo());
    await t.pumpWidget(testApp(s));
    await settle(t, 6);
    expect(find.byKey(const ValueKey('profile-picker-start')), findsOneWidget);
    final nodes = _pressable(t);
    expect(nodes.length, greaterThanOrEqualTo(3));
    expect([
      for (final n in nodes)
        if (n.label.isEmpty && n.tooltip.isEmpty) n,
    ], isEmpty);
    // The name under the picture still answers a finger or a mouse.
    await t.tap(find.text('Sam'));
    await settle(t, 6);
    expect(s.profileControl.active!.name, 'Sam');
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
    handle.dispose();
  });

  test('«About» does not promise a program without accounts or a cloud', () {
    for (final (lang, never, needed) in [
      ('ru', ['без аккаунтов', 'облака', 'слежки'], 'аккаунт для этого не'),
      ('en', ['no accounts', 'no cloud', 'no tracking'], 'no account is need'),
      ('uk', ['без облікових', 'хмари', 'стеження'], 'запис для цього не'),
    ]) {
      final text = lookupAppLocalizations(Locale(lang))
          .aboutDescription('Kinolune');
      for (final claim in never) {
        expect(text.toLowerCase(), isNot(contains(claim)), reason: lang);
      }
      expect(text, contains(needed), reason: lang);
    }
  });

  test('neither does the text for the Linux software centres', () {
    final text = File('../../../packaging/app/linux/app.kinolune.metainfo.xml')
        .readAsStringSync();
    for (final (no, yes) in [
      ('Everything runs', 'Your library and playback run on your device'),
      ('Всё работает', 'Медиатека и просмотр работают на вашем устройстве'),
      ('Усе працює', 'Медіатека та перегляд працюють на вашому пристрої'),
    ]) {
      expect(text, isNot(contains(no)));
      expect(text, contains(yes));
    }
  });
}

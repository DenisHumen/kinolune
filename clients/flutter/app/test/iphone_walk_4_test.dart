// SPDX-License-Identifier: MPL-2.0
//
// BUG-449: what the walk through profiles and devices of an iPhone found.

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/build_info.dart';
import 'package:kinolune/diagnostics/health_screen.dart';
import 'package:kinolune/diagnostics/status_screen.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/app_localizations.dart';
import 'package:kinolune/library/library_queries.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/profiles/profiles_screen.dart';
import 'package:kinolune/screens/onboarding_screen.dart';
import 'package:kinolune/screens/sources_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/shell/phone_tab_bar.dart';
import 'package:kinolune/sources/discovery.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:kinolune/widgets/settings_tiles.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  Future<void> open(
    WidgetTester t,
    Widget page, {
    FormFactor form = FormFactor.desktop,
  }) async {
    t.view
      ..physicalSize = const Size(393, 852)
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final services = await demoServices(
      discovery: const StaticSourceDiscovery([]),
    );
    await t.pumpWidget(
      testApp(services, section: Section.settings, formFactor: form),
    );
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

  test('a store build does not call itself an alpha', () {
    expect(storeVersionText('0.1.0-alpha.32+50'), '0.1.0 (50)');
    expect(storeVersionText('0.1.0-alpha.32'), '0.1.0');
    expect(storeVersionText('1.0.0'), '1.0.0');
    const store = BuildInfo(appVersion: '1.2.0-beta.1+7', flavor: 'store');
    expect(store.shownVersion, '1.2.0 (7)');
    const full = BuildInfo(appVersion: '1.2.0-beta.1+7', flavor: 'full');
    expect(full.shownVersion, '1.2.0-beta.1+7');
  });

  testWidgets('«Состояние» of a store build shows no pre-release either', (
    t,
  ) async {
    final services = await demoServices();
    final row = statusVersionRows(en, services, const {}).first;
    expect(
      row.$3,
      '${services.buildInfo.shownVersion} (${services.buildInfo.flavor})',
    );
    if (services.buildInfo.flavor == 'store') {
      expect(row.$3, isNot(contains('alpha')));
    }
  });

  testWidgets('an empty page keeps its words above the bars of a phone', (
    t,
  ) async {
    await open(
      t,
      const MediaQuery(
        data: MediaQueryData(
          size: Size(393, 852),
          padding: EdgeInsets.only(bottom: 170),
        ),
        child: Scaffold(
          body: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(child: SizedBox(height: 320)),
              EmptySliver(
                child: EmptyState(
                  icon: Icons.search_off,
                  art: EmptyArt.search,
                  title: 'Nothing matches',
                ),
              ),
            ],
          ),
        ),
      ),
    );
    expect(
      t.getRect(find.text('Nothing matches')).bottom,
      lessThanOrEqualTo(852 - 170),
    );
  });

  // The same answers as `sort_keys` of pa-catalog.
  test('titles go in the order of the core', () {
    expect(titleSortKey('The Matrix'), 'matrix');
    expect(titleSortKey('A'), 'a');
    expect(titleSortKey('The'), 'the');
    expect(titleSortKey('«Ёлки»'), 'елки»');
    int order(String a, String b) => titleSortKey(a).compareTo(titleSortKey(b));
    expect(order('Part 2', 'Part 10'), isNegative);
    expect(order('Ёлки', 'Жара'), isNegative);
    expect(indexLetter('ёлки'), 'Е');
    expect(indexLetter('12 стульев'), '#');
    expect(indexLetter('the office'), 'O');
    LibraryItem film(String title) => LibraryItem(
      id: title,
      kind: ItemKind.movie,
      title: title,
      filePath: '/$title.mkv',
    );
    final sorted = applyQuery(const LibraryQuery(ItemKind.movie), [
      for (final t in ['The Stranger', 'Metropolis', 'The General', 'D.O.A.'])
        film(t),
    ], const {});
    expect(
      [for (final i in sorted) i.title],
      ['D.O.A.', 'The General', 'Metropolis', 'The Stranger'],
    );
    expect(
      [for (final e in alphabetOf(sorted)) e.letter],
      ['D', 'G', 'M', 'S'],
    );
  });

  test('one phone of its own is in order', () {
    HealthItem of(FolderSyncMode mode) => syncHealth(
      en,
      available: true,
      paired: false,
      folder: FolderSyncState(
        mode: mode,
        sourceId: '1',
        error: FolderSyncError.unpaired,
      ),
      now: DateTime(2026, 12, 31),
    );
    expect(of(FolderSyncMode.auto).level, HealthLevel.off);
    // The folder was chosen by hand: somebody waits for the sync.
    expect(of(FolderSyncMode.manual).level, HealthLevel.warning);
  });

  testWidgets('Twitch is off: one switch; on: the rest', (t) async {
    t.view
      ..physicalSize = const Size(393, 852)
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final services = await demoServices();
    services.setShowTwitch(false);
    await services.twitch.signOut();
    await t.pumpWidget(testApp(services, section: Section.settings));
    await settle(t);
    final row = find.byKey(const ValueKey('settings-group-twitch'));
    await t.scrollUntilVisible(
      row,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await t.tap(row);
    await settle(t, 6);
    final more = find.byKey(
      const ValueKey('settings-twitch-live-notifications'),
      skipOffstage: false,
    );
    expect(find.byKey(const ValueKey('settings-show-twitch')), findsOneWidget);
    expect(more, findsNothing);
    services.setShowTwitch(true);
    await settle(t, 6);
    expect(more, findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('many tabs on a small phone: whole words of one size', (t) async {
    setSurface(t, const Size(375, 667));
    final services = await demoServices();
    await services.setLocale(const Locale('ru'));
    services.setShowTwitch(true);
    await t.pumpWidget(testApp(services, formFactor: FormFactor.phone));
    await settle(t);
    // Drawn as it is: neither cut nor made smaller than its neighbours
    // (BUG-456).
    final sizes = <double>{};
    final tabs = t.widget<PhoneTabBar>(find.byType(PhoneTabBar)).tabs;
    expect(tabs.length, greaterThanOrEqualTo(4));
    for (var i = 0; i < tabs.length; i++) {
      final word = find.descendant(
        of: find.byKey(ValueKey('nav-tab-$i')),
        matching: find.byWidgetPredicate(
          (w) => w is Text && w.style?.fontWeight == FontWeight.w600,
        ),
      );
      sizes.add(t.widget<Text>(word).style!.fontSize!);
      final box = t.renderObject<RenderBox>(word);
      expect(t.getRect(word).width, closeTo(box.size.width, .01));
    }
    expect(sizes, hasLength(1));
    expect(sizes.single, lessThan(11), reason: 'the tabs are narrow here');
    expect(t.takeException(), isNull);
  });

  testWidgets('«Find on the network» is a page, not a step of the setup', (
    t,
  ) async {
    await open(t, const SourcesScreen(), form: FormFactor.phone);
    final find0 = find.text(en.onboardingFindAgain);
    await t.ensureVisible(find0);
    await t.tap(find0);
    await settle(t, 8);
    expect(find.byKey(const ValueKey('onboarding-step')), findsNothing);
    expect(find.byKey(const ValueKey('onboarding-skip')), findsNothing);
    expect(find.byKey(const ValueKey('onboarding-back')), findsNothing);
    // It answers with the network, what is there already comes after the
    // other ways to add (BUG-480).
    expect(find.byKey(const ValueKey('onboarding-searching')), findsOneWidget);
    expect(
      t.getTopLeft(find.text(en.onboardingSourceAdded)).dy,
      greaterThan(t.getTopLeft(find.text(en.onboardingFindAddress)).dy),
    );
    await t.tap(find.text(en.commonDone));
    await settle(t, 8);
    expect(find.byType(SourcesScreen), findsOneWidget);
    expect(find.byType(OnboardingScreen), findsNothing);
  });
}

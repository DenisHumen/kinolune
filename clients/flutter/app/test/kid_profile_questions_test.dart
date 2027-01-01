// SPDX-License-Identifier: MPL-2.0
//
// BUG-297: a kid profile is not asked what is the parent's to decide: what
// an unsure file is, and whether a personal library is made or changed. The
// profile editor shows what is wrong when «Save» is far below the name.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/errors/error_view.dart';
import 'package:kinolune/errors/friendly_errors.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_personal_media.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/fakes/fake_review_inbox.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/screens/home_screen.dart' show HomeScreen;
import 'package:kinolune/screens/sources_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/form_window.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

final en = lookupAppLocalizations(const Locale('en'));

Finder _key(String k) => find.byKey(ValueKey(k));

Future<void> _tapPin(WidgetTester t, String pin) async {
  for (final d in pin.split('')) {
    await t.tap(_key('pin-key-$d').last);
    await t.pump();
  }
  await t.tap(_key('pin-key-ok').last);
  await settle(t, 6);
}

Future<AppServices> _services({
  required bool kid,
  FakeLibrary? library,
  ReviewInbox? inbox,
  PersonalMedia? personal,
}) => demoServices(
  library: library,
  reviewInbox: inbox,
  personal: personal,
  preferences: MemoryPreferences()
    ..values[Preferences.profilesPickerOnStart] = 'false',
  profiles: FakeProfiles.demo(kidActive: kid),
);

String? _shortError(WidgetTester t) => t
    .widget<KField>(
      find.ancestor(
        of: _key('personal-new-password'),
        matching: find.byType(KField),
      ),
    )
    .error;

void main() {
  setUpAll(loadAppFonts);

  for (final kid in [true, false]) {
    testWidgets(
      'unsure matches are ${kid ? 'not asked about in a kid '
                'profile' : 'asked about in an adult profile'}',
      (t) async {
        setSurface(t, const Size(1280, 900));
        final lib = FakeLibrary.demo(scanStepDelay: Duration.zero);
        final movie = (await lib.movies().first).first;
        final s = await _services(
          kid: kid,
          library: lib,
          inbox: FakeReviewInbox(
            entries: [
              ReviewEntry(
                workId: 1,
                itemId: movie.id,
                kind: 'movie',
                state: ReviewState.check,
                title: movie.title,
              ),
            ],
          ),
        );
        await t.pumpWidget(testApp(s));
        await settle(t);
        final found = kid ? findsNothing : findsOneWidget;
        await lookOnHomeFor(t, _key('home-review-banner'));
        expect(_key('home-review-banner'), found);
        t.state<AppShellState>(find.byType(AppShell)).select(Section.movies);
        await settle(t, 6);
        expect(_key('badge-review-${movie.id}'), found);
      },
    );
  }

  for (final kid in [true, false]) {
    testWidgets('the sources are ${kid ? 'out of reach' : 'at hand'} in '
        '${kid ? 'a kid' : 'an adult'} profile (BUG-337)', (t) async {
      final found = kid ? findsNothing : findsOneWidget;
      setSurface(t, const Size(1280, 900));
      await t.pumpWidget(testApp(await _services(kid: kid)));
      await settle(t);
      // The last row of Home.
      for (var i = 0; i < 8; i++) {
        await t.drag(find.byType(HomeScreen), const Offset(0, -700));
        await settle(t, 2);
      }
      expect(_key('home-sources'), found);

      final empty = await _services(kid: kid, library: FakeLibrary());
      await empty.completeOnboarding();
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(testApp(empty));
      await settle(t);
      expect(_key('home-add-source'), found);
      expect(_key('home-find-sources'), found);
      t.state<AppShellState>(find.byType(AppShell)).select(Section.shows);
      await settle(t, 6);
      expect(_key('library-find-sources'), found);
      expect(
        find.text(en.profilesKidEmptyHint),
        kid ? findsOneWidget : findsNothing,
      );
    });
  }

  testWidgets('a source is fixed from a kid profile with the parent PIN '
      '(BUG-337)', (t) async {
    setSurface(t, const Size(1280, 800));
    await t.pumpWidget(testApp(await _services(kid: true)));
    await settle(t);
    final context = t.element(find.byType(HomeScreen));
    unawaited(runErrorFix(context, ErrorFix.openSources));
    await settle(t, 6);
    expect(find.byType(SourcesScreen), findsNothing);
    expect(find.text(en.sourcesParentPin), findsOneWidget);
    await _tapPin(t, '1234');
    expect(find.byType(SourcesScreen), findsOneWidget);
  });

  testWidgets('a kid makes a personal library only with the parent PIN', (
    t,
  ) async {
    setSurface(t, const Size(1280, 800));
    final s = await _services(kid: true, personal: FakePersonalMedia.demo());
    await t.pumpWidget(testApp(s, section: Section.personal));
    await settle(t);
    await t.tap(_key('personal-create'));
    await settle(t, 4);
    expect(_key('pin-dialog'), findsOneWidget);
    expect(find.text(en.personalParentPin), findsOneWidget);
    await _tapPin(t, '0000');
    expect(_key('pin-error'), findsOneWidget);
    expect(_key('personal-name'), findsNothing);
    await _tapPin(t, '1234');
    expect(_key('personal-name'), findsOneWidget);
    // The PIN was for this one action: Settings stay closed.
    expect(s.profileControl.settingsLocked, isTrue);
  });

  testWidgets('the new library says what is missing (BUG-306)', (t) async {
    setSurface(t, const Size(1280, 800));
    final s = await _services(kid: false, personal: FakePersonalMedia.demo());
    await t.pumpWidget(testApp(s, section: Section.personal));
    await settle(t);
    await t.tap(_key('personal-create'));
    await settle(t, 4);
    await t.tap(_key('personal-lock-ok'));
    await settle(t, 4);
    expect(find.text(en.personalNameRequired), findsOneWidget);
    await t.enterText(_key('personal-name'), 'Trips');
    await settle(t, 4);
    expect(find.text(en.personalNameRequired), findsNothing);

    // Another lock does not start with an error.
    await t.tap(find.text(en.personalLockPassword));
    await settle(t, 4);
    expect(_shortError(t), isNull);
    await t.tap(_key('personal-lock-ok'));
    await settle(t, 4);
    expect(_shortError(t), en.personalPasswordShort);
  });

  testWidgets('an adult makes a personal library without a PIN', (t) async {
    setSurface(t, const Size(1280, 800));
    final s = await _services(kid: false, personal: FakePersonalMedia.demo());
    await t.pumpWidget(testApp(s, section: Section.personal));
    await settle(t);
    await t.tap(_key('personal-create'));
    await settle(t, 4);
    expect(_key('pin-dialog'), findsNothing);
    expect(_key('personal-name'), findsOneWidget);
  });

  testWidgets('saving a profile without a name shows the error', (t) async {
    setSurface(t, const Size(1280, 600));
    final s = await _services(kid: false);
    await t.pumpWidget(testApp(s, section: Section.settings));
    await settle(t);
    await openSettingsGroup(t, 'profile');
    await t.tap(_key('settings-profiles-manage'));
    await settle(t, 6);
    await _tapPin(t, '1234');
    await t.tap(_key('profiles-add-kid'));
    await settle(t, 6);
    await t.ensureVisible(_key('profile-save'));
    await settle(t, 2);
    expect(_key('profile-name').hitTestable(), findsNothing);
    await t.tap(_key('profile-save'));
    await settle(t, 4);
    expect(_key('profile-name').hitTestable(), findsOneWidget);
    // Its middle is under the handle of the cursor of the empty name.
    final error = find.text(en.profilesNameRequired);
    expect(error.hitTestable(at: Alignment.centerLeft), findsOneWidget);
  });
}

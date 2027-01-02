// SPDX-License-Identifier: MPL-2.0
//
// The first pages in glass and light (DSN-054): what they do, not how they
// look (test/start_screenshots_test.dart draws them). The moon is one object
// that travels between the steps, nothing holds the first choice up, there
// is one white action, and what is closed is still reachable.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_entry.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/flavor.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/plus/plus_store.dart';
import 'package:kinolune/profiles/profile_avatar.dart';
import 'package:kinolune/profiles/profiles_screen.dart';
import 'package:kinolune/screens/onboarding_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/image_cache_control.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/sources/discovery.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:kinolune/widgets/kinolune_plus.dart';
import 'package:kinolune/widgets/moon.dart';
import 'package:kinolune/widgets/settings_tiles.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';
import 'package:pa_player/testing.dart';
import 'package:pa_purchases/pa_purchases.dart';

import 'support/test_app.dart';

final _en = lookupAppLocalizations(const Locale('en'));

Finder _key(String k) => find.byKey(ValueKey(k));

const _box = DiscoveredSource(
  type: SourceType.dlna,
  name: 'Living-room TV box',
  host: '192.168.1.40',
  port: 8200,
  url: 'http://192.168.1.40:8200/rootDesc.xml',
  stableName: 'uuid:4d696e69-444c-164e-9d41-b827eb000001',
);
const _pc = DiscoveredSource(
  type: SourceType.dlna,
  name: 'Study PC',
  host: '192.168.1.31',
  port: 8200,
  url: 'http://192.168.1.31:8200/rootDesc.xml',
  stableName: 'uuid:4d696e69-444c-164e-9d41-b827eb000002',
);

Future<AppServices> _fresh({
  List<DiscoveredSource> found = const [_box, _pc],
  bool done = false,
  SourceDiscovery? discovery,
}) async {
  final library = FakeLibrary(scanStepDelay: Duration.zero);
  final prefs = MemoryPreferences();
  if (done) prefs.values[Preferences.onboardingDone] = 'true';
  final s = AppServices(
    library: library,
    secureStore: MemorySecureStore(),
    preferences: prefs,
    playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    sourceManager: FakeSourceManager(library),
    discovery: discovery ?? StaticSourceDiscovery(found),
    sync: FakeDeviceSync.demo(),
    clock: () => demoNow,
    imageCache: demoImageCache(),
  );
  await s.init();
  return s;
}

/// Servers that answer when the test says so.
class _LateDiscovery implements SourceDiscovery {
  _LateDiscovery(this.found);

  final Stream<List<DiscoveredSource>> found;

  @override
  bool get supported => true;

  @override
  Stream<List<DiscoveredSource>> watch() => found;

  @override
  Stream<List<DiscoveredServer>> watchServers() => const Stream.empty();
}

Future<void> _open(
  WidgetTester t,
  AppServices s, {
  FormFactor ff = FormFactor.desktop,
  Size size = const Size(1280, 800),
}) async {
  setSurface(t, size);
  await t.pumpWidget(testApp(s, formFactor: ff));
  await settle(t);
}

/// The white buttons of the page.
int _white(WidgetTester t) => t
    .widgetList<KButton>(find.byType(KButton))
    .where((b) => b.primary || b.lens)
    .length;

void main() {
  setUpAll(loadAppFonts);

  testWidgets('the first choice is there in the first frame', (t) async {
    final s = await _fresh();
    setSurface(t, const Size(390, 844));
    await t.pumpWidget(testApp(s, formFactor: FormFactor.phone));
    // The services are loaded: no time passes, nothing fades in.
    await t.pump();
    final start = _key('onboarding-next');
    expect(start.hitTestable(), findsOneWidget);
    for (final f in t.widgetList<FadeTransition>(
      find.ancestor(of: start, matching: find.byType(FadeTransition)),
    )) {
      expect(f.opacity.value, 1);
    }
    await t.tap(start);
    await t.pump();
    expect(find.text(_en.onboardingFindTitle), findsOneWidget);
    await settle(t);
  });

  // 150 % on a TV: a long list beside the question must not push it under
  // the buttons, a remote cannot scroll back to it.
  testWidgets('large text on a TV: the question is whole, the way out stays '
      'at the edge', (t) async {
    t.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    final s = await _fresh();
    await s.setLocale(const Locale('ru'));
    await _open(t, s, ff: FormFactor.tv, size: const Size(960, 540));
    await t.tap(_key('onboarding-next'));
    await settle(t);
    final title = t.getRect(
      find.text(lookupAppLocalizations(const Locale('ru')).onboardingFindTitle),
    );
    expect(
      title.bottom,
      lessThanOrEqualTo(t.getRect(_key('onboarding-back')).top),
    );
    expect(
      t.getRect(_key('onboarding-skip')).right,
      closeTo(t.getRect(_key('onboarding-next')).right, 1),
    );
  });

  // iPhone SE in Russian: «Открыть главную» and «Назад» stood one over the
  // other (BUG-456).
  testWidgets('a small phone: the two ways of the last step stand in a line', (
    t,
  ) async {
    final s = await _fresh();
    await s.setLocale(const Locale('ru'));
    await _open(t, s, ff: FormFactor.phone, size: const Size(375, 667));
    for (var i = 0; i < 2; i++) {
      await t.tap(_key('onboarding-next'));
      await settle(t);
      final back = t.getRect(_key('onboarding-back'));
      final on = t.getRect(_key('onboarding-next'));
      expect(back.center.dy, closeTo(on.center.dy, 1), reason: 'step $i');
      expect(back.right, lessThan(on.left));
      expect(back.shortestSide, greaterThanOrEqualTo(44));
    }
  });

  // A page that invites has its one action, in the middle; the row of the
  // account in Settings stays a row.
  testWidgets('the locked achievements offer Kinolune+ with one button', (
    t,
  ) async {
    debugKinolunePlusLaunched = true;
    // Store builds sell through the store, full ones on the site.
    debugPlusBillingFactory = FakePurchaseBackend.new;
    addTearDown(() {
      debugKinolunePlusLaunched = null;
      debugPlusBillingFactory = null;
    });
    await _open(
      t,
      await _fresh(done: true),
      ff: FormFactor.phone,
      size: const Size(390, 844),
    );
    final buy = _key(
      AppFlavor.isFull ? 'kinolune-plus-get' : 'kinolune-plus-open',
    );
    for (final invite in [true, false]) {
      t
          .state<NavigatorState>(find.byType(Navigator).first)
          .push(
            MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                body: SafeArea(
                  child: KinolunePlusAccountSlot(
                    checkoutLink: () async => null,
                    invite: invite,
                  ),
                ),
              ),
            ),
          );
      await settle(t);
      if (invite) {
        expect(t.widget<KButton>(buy).lens, isTrue);
        expect(_white(t), 1);
        expect(t.getCenter(buy).dx, closeTo(195, 1));
      } else {
        // DSN-076: a row in the card of the account, no white button.
        expect(
          find.ancestor(of: buy, matching: find.byType(AccountCard)),
          findsOneWidget,
        );
        expect(_white(t), 0);
      }
    }
  });

  testWidgets('one moon travels through the steps', (t) async {
    await _open(t, await _fresh());
    final moon = find.byType(PaCrescent);
    final state = t.state(moon);
    await t.tap(_key('onboarding-next'));
    await settle(t);
    expect(t.state(moon), same(state));
    await t.tap(_key('onboarding-next'));
    await settle(t);
    expect(t.state(moon), same(state));
    expect(find.byType(MoonFlight), findsOneWidget);
  });

  testWidgets('one white action: «Add» until something is added, then «Next»', (
    t,
  ) async {
    await _open(t, await _fresh());
    expect(_white(t), 1);
    await t.tap(_key('onboarding-next'));
    await settle(t);
    bool white(String key) => t.widget<KButton>(_key(key)).primary;
    expect(white('onboarding-add-dlna-192.168.1.40'), isTrue);
    expect(white('onboarding-add-dlna-192.168.1.31'), isFalse);
    expect(white('onboarding-next'), isFalse);
    await t.tap(_key('onboarding-add-dlna-192.168.1.40'));
    await settle(t, 20);
    expect(_white(t), 1);
    expect(white('onboarding-next'), isTrue);
    await t.tap(_key('onboarding-next'));
    await settle(t);
    expect(_white(t), 1);
    // What was found comes out from behind the moon.
    expect(
      find.byWidgetPredicate((w) => '${w.key}'.contains('onboarding-film-')),
      findsNWidgets(5),
    );
  });

  bool focused(String key) => find
      .ancestor(
        of: find.byElementPredicate(
          (e) => e == FocusManager.instance.primaryFocus?.context,
        ),
        matching: _key(key),
      )
      .evaluate()
      .isNotEmpty;

  // The most common hard case of a new person: no server answers.
  testWidgets('nothing found: a folder is the one white action, the remote '
      'starts there and goes on when it is added', (t) async {
    for (final ff in [FormFactor.phone, FormFactor.desktop, FormFactor.tv]) {
      await t.pumpWidget(const SizedBox());
      await _open(
        t,
        await _fresh(found: const []),
        ff: ff,
        size: switch (ff) {
          FormFactor.phone => const Size(390, 844),
          FormFactor.tv => const Size(960, 540),
          _ => const Size(1280, 800),
        },
      );
      await t.tap(_key('onboarding-next'));
      await settle(t);
      expect(_white(t), 1, reason: '$ff');
      expect(t.widget<KButton>(_key('onboarding-local')).lens, isTrue);
      expect(_key('onboarding-address'), findsOneWidget);
      if (ff == FormFactor.phone) continue;
      expect(focused('onboarding-local'), isTrue, reason: '$ff');
      expect(focused('onboarding-next'), isFalse);
    }
  });

  testWidgets('a server found late takes the focus only while nobody moved '
      'it', (t) async {
    for (final moved in [false, true]) {
      final found = StreamController<List<DiscoveredSource>>();
      await t.pumpWidget(const SizedBox());
      await _open(
        t,
        await _fresh(discovery: _LateDiscovery(found.stream)),
        ff: FormFactor.tv,
        size: const Size(960, 540),
      );
      await t.tap(_key('onboarding-next'));
      await settle(t);
      expect(focused('onboarding-local'), isTrue);
      if (moved) {
        await pressKey(t, LogicalKeyboardKey.arrowDown);
        await settle(t, 3);
        expect(focused('onboarding-tour'), isTrue);
      }
      found.add(const [_box]);
      await settle(t);
      expect(focused('onboarding-add-dlna-192.168.1.40'), !moved);
      // The row went down the list, the remote with it.
      expect(focused('onboarding-tour'), moved);
      await t.pumpWidget(const SizedBox());
      unawaited(found.close());
    }
  });

  testWidgets('the last step has no «Skip»: «Open home» says the same', (
    t,
  ) async {
    await _open(t, await _fresh());
    await t.tap(_key('onboarding-next'));
    await settle(t);
    expect(_key('onboarding-skip'), findsOneWidget);
    // BUG-480: the number of the step stays where it was.
    final number = t.getCenter(_key('onboarding-step')).dy;
    await t.tap(_key('onboarding-next'));
    await settle(t);
    expect(_key('onboarding-skip'), findsNothing);
    expect(t.getCenter(_key('onboarding-step')).dy, number);
  });

  testWidgets('the system «back» goes a step back, not out of the setup', (
    t,
  ) async {
    await _open(t, await _fresh());
    await t.tap(_key('onboarding-next'));
    await settle(t);
    await t.binding.handlePopRoute();
    await settle(t);
    expect(find.byType(OnboardingScreen), findsOneWidget);
    expect(find.text(_en.onboardingStep(1, 3)), findsOneWidget);
  });

  testWidgets('Reduce Motion: the steps change at once, the moon stands', (
    t,
  ) async {
    t.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await _open(t, await _fresh());
    await t.tap(_key('onboarding-next'));
    await t.pump();
    await t.pump();
    for (final f in t.widgetList<FadeTransition>(
      find.ancestor(
        of: find.text(_en.onboardingFindTitle),
        matching: find.byType(FadeTransition),
      ),
    )) {
      expect(f.opacity.value, 1);
    }
    await settle(t);
  });

  testWidgets('an empty Home says how much is nearby', (t) async {
    await _open(t, await _fresh(done: true));
    expect(find.text(_en.homeEmptyTitle), findsOneWidget);
    expect(find.text(_en.homeFoundNearby(2)), findsOneWidget);
    expect(_white(t), 1);
    await t.pumpWidget(const SizedBox());
    await _open(t, await _fresh(done: true, found: const []));
    expect(find.text(_en.onboardingFindAgain), findsOneWidget);
  });

  group('profiles', () {
    Future<AppServices> family({bool picker = false, bool kid = false}) async {
      final prefs = MemoryPreferences();
      if (!picker) prefs.values[Preferences.profilesPickerOnStart] = 'false';
      return demoServices(
        preferences: prefs,
        profiles: FakeProfiles.demo(kidActive: kid),
      );
    }

    testWidgets('the one in focus is the lamp of the page', (t) async {
      await _open(
        t,
        await family(picker: true),
        ff: FormFactor.tv,
        size: const Size(960, 540),
      );
      List<Key?> lit() => [
        for (final w in t.widgetList<PersonLamp>(find.byType(PersonLamp)))
          if (w.lit) w.key,
      ];
      expect(lit(), [const ValueKey('profile-lamp-1')]);
      await pressKey(t, LogicalKeyboardKey.arrowRight);
      await settle(t, 4);
      expect(lit(), [const ValueKey('profile-lamp-2')]);
      // The names are what this page is read for: only the discs step back.
      expect(
        find.ancestor(
          of: find.text('Mia'),
          matching: find.byWidgetPredicate(
            (w) =>
                (w is AnimatedOpacity && w.opacity < 1) ||
                (w is Opacity && w.opacity < 1),
          ),
        ),
        findsNothing,
      );
    });

    testWidgets('the one whose PIN is asked for stays the lamp', (t) async {
      await _open(
        t,
        await family(picker: true, kid: true),
        ff: FormFactor.tv,
        size: const Size(960, 540),
      );
      await t.tap(_key('profile-pick-1'));
      await settle(t);
      expect(_key('pin-dots'), findsOneWidget);
      expect([
        for (final w in t.widgetList<PersonLamp>(find.byType(PersonLamp)))
          if (w.lit && '${w.key}'.contains('profile-lamp-')) w.key,
      ], contains(const ValueKey('profile-lamp-1')));
    });

    // A child's profile is made with «Only chosen folders» on: without a
    // folder its library is empty, and the page has to say so.
    testWidgets('a new child profile asks for its folders', (t) async {
      final s = await family();
      await _open(t, s, size: const Size(1280, 1600));
      final nav = t.state<NavigatorState>(find.byType(Navigator).first);
      nav.push(
        MaterialPageRoute<void>(
          builder: (_) => const ProfileEditorScreen(kid: true),
        ),
      );
      await settle(t);
      expect(_key('profile-hide-unrated'), findsNothing);
      expect(find.text(_en.profilesFoldersEmpty), findsOneWidget);
      expect(_key('profile-add-folder'), findsOneWidget);
      // A folder is chosen: the warning goes, the folder stays in sight.
      await t.tap(_key('profile-add-folder'));
      await settle(t);
      expect(_key('profile-folder-picker'), findsOneWidget);
      // The only source opens at once.
      await t.tap(_key('profile-folder-choose'));
      await settle(t);
      expect(find.text(_en.profilesFoldersEmpty), findsNothing);
      expect(
        find.byWidgetPredicate(
          (w) => '${w.key}'.contains('profile-folder-remove-'),
        ),
        findsOneWidget,
      );
      nav.pop();
      await settle(t);
      // The same when «Kid profile» is turned on for a new profile.
      nav.push(
        MaterialPageRoute<void>(builder: (_) => const ProfileEditorScreen()),
      );
      await settle(t);
      expect(find.text(_en.profilesFoldersEmpty), findsNothing);
      await t.tap(_key('profile-kid'));
      await settle(t);
      expect(find.text(_en.profilesFoldersEmpty), findsOneWidget);
      expect(_key('profile-add-folder'), findsOneWidget);
    });

    testWidgets('the folder window: the remote starts at the first row of '
        'every level', (t) async {
      final s = await family();
      await _open(t, s, ff: FormFactor.tv, size: const Size(960, 540));
      t
          .state<NavigatorState>(find.byType(Navigator).first)
          .push(
            MaterialPageRoute<void>(
              builder: (_) => const ProfileEditorScreen(kid: true),
            ),
          );
      await settle(t);
      await t.scrollUntilVisible(
        _key('profile-add-folder'),
        200,
        scrollable: find
            .descendant(
              of: _key('profile-editor'),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await t.ensureVisible(_key('profile-add-folder'));
      await settle(t);
      await t.tap(_key('profile-add-folder'));
      await settle(t);
      bool at(String part) => find
          .ancestor(
            of: find.byElementPredicate(
              (e) => e == FocusManager.instance.primaryFocus?.context,
            ),
            matching: find.byWidgetPredicate((w) => '${w.key}'.contains(part)),
          )
          .evaluate()
          .isNotEmpty;
      // The only source opens at once: its folders.
      expect(at('profile-folder-entry-'), isTrue);
      // BUG-828: the choice is one press away, and «Back» is one folder up,
      // not out of the window.
      await pressKey(t, LogicalKeyboardKey.arrowRight);
      await settle(t);
      expect(at('profile-folder-choose'), isTrue);
      await pressKey(t, LogicalKeyboardKey.arrowLeft);
      await settle(t);
      expect(at('profile-folder-entry-'), isTrue);
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      await settle(t);
      final row = FocusManager.instance.primaryFocus!.rect;
      await pressKey(t, LogicalKeyboardKey.select);
      await settle(t, 8);
      expect(_key('form-back'), findsOneWidget);
      await pressKey(t, LogicalKeyboardKey.escape);
      await settle(t, 12);
      expect(_key('profile-folder-picker'), findsOneWidget);
      expect(at('profile-folder-entry-'), isTrue);
      expect(FocusManager.instance.primaryFocus!.rect.top, row.top);
    });

    testWidgets('a wrong PIN shakes the dots, not with Reduce Motion', (
      t,
    ) async {
      Future<double> shift({required bool still}) async {
        t.platformDispatcher.accessibilityFeaturesTestValue =
            FakeAccessibilityFeatures(disableAnimations: still);
        addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
        await t.pumpWidget(const SizedBox());
        await _open(t, await family(picker: true, kid: true));
        await t.tap(_key('profile-pick-1'));
        await settle(t);
        final rest = t.getCenter(_key('pin-dots')).dx;
        for (final digit in '0000'.split('')) {
          await t.tap(_key('pin-key-$digit'));
          await t.pump();
        }
        await t.tap(_key('pin-key-ok'));
        await t.pump();
        await t.pump();
        await t.pump(const Duration(milliseconds: 40));
        final by = (t.getCenter(_key('pin-dots')).dx - rest).abs();
        await settle(t);
        expect(_key('pin-error'), findsOneWidget);
        return by;
      }

      expect(await shift(still: false), greaterThan(1));
      expect(await shift(still: true), 0);
    });

    // A page of a TV without a focus leaves the remote nowhere to start.
    testWidgets('on a TV the list and the editor open with a focus', (t) async {
      final s = await family();
      await _open(t, s, ff: FormFactor.tv, size: const Size(960, 540));
      final nav = t.state<NavigatorState>(find.byType(Navigator).first);
      nav.push(MaterialPageRoute<void>(builder: (_) => const ProfilesScreen()));
      await settle(t);
      final first = s.profileControl.all.first;
      expect(focused('profiles-item-${first.id}'), isTrue);
      nav.push(
        MaterialPageRoute<void>(
          builder: (_) => ProfileEditorScreen(profile: first),
        ),
      );
      await settle(t);
      final colour = AvatarRef.parse(first.avatar).color;
      expect(focused('profile-avatar-color-$colour'), isTrue);
      // Not the name: the keyboard would cover the page.
      expect(t.testTextInput.isVisible, isFalse);
    });

    testWidgets('a profile with nothing to say stands in the middle of its '
        'row', (t) async {
      final s = await family();
      await _open(t, s, ff: FormFactor.desktop, size: const Size(1280, 800));
      t
          .state<NavigatorState>(find.byType(Navigator).first)
          .push(
            MaterialPageRoute<void>(builder: (_) => const ProfilesScreen()),
          );
      await settle(t);
      final row = find.ancestor(
        of: find.text('Sam'),
        matching: find.byType(SettingsTile),
      );
      expect(
        t.getCenter(find.text('Sam')).dy,
        moreOrLessEquals(t.getCenter(row).dy, epsilon: 1),
      );
    });

    testWidgets('age steps and the rare limits of the editor', (t) async {
      final s = await family();
      await _open(t, s, size: const Size(1280, 1600));
      t
          .state<NavigatorState>(find.byType(Navigator).first)
          .push(
            MaterialPageRoute<void>(
              builder: (_) => ProfileEditorScreen(
                profile: s.profileControl.all.firstWhere(
                  (p) => p.name == 'Mia',
                ),
              ),
            ),
          );
      await settle(t);
      // Closed, the row says what is on; a tap shows every limit.
      expect(_key('profile-hide-unrated'), findsNothing);
      await t.ensureVisible(_key('profile-limits-more'));
      await settle(t, 3);
      expect(find.textContaining(_en.profilesHideUnrated), findsOneWidget);
      await t.tap(_key('profile-limits-more'));
      await settle(t, 4);
      for (final k in [
        'profile-country',
        'profile-hide-unrated',
        'profile-hide-artwork',
        'profile-hide-twitch',
        'profile-restrict-folders',
      ]) {
        expect(_key(k), findsOneWidget, reason: k);
      }
      // A country of its own is named in the row too (BUG-480).
      t
          .widget<SettingsChoiceTile<String>>(_key('profile-country'))
          .onChanged('DE');
      await settle(t, 3);
      expect(
        find.textContaining(
          '${_en.profilesRatingCountry}: ${_en.profilesRatingCountryDe}',
        ),
        findsOneWidget,
      );
      await t.ensureVisible(_key('profile-max-age-2'));
      await settle(t, 3);
      await t.tap(_key('profile-max-age-2'));
      await settle(t, 3);
      await t.ensureVisible(_key('profile-save'));
      await settle(t, 3);
      await t.tap(_key('profile-save'));
      await settle(t);
      expect(
        s.profileControl.all.firstWhere((p) => p.name == 'Mia').maxAge,
        kProfileAgeLimits[2],
      );
    });
  });
}

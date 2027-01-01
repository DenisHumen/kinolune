// SPDX-License-Identifier: MPL-2.0
//
// SYNC-015: a new device joins the family in the LAN without a code. The
// new TV sees «Pixel» nearby, asks with one tap and shows a short code;
// the phone asks «Новое устройство: Living room TV. Это вы?» with the same
// code, «Нет, не я» holds the remote's focus, and one «Да, это я» lets the
// TV in. Declining or a withdrawn request shares nothing. The core part
// (keys pinned, profiles and progress over sync) is tested in
// core/crates/pa-sync/tests/service.rs and
// core/crates/pa-catalog/tests/family_join.rs.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/diagnostics/install_count.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/image_cache_control.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/sources/discovery.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:kinolune/widgets/form_window.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

final en = lookupAppLocalizations(const Locale('en'));

Future<AppServices> _services(
  DeviceSync sync, {
  bool firstRun = false,
  MemoryPreferences? preferences,
}) async {
  final lib = FakeLibrary(scanStepDelay: Duration.zero);
  final prefs = preferences ?? MemoryPreferences();
  if (!firstRun) prefs.values[Preferences.onboardingDone] = 'true';
  final s = AppServices(
    library: lib,
    secureStore: MemorySecureStore(),
    preferences: prefs,
    playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    sourceManager: FakeSourceManager(lib),
    discovery: const NoSourceDiscovery(),
    sync: sync,
    clock: () => demoNow,
    imageCache: demoImageCache(),
  );
  await s.init();
  return s;
}

({FakeDeviceSync tv, FakeDeviceSync phone}) _lan() {
  final lan = FakeSyncLan();
  return (
    tv: FakeDeviceSync(
      id: 'tv',
      name: 'Living room TV',
      kind: SyncDeviceKind.tv,
      lan: lan,
    ),
    phone: FakeDeviceSync(
      id: 'phone',
      name: 'Pixel',
      kind: SyncDeviceKind.phone,
      lan: lan,
    ),
  );
}

bool _focused(Finder f) {
  final ctx = FocusManager.instance.primaryFocus?.context;
  if (ctx == null || f.evaluate().isEmpty) return false;
  final el = f.evaluate().single;
  if (ctx == el) return true;
  var hit = false;
  ctx.visitAncestorElements((e) {
    hit = e == el;
    return !hit;
  });
  return hit;
}

final _dialog = find.byKey(const ValueKey('family-join-dialog'));

void main() {
  setUpAll(loadAppFonts);

  testWidgets('a trusted device lets a new TV in with one tap', (t) async {
    final (:tv, :phone) = _lan();
    final services = await _services(phone);
    setSurface(t, const Size(1280, 900));
    await t.pumpWidget(testApp(services));
    await settle(t);
    expect(_dialog, findsNothing);

    final ask = await tv.joinAsk(phone.offeredFamilyId);
    await settle(t);
    expect(_dialog, findsOneWidget);
    expect(find.text(en.familyJoinNew('Living room TV')), findsOneWidget);
    expect(find.text(ask.shortCode!), findsOneWidget);
    expect(find.text(en.familyJoinRequestDuplicate), findsNothing);
    await capture(t, 'sync-015-request');

    await t.tap(find.byKey(const ValueKey('family-join-allow')));
    await settle(t);
    expect(_dialog, findsNothing);
    expect(tv.paired && phone.paired, isTrue);
    expect(phone.allowed, ['tv']);
  });

  test('a source that comes with sync is scanned at once', () async {
    final (:tv, phone: _) = _lan();
    final services = await _services(tv);
    await services.refreshSources();
    await services.startSync();
    final watched = (services.library as FakeLibrary).watchStarts;
    // The core applied the source of another device.
    final nas = await services.sourceManager.create(
      const SourceDraft(
        type: SourceType.smb,
        name: 'NAS',
        address: 'smb://nas/media',
        password: 's3cret',
        sync: SourceSyncMode.password,
      ),
    );
    tv.changeElsewhere();
    for (var i = 0; i < 100 && services.sessionScans.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(services.sessionScans.keys, [nas.id]);
    expect((services.library as FakeLibrary).watchStarts, watched + 1);
    // Scanned now: the next change of the family scans nothing.
    final at = services.sessionScans[nas.id]!.at;
    tv.changeElsewhere();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(services.sessionScans[nas.id]!.at, at);
  });

  for (final keep in [true, false]) {
    testWidgets('sources go with the device: ${keep ? 'on' : 'off'}', (
      t,
    ) async {
      final (:tv, :phone) = _lan();
      final services = await _services(phone);
      await services.sourceManager.create(
        const SourceDraft(
          type: SourceType.smb,
          name: 'NAS',
          address: 'smb://nas/media',
        ),
      );
      setSurface(t, const Size(1280, 900));
      await t.pumpWidget(testApp(services));
      await settle(t);
      await tv.joinAsk(phone.offeredFamilyId);
      await settle(t);
      final share = find.byKey(const ValueKey('family-share-sources'));
      expect(t.widget<FormSwitch>(share).value, isTrue);
      if (!keep) {
        await t.tap(share);
        await settle(t, 4);
      }
      await t.tap(find.byKey(const ValueKey('family-join-allow')));
      await settle(t);
      expect(phone.sharedSources, keep ? 1 : 0);
      expect(phone.allowed, ['tv']);
    });
  }

  testWidgets('declined or withdrawn: nothing is shared', (t) async {
    final (:tv, :phone) = _lan();
    final services = await _services(phone);
    setSurface(t, const Size(1280, 900));
    await t.pumpWidget(testApp(services));
    await settle(t);

    await tv.joinAsk(phone.offeredFamilyId);
    await settle(t);
    await t.tap(find.byKey(const ValueKey('family-join-decline')));
    await settle(t);
    expect(_dialog, findsNothing);
    expect(tv.paired || phone.paired, isFalse);
    expect(phone.declined, ['tv']);
    // Declined: the same device asking again is not shown.
    await tv.joinAsk(phone.offeredFamilyId);
    await settle(t);
    expect(_dialog, findsNothing);

    // Another device asks and withdraws: the dialog goes away by itself.
    final pc = FakeDeviceSync(id: 'pc', name: 'PC', lan: phone.lan);
    await pc.joinAsk(phone.offeredFamilyId);
    await settle(t);
    expect(_dialog, findsOneWidget);
    await pc.joinAskCancel();
    await settle(t);
    expect(_dialog, findsNothing);
    expect(pc.paired || phone.paired, isFalse);
  });

  testWidgets('BUG-652: a request that ran out can be made again', (t) async {
    final (:tv, :phone) = _lan();
    final services = await _services(phone);
    setSurface(t, const Size(390, 844));
    await t.pumpWidget(testApp(services, formFactor: FormFactor.phone));
    await settle(t);
    for (var i = 0; i < 2; i++) {
      await tv.joinAsk(phone.offeredFamilyId);
      await settle(t);
      expect(_dialog, findsOneWidget);
      // Nobody answered in time.
      await tv.joinAskCancel();
      await settle(t);
      expect(_dialog, findsNothing);
    }
    // Asked anew while the question is up: the new pictures are shown.
    await tv.joinAsk(phone.offeredFamilyId);
    await settle(t);
    final again = await tv.joinAsk(phone.offeredFamilyId);
    await settle(t);
    expect(_dialog, findsOneWidget);
    expect(find.text(again.shortCode!), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('family-join-allow')));
    await settle(t);
    expect(tv.paired && phone.paired, isTrue);
  });

  testWidgets('a page opened over the dialog stays when the request ends', (
    t,
  ) async {
    final (:tv, :phone) = _lan();
    final services = await _services(phone);
    setSurface(t, const Size(1280, 900));
    await t.pumpWidget(testApp(services));
    await settle(t);

    await tv.joinAsk(phone.offeredFamilyId);
    await settle(t);
    expect(_dialog, findsOneWidget);
    // A notification tap opens a page on the root navigator over the dialog.
    unawaited(
      Navigator.of(t.element(_dialog), rootNavigator: true).push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('page over the dialog')),
        ),
      ),
    );
    await settle(t);
    await tv.joinAskCancel();
    await settle(t);
    expect(find.text('page over the dialog'), findsOneWidget);
    expect(_dialog, findsNothing);
  });

  testWidgets('on a TV the remote sits on «Нет, не я»', (t) async {
    final (:tv, :phone) = _lan();
    final services = await _services(tv);
    setSurface(t, const Size(960, 540));
    await t.pumpWidget(testApp(services, formFactor: FormFactor.tv));
    await settle(t);
    await phone.joinAsk(tv.offeredFamilyId);
    await settle(t);
    expect(_dialog, findsOneWidget);
    expect(_focused(find.byKey(const ValueKey('family-join-decline'))), isTrue);
    await capture(t, 'sync-015-request-tv');
  });

  testWidgets('a new device sees the family, asks and is let in', (t) async {
    final (:tv, :phone) = _lan();
    final services = await _services(tv, firstRun: true);
    setSurface(t, const Size(1280, 1400));
    await t.pumpWidget(testApp(services));
    await settle(t);

    final join = find.byKey(ValueKey('family-join-${phone.offeredFamilyId}'));
    expect(join, findsOneWidget);
    expect(find.text(en.familyJoinOfferTitle), findsOneWidget);
    expect(find.text(en.familyJoinOfferBody('«Pixel»')), findsOneWidget);
    await t.tap(join);
    await settle(t);
    final ask = tv.asking!;
    expect(find.text(ask.shortCode!), findsOneWidget);
    expect(phone.requests.single.shortCode, ask.shortCode);
    await capture(t, 'sync-015-offer-waiting');

    await phone.joinAllow(phone.requests.single.id);
    await settle(t, 20);
    expect(tv.paired, isTrue);
    // BUG-495: the page with «Watch», not a card on the first step.
    expect(find.byKey(const ValueKey('find-devices-watch')), findsOneWidget);
  });

  testWidgets('BUG-499: a press on the way when the card comes up asks '
      'nobody', (t) async {
    final (:tv, :phone) = _lan();
    final services = await _services(tv, firstRun: true);
    setSurface(t, const Size(390, 1400));
    await t.pumpWidget(testApp(services));
    final join = find.byKey(ValueKey('family-join-${phone.offeredFamilyId}'));
    for (var i = 0; i < 100 && join.evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 20));
    }
    await t.pump();
    await t.tap(join);
    await t.pump(const Duration(milliseconds: 100));
    expect(phone.requests, isEmpty);

    await t.pump(const Duration(milliseconds: 600));
    await t.tap(join);
    await settle(t);
    expect(phone.requests, hasLength(1));
    // What was asked waits for an answer a little longer.
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 5));
  });

  testWidgets('BUG-043: the code shows once a trusted device answered', (
    t,
  ) async {
    final (:tv, :phone) = _lan();
    tv.answerLater = true;
    final services = await _services(tv, firstRun: true);
    setSurface(t, const Size(1280, 1400));
    await t.pumpWidget(testApp(services));
    await settle(t);

    await t.tap(find.byKey(ValueKey('family-join-${phone.offeredFamilyId}')));
    await settle(t);
    expect(find.text(en.familyJoinWaitingTitle), findsOneWidget);
    expect(find.byKey(const ValueKey('family-join-my-code')), findsNothing);

    tv.answered = true;
    await settle(t);
    final code = phone.requests.single.shortCode;
    expect(find.text(code), findsOneWidget);

    await phone.joinAllow(phone.requests.single.id);
    await settle(t, 20);
    expect(find.byKey(const ValueKey('find-devices-done')), findsOneWidget);
  });

  // BUG-072: merging is offered on Home, not only in the settings.
  for (final (name, size) in [
    ('phone', Size(390, 844)),
    ('desktop', Size(1280, 900)),
    ('tv', Size(1920, 1080)),
  ]) {
    testWidgets('$name: Home offers to join the devices nearby', (t) async {
      final (:tv, :phone) = _lan();
      final prefs = MemoryPreferences();
      final services = await _services(tv, preferences: prefs);
      setSurface(t, size);
      await t.pumpWidget(testApp(services));
      await settle(t);

      final banner = find.byKey(const ValueKey('home-family-banner'));
      expect(banner, findsOneWidget);
      expect(find.text(en.familyJoinOfferBody('«Pixel»')), findsOneWidget);
      final join = find.byKey(ValueKey('family-join-${phone.offeredFamilyId}'));
      expect(join, findsOneWidget);
      // DSN-054: the white button of Home is the film's.
      expect(t.widget<KButton>(join).primary, isFalse);
      await capture(t, 'bug-072-home-banner-$name');

      await t.ensureVisible(join);
      await t.tap(join);
      await settle(t);
      await phone.joinAllow(phone.requests.single.id);
      await settle(t, 20);
      expect(tv.paired, isTrue);
      expect(find.byKey(const ValueKey('family-join-done')), findsOneWidget);
    });
  }

  testWidgets('BUG-651: «Ask again» asks at once', (t) async {
    final (:tv, :phone) = _lan();
    final services = await _services(tv);
    setSurface(t, const Size(390, 844));
    await t.pumpWidget(testApp(services, formFactor: FormFactor.phone));
    await settle(t);
    await t.tap(find.byKey(ValueKey('family-join-${phone.offeredFamilyId}')));
    await settle(t);
    tv.asking = null;
    phone.requests.clear();
    await settle(t, 50);
    await t.tap(find.byKey(const ValueKey('family-join-retry')));
    await settle(t);
    expect(tv.asking, isNotNull);
    expect(phone.requests, hasLength(1));
    expect(find.text(en.familyJoinWaitingTitle), findsOneWidget);
    await phone.joinAllow(phone.requests.single.id);
    await settle(t, 50);
    expect(tv.paired, isTrue);
  });

  testWidgets('BUG-650: a new person sees «Add movies»: the card of the '
      'install count waits for the answer to this one', (t) async {
    final (:tv, phone: _) = _lan();
    final prefs = MemoryPreferences();
    final count = InstallCount(
      preferences: prefs,
      platform: 'android',
      version: '1.0.0',
      post: (_) async => true,
      clock: () => demoNow,
    );
    addTearDown(count.dispose);
    final services = await demoServices(
      empty: true,
      sync: tv,
      installCount: count,
    );
    await services.completeOnboarding();
    await count.start();
    setSurface(t, const Size(390, 844));
    await t.pumpWidget(testApp(services, formFactor: FormFactor.phone));
    await settle(t);
    final notice = find.byKey(const ValueKey('home-install-count-notice'));
    expect(find.byKey(const ValueKey('home-family-banner')), findsOneWidget);
    expect(notice, findsNothing);
    // Above the bar of the tabs.
    expect(
      t.getBottomLeft(find.byKey(const ValueKey('home-add-source'))).dy,
      lessThan(844 - 90),
    );
    await capture(t, 'bug-650-new-person');
    await t.tap(find.byKey(const ValueKey('family-join-later')));
    await settle(t);
    expect(notice, findsOneWidget);
    await capture(t, 'bug-650-notice');
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  // BUG-072 (2): the same media source on two devices not joined.
  testWidgets('Home says when the device nearby has the same source', (
    t,
  ) async {
    final (:tv, :phone) = _lan();
    final services = await _services(tv);
    await services.sourceManager.create(
      const SourceDraft(
        type: SourceType.smb,
        name: 'NAS',
        address: 'smb://nas/Movies',
      ),
    );
    setSurface(t, const Size(1280, 900));
    await t.pumpWidget(testApp(services));
    await settle(t);
    final hint = find.byKey(
      ValueKey('family-join-same-source-${phone.offeredFamilyId}'),
    );
    expect(find.byKey(const ValueKey('home-family-banner')), findsOneWidget);
    expect(hint, findsNothing);
    // Only the network source went to the core for its mark.
    expect(tv.sourceMarks, {'smb://nas/movies'});

    await phone.setSourceMarks(['smb://NAS/Movies', '/sdcard/Movies']);
    await t.pump(const Duration(seconds: 4));
    await settle(t);
    expect(hint, findsOneWidget);
    expect(find.text(en.familyJoinOfferSameSource), findsOneWidget);
    await capture(t, 'bug-072-home-banner-same-source');
  });

  testWidgets('«Не сейчас» hides the Home offer for a week', (t) async {
    final (:tv, :phone) = _lan();
    final prefs = MemoryPreferences();
    var services = await _services(tv, preferences: prefs);
    setSurface(t, const Size(1280, 900));
    await t.pumpWidget(testApp(services));
    await settle(t);
    final banner = find.byKey(const ValueKey('home-family-banner'));
    expect(banner, findsOneWidget);

    final later = find.byKey(const ValueKey('family-join-later'));
    await t.ensureVisible(later);
    await t.tap(later);
    await settle(t);
    expect(banner, findsNothing);
    expect(
      prefs.values[Preferences.familyOfferSnoozedUntil],
      '${demoNow.add(const Duration(days: 7)).millisecondsSinceEpoch}',
    );
    expect(phone.requests, isEmpty);

    // Next start within the week: still hidden.
    await t.pumpWidget(const SizedBox());
    services = await _services(tv, preferences: prefs);
    await t.pumpWidget(testApp(services));
    await settle(t);
    expect(banner, findsNothing);

    // The week is over: it asks again.
    prefs.values[Preferences.familyOfferSnoozedUntil] =
        '${demoNow.subtract(const Duration(minutes: 1)).millisecondsSinceEpoch}';
    await t.pumpWidget(const SizedBox());
    services = await _services(tv, preferences: prefs);
    await t.pumpWidget(testApp(services));
    await settle(t);
    expect(banner, findsOneWidget);
  });

  testWidgets('a paired device gets no Home offer', (t) async {
    final (:tv, :phone) = _lan();
    final services = await _services(phone);
    setSurface(t, const Size(1280, 900));
    await t.pumpWidget(testApp(services));
    await settle(t);
    await tv.joinAsk(phone.offeredFamilyId);
    await phone.joinAllow(phone.requests.single.id);
    await settle(t, 20);
    expect(phone.paired, isTrue);
    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(testApp(await _services(phone)));
    await settle(t);
    expect(find.byKey(const ValueKey('home-family-banner')), findsNothing);
  });
}

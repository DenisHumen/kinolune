// SPDX-License-Identifier: MPL-2.0
//
// SUB-030: the anonymous count of installs — nothing leaves the device
// before the user was told, exactly the agreed fields once a day after
// that, a new id every day, silence once it is turned off; the Home card
// and the switch in Settings → Privacy.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/diagnostics/install_count.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

final _ru = lookupAppLocalizations(const Locale('ru'));

class _Counter {
  _Counter([MemoryPreferences? prefs]) : prefs = prefs ?? MemoryPreferences();

  final MemoryPreferences prefs;
  final sent = <Map<String, Object>>[];
  var now = DateTime.utc(2026, 12, 22, 10);
  bool online = true;

  late final count = InstallCount(
    preferences: prefs,
    platform: 'windows',
    version: '1.2.0-alpha.3+50',
    clock: () => now,
    post: (body) async {
      sent.add(body);
      if (!online) throw const SocketException('no network');
      return true;
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('nothing is sent before the notice, then the agreed fields', () async {
    final c = _Counter();
    addTearDown(c.count.dispose);
    await c.count.start();
    expect(c.count.noticeDue, isTrue);
    await c.count.noticeShown();
    await c.count.count();
    expect(c.sent, isEmpty);

    await c.count.acknowledge();
    expect(c.count.noticeDue, isFalse);
    expect(c.sent.single.keys, {'id', 'kind', 'platform', 'version', 'first'});
    expect(c.sent.single, containsPair('kind', 'app'));
    expect(c.sent.single, containsPair('platform', 'windows'));
    // The build number stays on the device.
    expect(c.sent.single, containsPair('version', '1.2.0-alpha.3'));
    expect(c.sent.single['id'], matches(RegExp(r'^[0-9a-f]{32}$')));
    // The id is not kept once the day was counted.
    expect(
      c.prefs.values.values,
      isNot(contains(contains(c.sent.single['id']! as String))),
    );
  });

  test('once a day, with a new id, «first» only the first time', () async {
    final c = _Counter();
    addTearDown(c.count.dispose);
    await c.count.start();
    await c.count.acknowledge();
    await c.count.count();
    expect(c.sent, hasLength(1));
    // Still the same day in UTC, whatever the local date is.
    c.now = DateTime.utc(2026, 12, 22, 23, 59);
    await c.count.count();
    expect(c.sent, hasLength(1));
    c.now = DateTime.utc(2026, 12, 23, 0, 1);
    await c.count.count();
    expect(c.sent, hasLength(2));
    expect(c.sent.last.keys, isNot(contains('first')));
    expect(c.sent.last['id'], isNot(c.sent.first['id']));
  });

  test('left without an answer, the next start counts', () async {
    final prefs = MemoryPreferences();
    final first = _Counter(prefs);
    await first.count.start();
    await first.count.noticeShown();
    first.count.dispose();
    expect(first.sent, isEmpty);

    final next = _Counter(prefs);
    addTearDown(next.count.dispose);
    await next.count.start();
    expect(next.sent, hasLength(1));
    // The card stays until it is answered.
    expect(next.count.noticeDue, isTrue);
  });

  test('a start whose card was never on the screen sends nothing', () async {
    final prefs = MemoryPreferences();
    for (var i = 0; i < 2; i++) {
      final c = _Counter(prefs);
      await c.count.start();
      c.count.dispose();
      expect(c.sent, isEmpty);
    }
  });

  test('no network: the same id again that day, a new one the next', () async {
    final c = _Counter()..online = false;
    addTearDown(c.count.dispose);
    await c.count.start();
    await c.count.acknowledge();
    await c.count.count();
    expect(c.sent, hasLength(2));
    expect(c.sent[1]['id'], c.sent[0]['id']);
    c
      ..now = DateTime.utc(2026, 12, 23)
      ..online = true;
    await c.count.count();
    expect(c.sent[2]['id'], isNot(c.sent[0]['id']));
    // Never reached the backend before: still the first.
    expect(c.sent[2], containsPair('first', true));
  });

  test('turned off: nothing is sent, also after a restart', () async {
    final prefs = MemoryPreferences();
    final c = _Counter(prefs);
    await c.count.start();
    await c.count.setOn(false);
    expect(c.count.noticeDue, isFalse);
    c.now = DateTime.utc(2026, 12, 25);
    await c.count.count();
    c.count.dispose();
    final next = _Counter(prefs);
    addTearDown(next.count.dispose);
    await next.count.start();
    expect(next.count.on, isFalse);
    expect(next.count.noticeDue, isFalse);
    expect([...c.sent, ...next.sent], isEmpty);
    expect(prefs.values, isNot(contains(Preferences.installCountDay)));

    await next.count.setOn(true);
    expect(next.sent, hasLength(1));
  });

  test('no backend in the build: no counter; plain HTTP only on loopback', () {
    InstallCount? open(String url) => InstallCount.open(
      backendUrl: url,
      preferences: MemoryPreferences(),
      formFactor: FormFactor.desktop,
      version: '1.0.0',
      tablet: false,
    );
    expect(open(''), isNull);
    expect(open('http://example.org'), isNull);
    expect(open('nonsense'), isNull);
    final count = open('https://example.org');
    expect(count, isNotNull);
    count!.dispose();
    expect(
      InstallCount.pingUrl('https://example.org/'),
      Uri.parse('https://example.org/v1/stats/ping'),
    );
  });

  test('platform names of the backend', () {
    String? name(String os, {bool tv = false, bool tablet = false}) =>
        InstallCount.platformName(os, tv: tv, tablet: tablet);
    expect(name('android'), 'android');
    expect(name('android', tv: true), 'android_tv');
    expect(name('ios'), 'ios');
    expect(name('ios', tablet: true), 'ipados');
    // A big desktop window is not a tablet; Big Picture is not another system.
    expect(name('windows', tv: true, tablet: true), 'windows');
    expect(name('fuchsia'), isNull);
  });

  test(
    'over HTTP: one POST with the body, nothing else about the app',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final requests = <(String, String, String?, Map<String, Object?>)>[];
      final done = server.first.then((r) async {
        final body = await utf8.decodeStream(r);
        requests.add((
          r.method,
          r.uri.path,
          r.headers.value('user-agent'),
          jsonDecode(body) as Map<String, Object?>,
        ));
        expect(r.cookies, isEmpty);
        r.response.statusCode = HttpStatus.noContent;
        await r.response.close();
      });
      final prefs = MemoryPreferences();
      await HttpOverrides.runWithHttpOverrides(() async {
        final count = InstallCount.open(
          backendUrl: 'http://127.0.0.1:${server.port}',
          preferences: prefs,
          formFactor: FormFactor.desktop,
          version: '1.0.0',
          tablet: false,
        )!;
        addTearDown(count.dispose);
        await count.acknowledge();
      }, _RealHttp());
      await done;
      expect(requests.single.$1, 'POST');
      expect(requests.single.$2, '/v1/stats/ping');
      expect(requests.single.$3, 'Kinolune');
      expect(requests.single.$4['platform'], Platform.operatingSystem);
      expect(prefs.values[Preferences.installCountKnown], 'true');
    },
  );

  for (final (name, ff, size, empty) in [
    ('desktop', FormFactor.desktop, const Size(1280, 800), false),
    ('phone, empty library', FormFactor.phone, const Size(390, 844), true),
    ('small phone, empty', FormFactor.phone, const Size(375, 667), true),
  ]) {
    testWidgets('the Home card: «Понятно» counts ($name)', (t) async {
      setSurface(t, size, dpr: ff == FormFactor.phone ? 2 : 1);
      final c = _Counter();
      final s = await demoServices(empty: empty, installCount: c.count);
      s.locale.value = const Locale('ru');
      // The first-run steps come before Home.
      await s.completeOnboarding();
      await c.count.start();
      await t.pumpWidget(testApp(s, formFactor: ff, section: Section.home));
      await settle(t, 8);
      final card = find.byKey(const ValueKey('home-install-count-notice'));
      expect(card, findsOneWidget);
      // One line; the whole of it is behind «Подробнее» (BUG-436).
      expect(find.text(_ru.installCountNoticeShort), findsOneWidget);
      expect(find.text(_ru.installCountNoticeBody), findsNothing);
      if (empty) {
        // Right under the profile button, with no second empty strip.
        final profile = find.byKey(const ValueKey('top-profile'));
        final under = profile.evaluate().isEmpty
            ? 0.0
            : t.getBottomLeft(profile).dy;
        expect(t.getTopLeft(card).dy, lessThan(under + 80));
      }
      final more = find.byKey(const ValueKey('install-count-notice-more'));
      if (Scrollable.maybeOf(t.element(more)) != null) {
        Scrollable.ensureVisible(t.element(more), alignment: 0.5);
        await settle(t, 4);
      }
      await t.tap(more);
      await settle(t, 4);
      expect(find.text(_ru.installCountNoticeBody), findsOneWidget);
      expect(find.text(_ru.installCountNoticeWhere), findsOneWidget);
      expect(c.prefs.values[Preferences.installCountNotice], 'shown');
      expect(c.sent, isEmpty);
      final ok = find.byKey(const ValueKey('install-count-notice-ok'));
      if (Scrollable.maybeOf(t.element(ok)) != null) {
        Scrollable.ensureVisible(t.element(ok), alignment: 0.5);
      }
      await settle(t, 4);
      await t.tap(ok);
      await settle(t, 4);
      expect(card, findsNothing);
      expect(c.sent, hasLength(1));
      await t.pumpWidget(const SizedBox());
      c.count.dispose();
      await settle(t, 2);
    });
  }

  testWidgets('BUG-666: on a TV the focus is never lost after «Подробнее»', (
    t,
  ) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    final c = _Counter();
    final s = await demoServices(empty: true, installCount: c.count);
    await s.completeOnboarding();
    await c.count.start();
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.tv, section: Section.home),
    );
    await settle(t, 8);
    bool focused(String key) {
      final here = FocusManager.instance.primaryFocus?.context;
      var found = false;
      here?.visitAncestorElements((e) {
        found = e.widget.key == ValueKey(key);
        return !found;
      });
      return found;
    }

    await pressKey(t, LogicalKeyboardKey.arrowDown);
    expect(focused('install-count-notice-more'), isTrue);
    await pressKey(t, LogicalKeyboardKey.enter);
    await settle(t, 4);
    expect(
      find.byKey(const ValueKey('install-count-notice-more')),
      findsNothing,
    );
    expect(focused('install-count-notice-ok'), isTrue);
    expect(c.sent, isEmpty);
    await t.pumpWidget(const SizedBox());
    c.count.dispose();
    await settle(t, 2);
  });

  testWidgets('the Home card: «Выключить» sends nothing', (t) async {
    setSurface(t, const Size(1280, 800));
    final c = _Counter();
    final s = await demoServices(installCount: c.count);
    s.locale.value = const Locale('ru');
    await c.count.start();
    await t.pumpWidget(testApp(s, section: Section.home));
    await settle(t, 8);
    final off = find.byKey(const ValueKey('install-count-notice-off'));
    Scrollable.ensureVisible(t.element(off), alignment: 0.5);
    await settle(t, 4);
    await t.tap(off);
    await settle(t, 4);
    expect(
      find.byKey(const ValueKey('home-install-count-notice')),
      findsNothing,
    );
    expect(c.count.on, isFalse);
    expect(c.sent, isEmpty);
    await t.pumpWidget(const SizedBox());
    c.count.dispose();
    await settle(t, 2);
  });

  test('the notice names the real way to the switch (BUG-402)', () {
    for (final lang in ['ru', 'en', 'uk']) {
      final l = lookupAppLocalizations(Locale(lang));
      var at = 0;
      for (final step in [
        l.navSettings,
        l.settingsGroupProfile,
        l.settingsPrivacyTitle,
        l.settingsInstallCount,
      ]) {
        final found = l.installCountNoticeWhere.indexOf(step, at);
        expect(found, isNot(-1), reason: '$lang: $step');
        at = found + step.length;
      }
    }
  });

  testWidgets('Settings → Privacy: the switch, only with a backend', (t) async {
    setSurface(t, const Size(1280, 1000));
    final c = _Counter();
    // BUG-402: with the settings of a fresh install, as the notice says.
    final s = await demoServices(installCount: c.count);
    s.locale.value = const Locale('ru');
    await c.count.start();
    await t.pumpWidget(testApp(s, section: Section.settings));
    await settle(t, 8);
    await openSettingsGroup(t, 'profile');
    final tile = find.byKey(const ValueKey('settings-install-count'));
    await t.scrollUntilVisible(
      tile,
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await settle(t, 4);
    expect(
      find.text(_ru.settingsPrivacyBodyCounted('Kinolune')),
      findsOneWidget,
    );
    await t.tap(tile);
    await settle(t, 4);
    expect(c.count.on, isFalse);
    expect(c.sent, isEmpty);
    await t.tap(tile);
    await settle(t, 4);
    expect(c.count.on, isTrue);
    expect(c.sent, hasLength(1));
    await t.pumpWidget(const SizedBox());
    c.count.dispose();
    await settle(t, 2);
  });
}

class _RealHttp extends HttpOverrides {}

// SPDX-License-Identifier: MPL-2.0
//
// UI-058: «Films on another computer?» — the way is chosen by where the
// films are, the command goes to the other computer as each device can send
// it, and «Check» really looks and adds what it finds. Phone, computer and
// TV; en, ru, uk.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/fakes/fake_smb_server.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/add_source_dialog.dart';
import 'package:kinolune/screens/onboarding_screen.dart';
import 'package:kinolune/screens/server_setup_screen.dart';
import 'package:kinolune/screens/server_tour_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/external_links.dart';
import 'package:kinolune/services/image_cache_control.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/discovery.dart';
import 'package:kinolune/sources/server_tour.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/widgets/qr_code.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'server_setup_test.dart' show FakeLink, FakeSetupLink;
import 'support/test_app.dart';

final en = lookupAppLocalizations(const Locale('en'));

const _sizes = {
  FormFactor.phone: Size(390, 844),
  FormFactor.desktop: Size(1280, 800),
  FormFactor.tv: Size(960, 540),
};

const _server = DiscoveredServer(
  name: 'Study',
  host: '192.168.1.50',
  port: 8487,
  id: 'srv-1',
  fingerprint: 'aa',
  needsSetup: true,
);

const _pc = DiscoveredSource(
  type: SourceType.smb,
  name: 'Study PC',
  host: '192.168.1.31',
  url: 'smb://192.168.1.31/',
);

/// A network where things show up while somebody looks.
class _Network implements SourceDiscovery {
  final _sources = StreamController<List<DiscoveredSource>>.broadcast();
  final _servers = StreamController<List<DiscoveredServer>>.broadcast();
  List<DiscoveredSource> sources = const [];
  List<DiscoveredServer> servers = const [];
  int searches = 0;

  @override
  bool get supported => true;

  void show({
    List<DiscoveredSource> sources = const [],
    List<DiscoveredServer> servers = const [],
  }) {
    _sources.add(this.sources = sources);
    _servers.add(this.servers = servers);
  }

  @override
  Stream<List<DiscoveredSource>> watch() async* {
    searches++;
    yield sources;
    yield* _sources.stream;
  }

  @override
  Stream<List<DiscoveredServer>> watchServers() async* {
    yield servers;
    yield* _servers.stream;
  }
}

Future<(AppServices, _Network)> _services({
  Locale locale = const Locale('en'),
  bool onboarded = false,
  bool kid = false,
}) async {
  final lib = FakeLibrary(scanStepDelay: Duration.zero);
  final manager = FakeSourceManager(lib)
    ..smbServers = [FakeSmbServer(address: '192.168.1.31')];
  final prefs = MemoryPreferences();
  if (onboarded) await prefs.write(Preferences.onboardingDone, 'true');
  if (kid) await prefs.write(Preferences.profilesPickerOnStart, 'false');
  final network = _Network();
  final s = AppServices(
    library: lib,
    secureStore: MemorySecureStore(),
    preferences: prefs,
    playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    sourceManager: manager,
    discovery: network,
    sync: FakeDeviceSync(id: 'new', name: 'New one'),
    clock: () => demoNow,
    imageCache: demoImageCache(),
    kinolune: FakeLink(manager),
    serverSetup: FakeSetupLink(),
    profileStore: kid ? FakeProfiles.demo(kidActive: true) : null,
  );
  await s.init();
  await s.setLocale(locale);
  return (s, network);
}

Finder _key(String k) => find.byKey(ValueKey(k));

bool _focusIn(String key) {
  final at = FocusManager.instance.primaryFocus?.context;
  if (at == null) return false;
  var inside = at.widget.key == ValueKey(key);
  at.visitAncestorElements((e) {
    inside = inside || e.widget.key == ValueKey(key);
    return !inside;
  });
  return inside;
}

Future<void> _tap(WidgetTester t, String key) async {
  await t.ensureVisible(_key(key));
  await settle(t, 2);
  await t.tap(_key(key));
  await settle(t, 6);
}

/// Goes [key] down with the remote until the focus is on [to], then OK.
Future<void> _remote(WidgetTester t, String to) async {
  for (var i = 0; i < 12 && !_focusIn(to); i++) {
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(t, 3);
  }
  expect(
    _focusIn(to),
    isTrue,
    reason: 'the remote is on ${FocusManager.instance.primaryFocus}',
  );
  await t.sendKeyEvent(LogicalKeyboardKey.select);
  await settle(t, 6);
}

/// The second step of the first run, with nothing in the network.
Future<void> _nothingFound(
  WidgetTester t,
  AppServices s,
  FormFactor form,
) async {
  setSurface(t, _sizes[form]!);
  await t.pumpWidget(testApp(s, formFactor: form));
  await settle(t);
  await t.tap(_key('onboarding-next'));
  await settle(t, 10);
}

/// What was put on the clipboard.
List<String> _clipboard(WidgetTester t) {
  final copied = <String>[];
  t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    },
  );
  addTearDown(
    () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
  return copied;
}

/// What was handed to the share menu.
List<String> _shareMenu(WidgetTester t, {required bool works}) {
  const channel = MethodChannel('app.kinolune/share');
  final shared = <String>[];
  final messenger = t.binding.defaultBinaryMessenger
    ..setMockMethodCallHandler(channel, (call) async {
      shared.add(call.arguments as String);
      return works;
    });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  return shared;
}

void main() {
  setUpAll(loadAppFonts);

  for (final form in _sizes.keys) {
    for (final lang in ['en', 'ru', 'uk']) {
      testWidgets('${form.name} $lang: nothing found → the tour → the command '
          '→ «Check» finds the server and sets it up', (t) async {
        final l = lookupAppLocalizations(Locale(lang));
        final copied = _clipboard(t);
        final tv = form == FormFactor.tv;
        final press = tv ? _remote : _tap;
        final (s, network) = await _services(locale: Locale(lang));
        await _nothingFound(t, s, form);
        await capture(t, 'tour-${form.name}-$lang-entry');
        await press(t, 'onboarding-tour');
        expect(find.byType(ServerTourScreen), findsOneWidget);
        expect(find.text(l.tourTitle), findsOneWidget);
        await capture(t, 'tour-${form.name}-$lang-ways');

        await press(t, 'tour-way-linux');
        expect(find.text(l.tourLinux1Title), findsOneWidget);
        expect(find.text(l.onboardingStep(1, 5)), findsOneWidget);
        // OK after OK goes through the steps.
        if (tv) expect(_focusIn('tour-next'), isTrue);
        await press(t, 'tour-next');
        expect(find.text(l.tourLinux2Title), findsOneWidget);
        await capture(t, 'tour-${form.name}-$lang-command');

        final page = TourWay.linux.more(lang);
        switch (form) {
          case FormFactor.desktop:
            expect(find.text(kServerInstallCommand), findsOneWidget);
            await _tap(t, 'tour-copy');
            expect(copied, [kServerInstallCommand]);
            expect(find.text(l.serverFolderCommandCopied), findsOneWidget);
          case FormFactor.phone:
            expect(find.text(addressToType(page)), findsOneWidget);
            expect(find.text(kServerInstallCommand), findsNothing);
            // Without a share menu (here in Ukrainian) the address is copied.
            final shared = _shareMenu(t, works: lang != 'uk');
            await _tap(t, 'tour-send');
            expect(shared, ['$page']);
            expect(copied, lang == 'uk' ? ['$page'] : isEmpty);
            await _tap(t, 'tour-show-command');
            expect(find.text(kServerInstallCommand), findsOneWidget);
          case FormFactor.tv:
            expect(t.widget<QrCodeView>(find.byType(QrCodeView)).data, '$page');
            expect(find.text(addressToType(page)), findsOneWidget);
            expect(find.text(kServerInstallCommand), findsOneWidget);
            expect(_key('tour-copy'), findsNothing);
        }
        // A copied note goes away before the page does.
        await settle(t, 25);

        await press(t, 'tour-next');
        await press(t, 'tour-next');
        expect(find.text(l.tourLinux4Title), findsOneWidget);
        expect(find.text(l.tourCheck), findsOneWidget);
        await press(t, 'tour-next');
        expect(find.text(l.onboardingStep(5, 5)), findsOneWidget);
        expect(find.text(l.onboardingFindSearching), findsOneWidget);
        await capture(t, 'tour-${form.name}-$lang-search');

        network.show(servers: [_server]);
        await settle(t, 6);
        expect(find.text(l.tourCheckFound), findsOneWidget);
        await capture(t, 'tour-${form.name}-$lang-found');
        await press(t, 'found-server-setup-srv-1');
        expect(find.byType(ServerSetupScreen), findsOneWidget);
      });
    }

    testWidgets('${form.name}: every page of every way, long words and large '
        'text, without an overflow', (t) async {
      for (final (locale, scale) in [
        (const Locale('en', 'XA'), 1.0),
        (const Locale('ru'), 1.0),
        (const Locale('uk'), form == FormFactor.tv ? 1.3 : 2.0),
      ]) {
        t.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        final (s, _) = await _services(onboarded: true, locale: locale);
        setSurface(t, _sizes[form]!);
        await t.pumpWidget(testApp(s, formFactor: form));
        await settle(t);
        for (final way in TourWay.values) {
          unawaited(openServerTour(t.element(find.byType(AppShell))));
          await settle(t, 8);
          await _tap(t, 'tour-way-${way.name}');
          final l = t.element(find.byType(ServerTourScreen)).l10n;
          final steps = way.steps(l);
          expect(steps.length + 1, inInclusiveRange(3, 5), reason: way.name);
          for (final (i, step) in steps.indexed) {
            expect(find.text(step.title), findsOneWidget);
            await _tap(t, 'tour-help-${way.name}-$i');
            expect(find.text(step.help), findsWidgets);
            final shot = 'tour-all-${form.name}-$locale-${way.name}-$i';
            await capture(t, shot);
            await _tap(t, 'tour-next');
          }
          await settle(t, 65);
          expect(find.text(l.tourCheckNone), findsOneWidget);
          expect(find.text(l.tourHintNetwork), findsOneWidget);
          // BUG-812: the owner of the system is the owner of its server.
          final os = way == TourWay.os ? findsOneWidget : findsNothing;
          expect(find.text(l.tourOsSignIn), os);
          expect(find.text(l.tourOsMedia), os);
          await capture(t, 'tour-all-${form.name}-$locale-${way.name}-none');
          Navigator.of(t.element(find.byType(ServerTourScreen))).pop();
          await settle(t, 8);
        }
        await t.pumpWidget(const SizedBox());
        await settle(t, 4);
      }
    });
  }

  testWidgets('a shared folder: one white button adds it, the first run goes '
      'on', (t) async {
    final (s, network) = await _services();
    await _nothingFound(t, s, FormFactor.phone);
    await _tap(t, 'onboarding-tour');
    await _tap(t, 'tour-way-windows');
    for (var i = 0; i < 3; i++) {
      await _tap(t, 'tour-next');
    }
    expect(find.text(en.tourCheckWindows), findsOneWidget);
    // A Plex of the neighbour's room is no answer to «Windows».
    network.show(
      sources: [
        const DiscoveredSource(
          type: SourceType.plex,
          name: 'Attic',
          host: '192.168.1.8',
          url: 'http://192.168.1.8:32400',
        ),
      ],
    );
    await settle(t, 4);
    expect(find.text('Attic'), findsNothing);
    network.show(sources: [_pc]);
    await settle(t, 4);
    expect(find.text(en.tourAdd('Study PC')), findsOneWidget);
    await _tap(t, 'tour-add');
    await settle(t, 10);
    expect(s.managedSources.single.type, SourceType.smb);
    expect(find.text(en.tourDoneTitle), findsOneWidget);
    await _tap(t, 'tour-done');
    await settle(t, 6);
    expect(find.byType(ServerTourScreen), findsNothing);
    expect(find.byType(OnboardingScreen), findsOneWidget);
    expect(_key('onboarding-add-smb-192.168.1.31'), findsOneWidget);
    expect(find.text(en.onboardingFindAdded), findsOneWidget);
  });

  testWidgets('TV: what was found takes the remote, one OK adds it', (t) async {
    final (s, network) = await _services();
    await _nothingFound(t, s, FormFactor.tv);
    await _remote(t, 'onboarding-tour');
    await _remote(t, 'tour-way-windows');
    for (var i = 0; i < 3; i++) {
      await _remote(t, 'tour-next');
    }
    expect(_focusIn('tour-again'), isTrue);
    network.show(sources: [_pc]);
    await settle(t, 6);
    expect(_focusIn('tour-add'), isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await settle(t, 12);
    expect(s.managedSources, hasLength(1));
    expect(_focusIn('tour-done'), isTrue);
  });

  test(
    'BUG-812: the app names the pages of Kinolune OS as the system does',
    () {
      for (final lang in ['en', 'ru', 'uk']) {
        final os = jsonDecode(
          File('../../../distro/i18n/$lang.json').readAsStringSync(),
        ) as Map<String, dynamic>;
        final words = lookupAppLocalizations(Locale(lang)).tourOsMedia;
        expect(words, contains(os['tree.library']), reason: lang);
        expect(words, contains(os['library.add']), reason: lang);
      }
    },
  );

  testWidgets('nothing answers: what to look at, and a new search', (t) async {
    final (s, network) = await _services();
    await _nothingFound(t, s, FormFactor.desktop);
    await _tap(t, 'onboarding-tour');
    await _tap(t, 'tour-way-nas');
    await _tap(t, 'tour-next');
    await _tap(t, 'tour-next');
    await settle(t, 65);
    expect(find.text(en.tourCheckNone), findsOneWidget);
    expect(find.text(en.tourHintNetwork), findsOneWidget);
    final before = network.searches;
    await _tap(t, 'tour-again');
    expect(network.searches, before + 1);
    expect(find.text(en.onboardingFindSearching), findsOneWidget);
    // By hand: the form of a shared folder.
    await _tap(t, 'tour-address');
    expect(find.byType(AddSourceDialog), findsOneWidget);
  });

  testWidgets('found while the steps are read: nobody has to finish them', (
    t,
  ) async {
    final (s, network) = await _services();
    await _nothingFound(t, s, FormFactor.phone);
    await _tap(t, 'onboarding-tour');
    await _tap(t, 'tour-way-linux');
    expect(_key('tour-found-early'), findsNothing);
    network.show(servers: [_server]);
    await settle(t, 4);
    await _tap(t, 'tour-found-early');
    expect(_key('found-server-setup-srv-1'), findsOneWidget);
  });

  testWidgets('«Back» goes a step back, then to the ways, then out', (t) async {
    final (s, _) = await _services();
    await _nothingFound(t, s, FormFactor.phone);
    await _tap(t, 'onboarding-tour');
    await _tap(t, 'tour-way-mac');
    await _tap(t, 'tour-next');
    expect(find.text(en.tourMac2Title), findsOneWidget);
    await t.binding.handlePopRoute();
    await settle(t, 6);
    expect(find.text(en.tourMac1Title), findsOneWidget);
    await t.binding.handlePopRoute();
    await settle(t, 6);
    expect(find.text(en.tourTitle), findsOneWidget);
    await t.binding.handlePopRoute();
    await settle(t, 8);
    expect(find.byType(ServerTourScreen), findsNothing);
  });

  testWidgets('from «Add a source»; the links open the pages', (t) async {
    final opened = <Uri>[];
    final old = openExternalLink;
    openExternalLink = (url) async {
      opened.add(url);
      return true;
    };
    addTearDown(() => openExternalLink = old);
    final (s, _) = await _services(onboarded: true);
    setSurface(t, _sizes[FormFactor.desktop]!);
    await t.pumpWidget(testApp(s));
    await settle(t);
    await _tap(t, 'home-add-source');
    await _tap(t, 'source-tour');
    await settle(t, 6);
    expect(find.byType(AddSourceDialog), findsNothing);
    await _tap(t, 'tour-way-os');
    await _tap(t, 'tour-next');
    await _tap(t, 'tour-download-os');
    await _tap(t, 'tour-help-os-1');
    await _tap(t, 'tour-more');
    expect(opened, [TourWay.os.more('en'), TourWay.os.more('en')]);
  });

  testWidgets('a child does not open it without the parent PIN', (t) async {
    final (s, _) = await _services(onboarded: true, kid: true);
    setSurface(t, _sizes[FormFactor.desktop]!);
    await t.pumpWidget(testApp(s));
    await settle(t);
    unawaited(openServerTour(t.element(find.byType(AppShell))));
    await settle(t, 8);
    expect(find.byType(ServerTourScreen), findsNothing);
  });
}

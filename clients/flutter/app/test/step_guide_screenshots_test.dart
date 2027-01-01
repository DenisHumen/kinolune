// SPDX-License-Identifier: MPL-2.0
//
// DOC-011: the windows of the app that the step-by-step guides show
// (docs/user/*/*-step-*.md), in the three languages of the guide: the
// computer found on the network, its name and password, its folder, and a new
// Kinolune server. All names are made up. The images go to
// $KINOLUNE_SCREENSHOTS_DIR/<language>/ when it is set:
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots \
//     flutter test test/step_guide_screenshots_test.dart

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_smb_server.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/add_source_dialog.dart';
import 'package:kinolune/screens/server_setup_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/discovery.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:material_ui/material_ui.dart';

import 'server_setup_test.dart' show FakeSetupLink;
import 'support/fake_jellyfin.dart';
import 'support/fake_plex.dart';
import 'support/fake_subsonic.dart';
import 'support/test_app.dart';

const _found = StaticSourceDiscovery([
  DiscoveredSource(
    type: SourceType.smb,
    name: 'STUDY-PC',
    host: '192.168.1.31',
    url: 'smb://192.168.1.31/',
  ),
  DiscoveredSource(
    type: SourceType.jellyfin,
    name: 'Attic',
    host: '192.168.1.20',
    port: 8096,
    url: 'http://192.168.1.20:8096',
  ),
]);

final _pc = FakeSmbServer(
  address: '192.168.1.31',
  users: {'anna': 'secret'},
  homeShares: false,
  shares: const {
    'Films': [
      'Northern Tram Depot/Season 1/Northern.Tram.Depot.S01E01.mkv',
      'The Quiet Harbour of Ilmen (2021)/film.mkv',
      'Paper Lanterns Over Vetrova (2019).mkv',
    ],
  },
);

const _server = DiscoveredServer(
  name: 'Kinolune',
  host: '192.168.1.50',
  port: 8487,
  id: 'srv-1',
  fingerprint: 'sha256:00aa',
  needsSetup: true,
);

void main() {
  setUpAll(loadAppFonts);

  for (final lang in ['en', 'ru', 'uk']) {
    final l = lookupAppLocalizations(Locale(lang));

    Future<BuildContext> open(WidgetTester t) async {
      setSurface(t, const Size(760, 620));
      final services = await demoServices(
        discovery: _found,
        sourceManager: (library) =>
            FakeSourceManager(library)..smbServers = [_pc],
        serverSetup: FakeSetupLink(),
        jellyfin: FakeJellyfinLink(),
        plex: FakePlexLink(),
        subsonic: FakeSubsonicLink(),
      );
      services.locale.value = Locale(lang);
      await t.pumpWidget(
        testApp(
          services,
          formFactor: FormFactor.desktop,
          section: Section.settings,
        ),
      );
      await settle(t);
      return t.element(find.byType(AppShell));
    }

    Future<void> tap(WidgetTester t, String key) async {
      final f = find.byKey(ValueKey(key));
      await t.ensureVisible(f);
      await settle(t, 2);
      await t.tap(f);
      await settle(t, 8);
    }

    testWidgets('a shared folder in $lang', (t) async {
      final context = await open(t);
      showAddSourceDialog(context).ignore();
      await settle(t, 8);
      expect(find.text('STUDY-PC'), findsOneWidget);
      expect(find.text(l.sourcesAddDiscovered), findsOneWidget);
      await capture(t, '$lang/app-found');

      await t.tap(find.text('STUDY-PC'));
      await settle(t, 8);
      await t.enterText(find.byKey(const ValueKey('smb-user')), 'anna');
      await t.enterText(find.byKey(const ValueKey('smb-password')), 'secret');
      await settle(t, 4);
      await capture(t, '$lang/app-sign-in');

      await tap(t, 'smb-connect');
      await tap(t, 'smb-share-Films');
      expect(find.text(l.sourcesSmbSetupUseFolder), findsOneWidget);
      await capture(t, '$lang/app-folder');
    });

    testWidgets('an address by hand in $lang', (t) async {
      final context = await open(t);
      showAddSourceDialog(context, type: SourceType.smb).ignore();
      await settle(t, 8);
      await t.enterText(
        find.byKey(const ValueKey('smb-server')),
        '192.168.0.10',
      );
      await settle(t, 4);
      expect(find.text(l.sourcesSmbSetupServerField), findsOneWidget);
      await capture(t, '$lang/app-address');
    });

    testWidgets('a media server in $lang', (t) async {
      final context = await open(t);
      showAddSourceDialog(context).ignore();
      await settle(t, 8);
      await t.tap(find.text('Attic'));
      await settle(t, 8);
      await t.enterText(find.byKey(const ValueKey('jellyfin-user')), 'anna');
      await t.enterText(
        find.byKey(const ValueKey('jellyfin-password')),
        'secret',
      );
      await settle(t, 4);
      expect(find.text(l.sourcesJellyfinSignIn), findsWidgets);
      await capture(t, '$lang/app-media-server');
    });

    testWidgets('a new server in $lang', (t) async {
      final context = await open(t);
      Navigator.of(context)
          .push(
            MaterialPageRoute<void>(
              builder: (_) => const ServerSetupScreen(server: _server),
            ),
          )
          .ignore();
      await settle(t, 8);
      expect(find.text(l.serverSetupCode), findsOneWidget);
      await capture(t, '$lang/app-server');
    });
  }
}

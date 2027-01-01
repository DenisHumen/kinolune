// SPDX-License-Identifier: MPL-2.0
//
// NET-025 in the app: «Nextcloud» in the add list (and so on the first
// run); the user types only the address, the login page opens in the
// browser and the form waits for the grant, then shows who signed in and
// the shared folders and external storages; a self-signed certificate is
// shown by its fingerprint and trusted; a server without the browser
// sign-in takes an app password; a server that is not Nextcloud says so;
// editing signs in again. In ru, en and uk.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/screens/add_source_dialog.dart';
import 'package:kinolune/screens/nextcloud_source_form.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_nextcloud.dart';
import 'support/test_app.dart';

final en = lookupAppLocalizations(const Locale('en'));

/// Polls run every 2 s: 25 frames of 100 ms see one.
Future<void> _poll(WidgetTester tester) => settle(tester, 25);

/// Opens the form in a dialog over the settings; [opened] collects the
/// pages opened in the browser. Returns the dialog's result.
Future<Future<ManagedSource?>> _openForm(
  WidgetTester tester,
  AppServices services,
  List<Uri> opened, {
  ManagedSource? initial,
  Locale locale = const Locale('en'),
}) async {
  setSurface(tester, const Size(1280, 900));
  services.locale.value = locale;
  await tester.pumpWidget(testApp(services, section: Section.settings));
  await settle(tester);
  final context = tester.element(find.byType(AppShell));
  final result = showDialog<ManagedSource>(
    context: context,
    builder: (_) => Dialog(
      child: NextcloudSourceForm(
        initial: initial,
        openUrl: (u) async {
          opened.add(u);
          return true;
        },
      ),
    ),
  );
  await settle(tester, 4);
  return result;
}

void main() {
  setUpAll(loadAppFonts);

  test('Nextcloud is WebDAV underneath, added by signing in', () {
    expect(SourceType.available, contains(SourceType.nextcloud));
    expect(SourceType.nextcloud.coreKind, 'webdav');
    expect(SourceType.nextcloud.nextcloudServer, isTrue);
    expect(SourceType.nextcloud.indexable, isTrue);
    expect(SourceType.nextcloud.folderSyncable, isTrue);
    expect(SourceType.webdav.nextcloudServer, isFalse);
  });

  testWidgets('the add list offers Nextcloud only with the core', (
    tester,
  ) async {
    setSurface(tester, const Size(1280, 1400));
    for (final link in [null, FakeNextcloudLink()]) {
      final services = await demoServices(nextcloud: link);
      await tester.pumpWidget(testApp(services, section: Section.settings));
      await settle(tester);
      await tester.tap(find.text(en.addSourceTitle).first);
      await settle(tester, 4);
      // Without the core it is not there at all (DSN-054).
      expect(
        find.byKey(const ValueKey('source-place-cloud')),
        link == null ? findsNothing : findsOneWidget,
      );
      if (link != null) {
        await pickSourceKind(tester, SourceType.nextcloud);
        expect(find.byType(NextcloudSourceForm), findsOneWidget);
        expect(find.text(en.nextcloudIntro), findsOneWidget);
      }
      await tester.pumpWidget(const SizedBox());
    }
  });

  for (final locale in const [Locale('ru'), Locale('en'), Locale('uk')]) {
    testWidgets(
      'address, browser, grant, shared folders, add (${locale.languageCode})',
      (tester) async {
        final l = lookupAppLocalizations(locale);
        final link = FakeNextcloudLink(pollsUntilGranted: 2);
        final services = await demoServices(nextcloud: link);
        final opened = <Uri>[];
        final result = await _openForm(
          tester,
          services,
          opened,
          locale: locale,
        );
        expect(find.text(l.nextcloudIntro), findsOneWidget);
        expect(find.text(l.nextcloudNote), findsOneWidget);
        await tester.enterText(
          find.byKey(const ValueKey('nextcloud-address')),
          'cloud.example',
        );
        await tester.tap(find.text(l.nextcloudContinue));
        await settle(tester, 4);
        // The login page opened in the browser; the form waits.
        expect(link.calls.first, 'start cloud.example');
        expect(opened.single.toString(), contains('/login/v2/flow/'));
        expect(find.text(l.nextcloudWaiting), findsOneWidget);
        expect(
          find.text(l.nextcloudFound('Nextcloud 31.0.4 · cloud.example')),
          findsOneWidget,
        );
        expect(find.text(l.nextcloudOpenAgain), findsOneWidget);

        await _poll(tester);
        await _poll(tester);
        expect(
          find.text(l.nextcloudSignedIn('Anna', 'cloud.example')),
          findsOneWidget,
        );
        expect(find.text(l.nextcloudFoldersTitle), findsOneWidget);
        expect(find.text('/Shared Movies'), findsOneWidget);
        expect(find.text(l.nextcloudFolderShared('Bob')), findsOneWidget);
        expect(find.text('/NAS'), findsOneWidget);
        expect(
          find.text(l.nextcloudFolderExternal('SMB/CIFS')),
          findsOneWidget,
        );

        await tester.enterText(
          find.byKey(const ValueKey('nextcloud-name')),
          'Облако',
        );
        await tester.tap(find.byKey(const ValueKey('nextcloud-add')));
        await settle(tester, 6);
        expect(link.calls.last, 'finish Облако');
        expect(find.byType(NextcloudSourceForm), findsNothing);
        expect((await result)?.type, SourceType.nextcloud);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('a self-signed certificate is shown and trusted', (tester) async {
    final link = FakeNextcloudLink(selfSigned: true);
    final services = await demoServices(nextcloud: link);
    final opened = <Uri>[];
    await _openForm(tester, services, opened);
    await tester.enterText(
      find.byKey(const ValueKey('nextcloud-address')),
      'nas.local',
    );
    await tester.tap(find.byKey(const ValueKey('nextcloud-continue')));
    await settle(tester, 4);
    expect(find.text(en.nextcloudUntrusted), findsOneWidget);
    expect(find.text(FakeNextcloudLink.fingerprintValue), findsOneWidget);
    expect(opened, isEmpty);
    await tester.tap(find.byKey(const ValueKey('nextcloud-trust')));
    await settle(tester, 4);
    expect(link.calls, [
      'start nas.local',
      'fingerprint',
      'start nas.local pinned',
    ]);
    expect(opened, hasLength(1));
  });

  testWidgets('no browser sign-in: an app password', (tester) async {
    final link = FakeNextcloudLink(browserOff: true);
    final services = await demoServices(nextcloud: link);
    await _openForm(tester, services, []);
    await tester.enterText(
      find.byKey(const ValueKey('nextcloud-address')),
      'owncloud.example',
    );
    await tester.tap(find.byKey(const ValueKey('nextcloud-continue')));
    await settle(tester, 4);
    expect(find.text(en.nextcloudBrowserOff), findsOneWidget);
    expect(find.text(en.nextcloudAppPasswordHow), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('nextcloud-login')),
      'anna',
    );
    await tester.enterText(
      find.byKey(const ValueKey('nextcloud-app-password')),
      'abcde-fghij-klmno-pqrst-uvwxy',
    );
    await tester.tap(find.byKey(const ValueKey('nextcloud-sign-in')));
    await settle(tester, 4);
    expect(link.calls.last, 'app password anna');
    expect(
      find.text(en.nextcloudSignedIn('Anna', 'cloud.example')),
      findsOneWidget,
    );
  });

  testWidgets('not a Nextcloud: says so and suggests WebDAV', (tester) async {
    final link = FakeNextcloudLink(notNextcloud: true);
    final services = await demoServices(nextcloud: link);
    await _openForm(tester, services, []);
    await tester.enterText(
      find.byKey(const ValueKey('nextcloud-address')),
      'example.org',
    );
    await tester.tap(find.byKey(const ValueKey('nextcloud-continue')));
    await settle(tester, 4);
    expect(find.text(en.nextcloudNotNextcloud), findsOneWidget);
    // The address stays for a correction.
    expect(find.byKey(const ValueKey('nextcloud-address')), findsOneWidget);
  });

  testWidgets('adding that failed can be pressed again', (tester) async {
    final link = FakeNextcloudLink()..finishFails = true;
    final services = await demoServices(nextcloud: link);
    await _openForm(tester, services, []);
    await tester.enterText(
      find.byKey(const ValueKey('nextcloud-address')),
      'cloud.example',
    );
    await tester.tap(find.byKey(const ValueKey('nextcloud-continue')));
    await settle(tester, 4);
    await _poll(tester);
    for (var i = 0; i < 2; i++) {
      final add = find.byKey(const ValueKey('nextcloud-add'));
      await tester.ensureVisible(add);
      await tester.tap(add);
      await settle(tester, 6);
    }
    expect(link.calls.where((c) => c == 'finish -'), hasLength(2));
    expect(link.calls, isNot(contains('cancel')));
    expect(find.byType(NextcloudSourceForm), findsNothing);
  });

  testWidgets('editing signs the source in again', (tester) async {
    final link = FakeNextcloudLink();
    final services = await demoServices(nextcloud: link);
    const source = ManagedSource(
      id: '88',
      type: SourceType.nextcloud,
      name: 'Nextcloud · Anna',
      address: 'https://cloud.example/remote.php/dav/files/anna/',
      username: 'anna',
      hasPassword: true,
    );
    final opened = <Uri>[];
    await _openForm(tester, services, opened, initial: source);
    expect(find.text(en.sourcesEditTitle), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('nextcloud-relink')));
    await settle(tester, 4);
    expect(link.calls.first, 'start ${source.address}');
    expect(opened, hasLength(1));
    await _poll(tester);
    await settle(tester, 6);
    expect(link.calls.last, 'relink 88');
    expect(find.byType(NextcloudSourceForm), findsNothing);
  });

  testWidgets('the add dialog opens the Nextcloud form', (tester) async {
    setSurface(tester, const Size(1280, 900));
    final services = await demoServices(nextcloud: FakeNextcloudLink());
    await tester.pumpWidget(testApp(services, section: Section.settings));
    await settle(tester);
    final context = tester.element(find.byType(AppShell));
    showDialog<ManagedSource>(
      context: context,
      builder: (_) => const AddSourceDialog(initialType: SourceType.nextcloud),
    );
    await settle(tester, 4);
    expect(find.byType(NextcloudSourceForm), findsOneWidget);
  });

  testWidgets('a lost poll does not end the sign-in (BUG-732)', (tester) async {
    final link = FakeNextcloudLink()..lostPolls = 1;
    final services = await demoServices(nextcloud: link);
    await _openForm(tester, services, []);
    await tester.enterText(
      find.byKey(const ValueKey('nextcloud-address')),
      'cloud.example',
    );
    await tester.tap(find.byKey(const ValueKey('nextcloud-continue')));
    await settle(tester, 4);
    await _poll(tester);
    expect(find.text(en.nextcloudWaiting), findsOneWidget);
    await _poll(tester);
    expect(
      find.text(en.nextcloudSignedIn('Anna', 'cloud.example')),
      findsOneWidget,
    );
    expect(link.calls, isNot(contains('cancel')));
  });

  testWidgets('no address: the field says so (BUG-732)', (tester) async {
    final link = FakeNextcloudLink();
    final services = await demoServices(nextcloud: link);
    await _openForm(tester, services, []);
    await tester.tap(find.byKey(const ValueKey('nextcloud-continue')));
    await settle(tester, 4);
    expect(find.text(en.sourcesFormErrorUrlEmpty), findsOneWidget);
    expect(link.calls, isEmpty);
    await tester.enterText(
      find.byKey(const ValueKey('nextcloud-address')),
      'cloud.example',
    );
    await settle(tester, 4);
    expect(find.text(en.sourcesFormErrorUrlEmpty), findsNothing);
  });
}

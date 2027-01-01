// SPDX-License-Identifier: MPL-2.0
//
// NET-014 in the app: adding a Jellyfin server with a password or Quick
// Connect, addresses, and the playback reports of a player session.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/screens/add_source_dialog.dart';
import 'package:kinolune/screens/jellyfin_source_form.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/jellyfin_link.dart';
import 'package:kinolune/sources/source_address.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_jellyfin.dart';
import 'support/test_app.dart';

final en = lookupAppLocalizations(const Locale('en'));

Future<AppServices> _openJellyfinForm(
  WidgetTester tester,
  FakeJellyfinLink link,
) async {
  setSurface(tester, const Size(1280, 900));
  final services = await demoServices(jellyfin: link);
  await tester.pumpWidget(testApp(services, section: Section.settings));
  await settle(tester);
  await tester.tap(find.text(en.addSourceTitle).first);
  await settle(tester, 4);
  await pickSourceKind(tester, SourceType.jellyfin);
  await settle(tester, 4);
  return services;
}

Future<void> _enter(WidgetTester tester, String key, String text) async {
  await tester.ensureVisible(find.byKey(ValueKey(key)));
  await tester.enterText(find.byKey(ValueKey(key)), text);
  await tester.pump();
}

Future<void> _submit(WidgetTester tester) async {
  await tester.ensureVisible(find.byKey(const ValueKey('jellyfin-submit')));
  await tester.tap(find.byKey(const ValueKey('jellyfin-submit')));
  await settle(tester, 8);
}

void main() {
  setUpAll(loadAppFonts);

  group('addresses', () {
    test('scheme added, trailing slash dropped, bad input refused', () {
      expect(jellyfinAddress('jf.local:8096/').address, 'http://jf.local:8096');
      expect(
        jellyfinAddress(' https://media.example/jellyfin/ ').address,
        'https://media.example/jellyfin',
      );
      expect(jellyfinAddress('').error, SourceFormError.urlEmpty);
      expect(jellyfinAddress('ftp://x').error, SourceFormError.urlScheme);
      expect(
        jellyfinAddress('http://a:b@x').error,
        SourceFormError.credentialsInAddress,
      );
      expect(jellyfinAltAddresses('a:1\n\nhttps://b/\nftp://c'), [
        'http://a:1',
        'https://b',
      ]);
    });
  });

  group('add form', () {
    testWidgets('signs in with a password, both addresses go to the core', (
      tester,
    ) async {
      final link = FakeJellyfinLink();
      await _openJellyfinForm(tester, link);
      expect(find.text(en.sourcesJellyfinTokenNote), findsOneWidget);
      // No address: a field error, nothing sent.
      await _submit(tester);
      expect(link.calls, isEmpty);
      await _enter(tester, 'jellyfin-address', '192.168.1.10:8096');
      // Another address: behind the row that names it.
      await tester.ensureVisible(find.byKey(const ValueKey('jellyfin-more')));
      await tester.tap(find.byKey(const ValueKey('jellyfin-more')));
      await settle(tester, 6);
      await _enter(
        tester,
        'jellyfin-alt-addresses',
        'https://media.example.org',
      );
      await _enter(tester, 'jellyfin-user', 'anna');
      await _enter(tester, 'jellyfin-password', 'wrong');
      await _submit(tester);
      expect(link.calls.last, startsWith('signIn http://192.168.1.10:8096 '));
      expect(link.calls.last, contains('https://media.example.org anna'));
      // A wrong password stays in the form with a readable error.
      expect(find.byType(JellyfinSourceForm), findsOneWidget);
      expect(find.text(en.sourcesErrorAuth), findsOneWidget);

      await _enter(tester, 'jellyfin-password', 'secret');
      await _submit(tester);
      expect(find.byType(JellyfinSourceForm), findsNothing);
      // The added source is scanned, then the server's state imported
      // (the fake manager has no such source, so nothing to import).
      expect(link.calls.where((c) => c.startsWith('signIn')).length, 2);
    });

    testWidgets('Quick Connect shows the code and finishes once approved', (
      tester,
    ) async {
      final link = FakeJellyfinLink();
      await _openJellyfinForm(tester, link);
      await _enter(tester, 'jellyfin-address', 'http://jf.test:8096');
      await tester.tap(find.text(en.sourcesJellyfinModeQuickConnect));
      await settle(tester, 2);
      expect(find.byKey(const ValueKey('jellyfin-password')), findsNothing);
      await _submit(tester);
      expect(find.bySemanticsLabel('1 2 3 4 5 6'), findsOneWidget);
      expect(find.text(en.sourcesJellyfinQuickConnectWaiting), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      await settle(tester, 2);
      expect(find.byType(JellyfinSourceForm), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      await settle(tester, 8);
      expect(link.calls, [
        'qcStart http://jf.test:8096',
        'qcPoll',
        'qcPoll',
        'qcFinish',
      ]);
      expect(find.byType(JellyfinSourceForm), findsNothing);
    });

    testWidgets('a lost poll does not end Quick Connect (BUG-732)', (
      tester,
    ) async {
      final link = FakeJellyfinLink()
        ..pollsUntilApproved = 1
        ..lostPolls = 1;
      await _openJellyfinForm(tester, link);
      await _enter(tester, 'jellyfin-address', 'http://jf.test:8096');
      await tester.tap(find.text(en.sourcesJellyfinModeQuickConnect));
      await settle(tester, 2);
      await _submit(tester);
      await tester.pump(const Duration(seconds: 2));
      await settle(tester, 2);
      expect(find.bySemanticsLabel('1 2 3 4 5 6'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      await settle(tester, 8);
      expect(link.calls.last, 'qcFinish');
      expect(link.calls, isNot(contains('qcCancel')));
      expect(find.byType(JellyfinSourceForm), findsNothing);
    });

    testWidgets('an approved code survives a lost finish (BUG-732)', (
      tester,
    ) async {
      final link = FakeJellyfinLink()
        ..pollsUntilApproved = 1
        ..lostFinishes = 1;
      await _openJellyfinForm(tester, link);
      await _enter(tester, 'jellyfin-address', 'http://jf.test:8096');
      await tester.tap(find.text(en.sourcesJellyfinModeQuickConnect));
      await settle(tester, 2);
      await _submit(tester);
      await tester.pump(const Duration(seconds: 2));
      await settle(tester, 2);
      expect(link.calls.last, 'qcFinish');
      expect(find.bySemanticsLabel('1 2 3 4 5 6'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      await settle(tester, 8);
      expect(link.calls.where((c) => c == 'qcFinish'), hasLength(2));
      expect(link.calls, isNot(contains('qcCancel')));
      expect(find.byType(JellyfinSourceForm), findsNothing);
    });

    testWidgets('Quick Connect switched off says so', (tester) async {
      final link = FakeJellyfinLink()..quickConnectOff = true;
      await _openJellyfinForm(tester, link);
      await _enter(tester, 'jellyfin-address', 'http://jf.test:8096');
      await tester.tap(find.text(en.sourcesJellyfinModeQuickConnect));
      await settle(tester, 2);
      await _submit(tester);
      expect(
        find.byKey(const ValueKey('jellyfin-quick-connect-off')),
        findsOneWidget,
      );
    });

    testWidgets('cancelling a pending code cancels it at the core', (
      tester,
    ) async {
      final link = FakeJellyfinLink()..pollsUntilApproved = 100;
      await _openJellyfinForm(tester, link);
      await _enter(tester, 'jellyfin-address', 'http://jf.test:8096');
      await tester.tap(find.text(en.sourcesJellyfinModeQuickConnect));
      await settle(tester, 2);
      await _submit(tester);
      await tester.tap(find.text(en.commonCancel).last);
      await settle(tester, 4);
      expect(link.calls.last, 'qcCancel');
    });
  });

  group('signing in again (BUG-732)', () {
    Future<void> again(WidgetTester tester, FakeJellyfinLink link) async {
      setSurface(tester, const Size(1280, 900));
      final services = await demoServices(jellyfin: link);
      await tester.pumpWidget(testApp(services, section: Section.settings));
      await settle(tester);
      showEditSourceDialog(
        tester.element(find.byType(Scaffold).first),
        const ManagedSource(
          id: '42',
          type: SourceType.jellyfin,
          name: 'Home',
          address: 'http://jf.test:8096',
          username: 'anna',
          hasPassword: true,
        ),
      );
      await settle(tester, 4);
      expect(find.byKey(const ValueKey('jellyfin-password')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('jellyfin-relink')));
      await settle(tester, 4);
    }

    testWidgets('only the password is asked for', (tester) async {
      final link = FakeJellyfinLink();
      await again(tester, link);
      await _enter(tester, 'jellyfin-password', 'secret');
      await _submit(tester);
      expect(link.calls.take(2), [
        'signIn http://jf.test:8096 anna 6',
        'relink 42',
      ]);
      expect(find.byType(JellyfinSourceForm), findsNothing);
    });

    testWidgets('by Quick Connect; another server is refused', (tester) async {
      final link = FakeJellyfinLink()
        ..pollsUntilApproved = 1
        ..otherServer = true;
      await again(tester, link);
      await tester.tap(find.text(en.sourcesJellyfinModeQuickConnect));
      await settle(tester, 2);
      await _submit(tester);
      await tester.pump(const Duration(seconds: 2));
      await settle(tester, 8);
      expect(link.calls.skip(link.calls.length - 2), ['relink 42', 'qcCancel']);
      expect(find.text(en.sourcesRelinkOtherServer), findsOneWidget);
    });
  });

  test('a player session reports start, progress, Up Next and stop', () async {
    final link = FakeJellyfinLink();
    final r = JellyfinReporter(link)
      ..report('e1', 0)
      ..report('e1', 5000)
      ..report('e2', 0)
      ..close();
    await Future<void>.delayed(Duration.zero);
    expect(link.calls, [
      'report e1 0',
      'report e1 5000',
      'stopped e1 5000',
      'report e2 0',
      'stopped e2 0',
    ]);
    // Closing twice or without a link does nothing.
    r.close();
    JellyfinReporter(null)
      ..report('x', 1)
      ..close();
    expect(link.calls.length, 5);
  });

  test('a session reports every 10 s, a seek at once (SYNC-014)', () async {
    final link = FakeJellyfinLink();
    var now = DateTime(2026, 11, 19, 20);
    final r = JellyfinReporter(link, clock: () => now);
    // The player saves every second.
    for (var s = 0; s <= 25; s++) {
      r.report('e1', s * 1000);
      now = now.add(const Duration(seconds: 1));
      await Future<void>.delayed(Duration.zero);
    }
    // A seek forward goes out at once.
    r.report('e1', 600000);
    r.close();
    await Future<void>.delayed(Duration.zero);
    expect(link.calls, [
      'report e1 0',
      'report e1 10000',
      'report e1 20000',
      'report e1 600000',
      'stopped e1 600000',
    ]);
  });

  test('nothing goes after the stop, and all go in order (BUG-452)', () async {
    final link = _SlowLink();
    final r = JellyfinReporter(link)
      ..report('e1', 0)
      // While the server is still answering: only the last place waits.
      ..report('e1', 60000)
      ..report('e1', 120000)
      ..close()
      // The player saves its place once more as its page leaves.
      ..report('e1', 121000);
    expect(link.calls, ['report e1 0']);
    for (var i = 0; i < 3; i++) {
      link.answer();
      await Future<void>.delayed(Duration.zero);
    }
    r.close();
    expect(link.calls, [
      'report e1 0',
      'report e1 120000',
      'stopped e1 120000',
    ]);
  });

  test('a file of no server between two titles stops the first', () async {
    final link = FakeJellyfinLink();
    JellyfinReporter(link)
      ..report('e1', 5000)
      ..leave()
      ..report('e2', 0)
      ..close();
    await Future<void>.delayed(Duration.zero);
    expect(link.calls, [
      'report e1 5000',
      'stopped e1 5000',
      'report e2 0',
      'stopped e2 0',
    ]);
  });
}

/// A server that answers when told to.
class _SlowLink extends FakeJellyfinLink {
  Completer<void>? _open;

  void answer() => _open?.complete();

  @override
  Future<void> report(String itemId, int positionMs, {bool paused = false}) {
    unawaited(super.report(itemId, positionMs, paused: paused));
    return (_open = Completer<void>()).future;
  }

  @override
  Future<void> stopped(String itemId, int positionMs) {
    unawaited(super.stopped(itemId, positionMs));
    return (_open = Completer<void>()).future;
  }
}

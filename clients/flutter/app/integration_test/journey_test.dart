// SPDX-License-Identifier: MPL-2.0
//
// QA-004: the main journey, end to end. The real app (`main()`: the Rust
// core, its database, the network) starts on an empty profile and is
// clicked from onboarding to «Продолжить»: add a WebDAV server → scan →
// the film's page → play → stop → the film waits in «Продолжить». Only the
// player engine is a fake: no libmpv, no video output. It reads the start
// of the file it was given, so the way from the server to a player is real.
//
// Started by tools/qa/e2e/journey/run.sh, which brings the server up. The
// other files of this folder need a stand and are run by hand.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/main.dart' as app;
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/screens/onboarding_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_library/pa_library.dart' show LibraryItem;
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

// Defines, not the environment: a phone has none.
const _url = String.fromEnvironment('PA_E2E_WEBDAV_URL');
const _user = String.fromEnvironment('PA_E2E_WEBDAV_USER');
const _password = String.fromEnvironment('PA_E2E_WEBDAV_PASS');

const _film = 'Big Buck Bunny';
const _length = Duration(minutes: 10);
const _stop = Duration(minutes: 4);

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('from an empty profile to «Continue watching»', (t) async {
    expect(_url, isNotEmpty, reason: 'started by tools/qa/e2e/journey/run.sh');
    // The app sets its own (error_boundary.dart).
    final errorBuilder = ErrorWidget.builder;
    addTearDown(() => ErrorWidget.builder = errorBuilder);
    // The keyboard of the system stays out of it (BUG-432): GTK answers a
    // field that has just opened with its own empty text, now and then after
    // the text of the test is in.
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);

    // What the app knows about its sources, for a failure in CI.
    var state = () => '';

    Future<void> until(
      String what,
      FutureOr<bool> Function() done, {
      int seconds = 30,
    }) async {
      final clock = Stopwatch()..start();
      while (!await done()) {
        if (clock.elapsed.inSeconds > seconds) {
          final texts = find
              .byType(Text)
              .evaluate()
              .map((e) => (e.widget as Text).data)
              .nonNulls
              .take(40);
          fail(
            'no $what in $seconds s; on screen: ${texts.join(' | ')}${state()}',
          );
        }
        await t.pump();
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      await t.pump();
    }

    Future<void> see(Finder f, {int seconds = 30}) =>
        until('$f', () => f.evaluate().isNotEmpty, seconds: seconds);

    Future<void> tap(Finder f, {bool covered = false}) async {
      await see(f);
      await t.ensureVisible(f.first);
      // The page may still slide in.
      await t.pump(const Duration(milliseconds: 500));
      await t.tap(f.first, warnIfMissed: !covered);
      await t.pump(const Duration(milliseconds: 500));
    }

    Finder key(String k) => find.byKey(ValueKey(k));
    AppLocalizations l() =>
        AppLocalizations.of(t.element(find.byType(Scaffold).first));

    final engines = <FakePlayerEngine>[];
    app.debugPlayerEngineFactory = ({bool video = true}) {
      final engine = FakePlayerEngine(loadedDuration: _length);
      if (video) engines.add(engine);
      return engine;
    };

    // The first start.
    unawaited(app.main(const []));
    await see(find.byType(OnboardingScreen), seconds: 90);
    final AppServices services = Services.read(
      t.element(find.byType(MaterialApp).first),
    );
    expect(services.sources, isEmpty, reason: 'the profile is not empty');
    state = () {
      final p = services.scanProgress;
      final s = services.managedSources.map((s) {
        final i = s.status;
        return '${s.type.name} online=${i.online} '
            'user=${s.username} password=${s.hasPassword} '
            'scan=${i.lastScanStartedAt}…${i.lastScanFinishedAt} '
            'error=${i.lastError}';
      });
      return '\nscan: ${p?.phase.name} found=${p?.filesFound} '
          'error=${p?.error}\nsources: ${s.join('; ')}';
    };

    // The server, by its address.
    await tap(key('onboarding-next'));
    await tap(key('onboarding-address'));
    await tap(key('source-place-network'));
    await tap(key('source-kind-webdav'));
    await see(key('source-url'));
    const form = {
      'source-url': _url,
      'source-user': _user,
      'source-password': _password,
    };
    for (final MapEntry(key: field, value: text) in form.entries) {
      await t.enterText(key(field), text);
      await t.pump();
    }
    // Every field still holds its text when the form is sent.
    for (final MapEntry(key: field, value: text) in form.entries) {
      final editable = find.descendant(
        of: key(field),
        matching: find.byType(EditableText),
      );
      expect(
        t.widget<EditableText>(editable).controller.text,
        text,
        reason: field,
      );
    }
    await tap(key('source-submit'));
    await until('added source', () => services.sources.isNotEmpty);

    // The scan finds the film; onboarding ends on Home.
    // Not `scanProgress.isDone` alone: it may still be that of a scan before
    // the server was added.
    LibraryItem? film;
    await until('film from the scan', () async {
      film = (await services.library.movies().first)
          .where((m) => m.title == _film)
          .firstOrNull;
      return film != null && !services.scanning;
    }, seconds: 120);
    await tap(key('onboarding-next'));
    await tap(find.text(l().onboardingOpenHome));
    await see(find.byType(AppShell));

    // Films → the film's page → play.
    t.state<AppShellState>(find.byType(AppShell)).select(Section.movies);
    await t.pump(const Duration(milliseconds: 500));
    // The card takes the tap for its title.
    await tap(find.text(_film), covered: true);
    await see(find.byType(MovieDetailScreen));
    await tap(find.byKey(detailPlayKey));
    await see(find.byType(PlayerScreen));
    await until(
      'opened file',
      () => engines.lastOrNull?.uris.isNotEmpty == true,
    );
    final engine = engines.last;

    // What the engine was given is the file on the server.
    final client = HttpClient();
    final request = await client.getUrl(Uri.parse(engine.uris.first));
    request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-15');
    final response = await request.close();
    final start = await response.expand((b) => b).take(16).toList();
    client.close(force: true);
    expect(response.statusCode, HttpStatus.partialContent);
    expect(String.fromCharCodes(start.sublist(4, 8)), 'ftyp');

    // Watched to the fourth minute, then closed.
    await engine.seek(_stop);
    await t.pump(const Duration(seconds: 1));
    await t.state<NavigatorState>(find.byType(Navigator).last).maybePop();
    await until(
      'closed player',
      () => find.byType(PlayerScreen).evaluate().isEmpty,
    );
    await until(
      'saved position',
      () async =>
          (await services.library.progress(film!.id))?.positionMs ==
          _stop.inMilliseconds,
    );

    // It waits on Home.
    final navigator = Navigator.of(t.element(find.byType(MovieDetailScreen)));
    navigator.pop();
    await t.pump(const Duration(milliseconds: 500));
    t.state<AppShellState>(find.byType(AppShell)).select(Section.home);
    await see(key('continue-${film!.id}'));
  });
}

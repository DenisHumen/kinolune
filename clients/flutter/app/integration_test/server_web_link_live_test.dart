// SPDX-License-Identifier: MPL-2.0
//
// SRV-026 live: the server was installed with one command and set up in a
// browser (tools/qa/srv026_live.sh, which also runs this). The REAL app
// (`main()`: Rust core, mDNS, the network) starts on an empty profile on the
// same network, finds the server by itself, signs in with the account made
// in the browser and shows its library. Every step leaves a screenshot of
// the compositor (`grim`, headless sway). Not for CI. Environment:
//   PA_SRV026_OUT    where screenshots go
// The app's data dirs (XDG_*) must point at an empty directory.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:kinolune/main.dart' as app;
import 'package:kinolune/screens/onboarding_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:material_ui/material_ui.dart';

final _env = Platform.environment;
final _out = _env['PA_SRV026_OUT'] ?? 'build/srv026';

void _log(String line) {
  // ignore: avoid_print
  print('SRV026 $line');
}

Finder _keyPrefix(String prefix) => find.byWidgetPredicate((w) {
  final k = w.key;
  return k is ValueKey<String> && k.value.startsWith(prefix);
});

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets(
    'live: the server set up in a browser is found, signed in to, watched',
    (tester) async {
      Directory(_out).createSync(recursive: true);
      var n = 0;

      Future<void> idle([int ms = 400]) async {
        final end = DateTime.now().add(Duration(milliseconds: ms));
        while (DateTime.now().isBefore(end)) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      Future<void> shot(String name) async {
        await idle(700);
        final file = '$_out/app-${(++n).toString().padLeft(2, '0')}-$name.png';
        final r = await Process.run('grim', [file]);
        _log('SHOT $file ${r.exitCode == 0 ? 'ok' : r.stderr}');
      }

      Future<void> waitFor(Finder f, String what, {int secs = 30}) async {
        final end = DateTime.now().add(Duration(seconds: secs));
        while (f.evaluate().isEmpty) {
          if (DateTime.now().isAfter(end)) {
            await shot('timeout-${what.replaceAll(' ', '-')}');
            fail('timed out waiting for $what');
          }
          await tester.pump(const Duration(milliseconds: 100));
        }
        _log('OK $what');
      }

      Future<void> tap(Finder f) async {
        await tester.ensureVisible(f.first);
        await idle(200);
        await tester.tap(f.first);
        await idle(500);
      }

      Future<void> tapKey(String key) => tap(find.byKey(ValueKey(key)));

      Future<void> type(String key, String text) async {
        final f = find.byKey(ValueKey(key));
        await tester.ensureVisible(f);
        await tester.enterText(f, text);
        await idle(150);
      }

      // main() puts in its own error widget; the test binding checks that
      // it is back afterwards.
      final errorBuilder = ErrorWidget.builder;
      addTearDown(() => ErrorWidget.builder = errorBuilder);
      unawaited(app.main(const []));
      await waitFor(find.byType(OnboardingScreen), 'onboarding', secs: 90);
      await shot('first-run');
      await tapKey('onboarding-next');

      // 1. Found on the network by itself; it is set up already.
      await waitFor(_keyPrefix('found-server-add-'), 'server found', secs: 60);
      await shot('server-found');
      await tap(_keyPrefix('found-server-add-'));

      // 2. The account from the browser.
      await waitFor(find.byKey(const ValueKey('kinolune-user')), 'sign-in');
      await type('kinolune-user', 'Anna');
      await type('kinolune-password', 'a long home password');
      await shot('sign-in');
      final context = tester.element(
        find.byKey(const ValueKey('kinolune-user')),
      );
      final services = Services.read(context);
      await tapKey('kinolune-submit');
      await idle(3000);
      await shot('added');
      await tapKey('onboarding-next');
      for (var i = 0; i < 6 && find.byType(AppShell).evaluate().isEmpty; i++) {
        await idle(1500);
        final next = find.byKey(const ValueKey('onboarding-next'));
        if (next.evaluate().isNotEmpty) await tap(next);
      }

      // The library: the server is a source and its files are in it.
      await waitFor(find.byType(AppShell), 'shell', secs: 60);
      final source = services.managedSources
          .where((s) => s.type == SourceType.kinolune)
          .firstOrNull;
      expect(source, isNotNull, reason: 'the server is a source');
      _log('OK source ${source!.address}');
      final libEnd = DateTime.now().add(const Duration(seconds: 180));
      while (true) {
        final movies = await services.library.movies().first;
        final shows = await services.library.shows().first;
        if (movies.isNotEmpty && shows.isNotEmpty) {
          _log(
            'OK library movies=${movies.map((m) => m.title).join('|')} '
            'shows=${shows.map((s) => s.title).join('|')}',
          );
          break;
        }
        if (DateTime.now().isAfter(libEnd)) {
          await shot('timeout-library');
          fail('the library stayed empty');
        }
        await idle(1000);
      }
      await idle(3000);
      await shot('home');
      final shell = tester.state<AppShellState>(find.byType(AppShell));
      shell.select(Section.movies);
      await idle(2500);
      await shot('movies');
      shell.select(Section.shows);
      await idle(2500);
      await shot('shows');

      _log('DONE');
    },
  );
}

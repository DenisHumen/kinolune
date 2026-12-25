// SPDX-License-Identifier: MPL-2.0
//
// SRV-021 live: the REAL app (`main()`: Rust core, mDNS, the network)
// starts on an empty profile next to a real Kinolune server that has no
// owner yet (`alpha-media` in a container on the same network), finds it
// by itself, runs the setup — owner with the server's setup code, two
// folders, the scan with live progress — and shows the server's library
// with the same screens as every other source; then «Настройки →
// Сервер». Every step leaves a screenshot of the compositor (`grim`, the
// app runs under headless sway: Wayland, not X11).
//
// Not for CI: run through tools/qa/srv021_live.sh, which starts the
// server and the compositor. Environment:
//   PA_SRV021_CODE   the server's one-time setup code
//   PA_SRV021_OUT    where screenshots go
// The app's data dirs (XDG_*) must point at an empty directory.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:kinolune/main.dart' as app;
import 'package:kinolune/screens/onboarding_screen.dart';
import 'package:kinolune/screens/server_manage_screen.dart';
import 'package:kinolune/screens/server_setup_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:material_ui/material_ui.dart';

final _env = Platform.environment;
final _code = _env['PA_SRV021_CODE'] ?? '';
final _out = _env['PA_SRV021_OUT'] ?? 'build/srv021';

void _log(String line) {
  // ignore: avoid_print
  print('SRV021 $line');
}

Finder _keyPrefix(String prefix) => find.byWidgetPredicate((w) {
  final k = w.key;
  return k is ValueKey<String> && k.value.startsWith(prefix);
});

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('live: find a new server, set it up, see its library', (
    tester,
  ) async {
    expect(_code, isNotEmpty, reason: 'PA_SRV021_CODE is not set');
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
      final file = '$_out/${(++n).toString().padLeft(2, '0')}-$name.png';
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

    // 1. Found on the network by itself (mDNS TXT setup=1).
    await waitFor(_keyPrefix('found-server-setup-'), 'server found', secs: 60);
    await shot('server-found');
    await tap(_keyPrefix('found-server-setup-'));
    await waitFor(find.byKey(const ValueKey('server-owner-name')), 'owner');
    await shot('owner-step');

    // 2. The owner; this device is signed in at once.
    await type('server-owner-name', 'Denys');
    await type('server-owner-password', 'a long home password');
    await type('server-owner-repeat', 'a long home password');
    // DSN-054: the code of the server is a step of its own.
    await tapKey('server-owner-next');
    await waitFor(find.byKey(const ValueKey('server-owner-code')), 'code');
    await type('server-owner-code', _code);
    await shot('owner-filled');
    await tapKey('server-owner-submit');
    await waitFor(
      find.byKey(const ValueKey('server-folder-/media')),
      'folders',
      secs: 60,
    );
    await shot('folders-roots');

    // 3. Two folders, a type each.
    await tapKey('server-folder-/media');
    await waitFor(
      find.byKey(const ValueKey('server-folder-/media/Movies')),
      'media listing',
    );
    await shot('folders-media');
    await tapKey('server-folder-/media/Movies');
    await waitFor(find.byKey(const ValueKey('server-folder-add')), 'movies');
    // LIB-031: no question; the type is an optional hint.
    await tapKey('server-folder-add');
    await waitFor(
      find.byKey(const ValueKey('server-chosen-/media/Movies')),
      'chosen',
    );
    await tapKey('server-chosen-kind-/media/Movies');
    await waitFor(find.byKey(const ValueKey('server-kind-movies')), 'kinds');
    await shot('folder-kind');
    await tapKey('server-kind-movies');
    await tapKey('server-folder-up');
    await waitFor(
      find.byKey(const ValueKey('server-folder-/media/Shows')),
      'media again',
    );
    await tapKey('server-folder-/media/Shows');
    await waitFor(find.byKey(const ValueKey('server-folder-add')), 'shows');
    await tapKey('server-folder-add');
    await waitFor(
      find.byKey(const ValueKey('server-chosen-/media/Shows')),
      'chosen 2',
    );
    await shot('folders-chosen');

    // 4. The scan, live over the event stream.
    await tapKey('server-folders-next');
    await idle(1500);
    await shot('scan-running');
    final context = tester.element(find.byType(ServerSetupScreen));
    final services = Services.read(context);
    final done = find.byWidgetPredicate(
      (w) =>
          w is Text &&
          w.data != null &&
          w.data!.isNotEmpty &&
          const {'Готово', 'Done'}.contains(w.data),
    );
    final end = DateTime.now().add(const Duration(seconds: 180));
    while (done.evaluate().length < 2) {
      if (DateTime.now().isAfter(end)) {
        await shot('timeout-scan');
        fail('the server scan did not end');
      }
      await tester.pump(const Duration(milliseconds: 200));
    }
    _log('OK scan done');
    await shot('scan-done');
    await tapKey('server-setup-open-library');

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

    // «Настройки → Сервер»: the session of the setup, no second sign-in.
    shell.select(Section.settings);
    await idle(1500);
    await waitFor(
      find.byKey(ValueKey('settings-server-${source.id}')),
      'settings server',
    );
    await tapKey('settings-server-${source.id}');
    await waitFor(find.byType(ServerManageScreen), 'server screen');
    await waitFor(_keyPrefix('server-library-more-'), 'server libraries');
    await shot('settings-server');
    _log('DONE');
  });
}

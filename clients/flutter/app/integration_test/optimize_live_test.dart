// SPDX-License-Identifier: MPL-2.0
//
// SRV-012 live: the REAL app (`main()`: Rust core, mDNS, the network)
// next to a real Kinolune server with our FFmpeg (`alpha-media` in a
// container on the same network). The app sets the server up (owner,
// the Movies folder, scan), opens the film, «Скачать» → «Как скачать?» →
// «Оптимизировать · 4 Мбит/с»; the server transcodes it in a job, the app
// shows «Сервер готовит копию», then downloads the MP4 into its offline
// folder. Every step leaves a screenshot of the compositor (`grim`, the
// app runs under headless sway: Wayland, not X11).
//
// Not for CI: run through tools/qa/srv012_live.sh. Environment:
//   PA_SRV012_CODE   the server's one-time setup code
//   PA_SRV012_OUT    where screenshots go
// The app's data dirs (XDG_*) must point at an empty directory.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:kinolune/main.dart' as app;
import 'package:kinolune/offline/offline_downloads.dart';
import 'package:kinolune/screens/downloads_screen.dart';
import 'package:kinolune/screens/onboarding_screen.dart';
import 'package:kinolune/screens/server_setup_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

final _env = Platform.environment;
final _code = _env['PA_SRV012_CODE'] ?? '';
final _out = _env['PA_SRV012_OUT'] ?? 'build/srv012';

void _log(String line) {
  // ignore: avoid_print
  print('SRV012 $line');
}

Finder _keyPrefix(String prefix) => find.byWidgetPredicate((w) {
  final k = w.key;
  return k is ValueKey<String> && k.value.startsWith(prefix);
});

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('live: optimize a server film for download', (tester) async {
    expect(_code, isNotEmpty, reason: 'PA_SRV012_CODE is not set');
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

    final errorBuilder = ErrorWidget.builder;
    addTearDown(() => ErrorWidget.builder = errorBuilder);
    unawaited(app.main(const []));
    await waitFor(find.byType(OnboardingScreen), 'onboarding', secs: 90);
    await tapKey('onboarding-next');

    // Set the server up: owner, the Movies folder, scan.
    await waitFor(_keyPrefix('found-server-setup-'), 'server found', secs: 60);
    await tap(_keyPrefix('found-server-setup-'));
    await waitFor(find.byKey(const ValueKey('server-owner-name')), 'owner');
    await type('server-owner-name', 'Denys');
    await type('server-owner-password', 'a long home password');
    await type('server-owner-repeat', 'a long home password');
    // DSN-054: the code of the server is a step of its own.
    await tapKey('server-owner-next');
    await waitFor(find.byKey(const ValueKey('server-owner-code')), 'code');
    await type('server-owner-code', _code);
    await tapKey('server-owner-submit');
    await waitFor(
      find.byKey(const ValueKey('server-folder-/media')),
      'folders',
      secs: 60,
    );
    await tapKey('server-folder-/media');
    await waitFor(
      find.byKey(const ValueKey('server-folder-/media/Movies')),
      'media listing',
    );
    await tapKey('server-folder-/media/Movies');
    await waitFor(find.byKey(const ValueKey('server-folder-add')), 'movies');
    await tapKey('server-folder-add');
    await waitFor(
      find.byKey(const ValueKey('server-chosen-/media/Movies')),
      'chosen',
    );
    await tapKey('server-folders-next');
    final context = tester.element(find.byType(ServerSetupScreen));
    final services = Services.read(context);
    final done = find.byWidgetPredicate(
      (w) =>
          w is Text &&
          w.data != null &&
          const {'Готово', 'Done'}.contains(w.data),
    );
    await waitFor(done, 'scan done', secs: 180);
    await tapKey('server-setup-open-library');
    await waitFor(find.byType(AppShell), 'shell', secs: 60);

    // The film in the app's library.
    final libEnd = DateTime.now().add(const Duration(seconds: 180));
    while ((await services.library.movies().first).isEmpty) {
      if (DateTime.now().isAfter(libEnd)) {
        await shot('timeout-library');
        fail('the library stayed empty');
      }
      await idle(1000);
    }
    final movie = (await services.library.movies().first).first;
    _log('OK movie ${movie.title} ${movie.id}');
    final shell = tester.state<AppShellState>(find.byType(AppShell));
    shell.select(Section.movies);
    await idle(2500);
    await tap(find.text(movie.title));
    await waitFor(find.byKey(const ValueKey('offline-button')), 'movie page');
    await shot('movie');

    // «Скачать» → the sheet of a server title.
    await tapKey('offline-button');
    await waitFor(
      find.byKey(const ValueKey('offline-quality-sheet')),
      'quality sheet',
    );
    await shot('quality-sheet');
    await tapKey('offline-quality-4000');

    // The server prepares the copy, then the app downloads it.
    final offline = services.offline!;
    final end = DateTime.now().add(const Duration(seconds: 300));
    var preparingShot = false;
    while (true) {
      final d = offline.stateOf(movie.id);
      if (d != null && d.preparing != null && !preparingShot) {
        preparingShot = true;
        _log('OK preparing ${d.preparing}');
        await shot('server-preparing');
      }
      if (d?.state == OfflineState.done) break;
      if (d?.state == OfflineState.failed) {
        await shot('failed');
        fail('the download failed: ${d?.error}');
      }
      if (DateTime.now().isAfter(end)) {
        await shot('timeout-download');
        fail('the download did not finish: $d');
      }
      await idle(250);
    }
    _log('OK downloaded');
    await shot('downloaded');
    final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
    unawaited(
      nav.push(
        MaterialPageRoute<void>(builder: (_) => const DownloadsScreen()),
      ),
    );
    await idle(2000);
    await shot('downloads');
    _log('DONE');
  });
}

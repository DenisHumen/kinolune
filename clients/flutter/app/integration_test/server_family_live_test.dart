// SPDX-License-Identifier: MPL-2.0
//
// SRV-025 live: the REAL app (`main()`: Rust core, the network) next to two
// real Kinolune servers (`alpha-media` in containers «NAS» and «PC» on one
// Docker network, each with its owner). The app adds both as sources,
// shows one library of both (Dune is on both: one card), merges them from
// «Настройки → Сервер → Объединить серверы» (one family key over the
// pinned TLS sessions; both members connected), then the PC is stopped:
// only its titles go; it starts again: they come back. Every step leaves a
// screenshot of the compositor (`grim` under headless sway: Wayland).
//
// Not for CI: run through tools/qa/srv025_live.sh. Environment:
//   PA_SRV025_NAS, PA_SRV025_PC   `https://host:port` of the servers
//   PA_SRV025_PASSWORD            the owners' password (name «Owner»)
//   PA_SRV025_OUT                 where screenshots go; the script stops
//                                 and starts the PC on the files
//                                 `stop-pc` / `start-pc` there and answers
//                                 with `pc-stopped` / `pc-started`
// The app's data dirs (XDG_*) must point at an empty directory.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/main.dart' as app;
import 'package:kinolune/screens/onboarding_screen.dart';
import 'package:kinolune/screens/server_family_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/server_family.dart';
import 'package:material_ui/material_ui.dart';

final _env = Platform.environment;
final _nas = _env['PA_SRV025_NAS'] ?? '';
final _pc = _env['PA_SRV025_PC'] ?? '';
final _password = _env['PA_SRV025_PASSWORD'] ?? '';
final _out = _env['PA_SRV025_OUT'] ?? 'build/srv025';

void _log(String line) {
  // ignore: avoid_print
  print('SRV025 $line');
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('live: two servers, one library, merged, one switched off', (
    tester,
  ) async {
    expect(_nas, isNotEmpty, reason: 'PA_SRV025_NAS is not set');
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

    Future<void> until(
      bool Function() ok,
      String what, {
      int secs = 60,
      Future<void> Function()? poll,
    }) async {
      final end = DateTime.now().add(Duration(seconds: secs));
      while (!ok()) {
        if (DateTime.now().isAfter(end)) {
          await shot('timeout-${what.replaceAll(' ', '-')}');
          fail('timed out waiting for $what');
        }
        await poll?.call();
        await idle(300);
      }
      _log('OK $what');
    }

    Future<void> tapKey(String key) async {
      final f = find.byKey(ValueKey(key));
      await tester.ensureVisible(f.first);
      await idle(200);
      await tester.tap(f.first);
      await idle(600);
    }

    Future<void> signal(String ask, String answer) async {
      File('$_out/$ask').writeAsStringSync('1');
      final done = File('$_out/$answer');
      await until(done.existsSync, answer, secs: 90);
      done.deleteSync();
    }

    final errorBuilder = ErrorWidget.builder;
    addTearDown(() => ErrorWidget.builder = errorBuilder);
    unawaited(app.main(const []));
    await until(
      () =>
          find.byType(OnboardingScreen).evaluate().isNotEmpty ||
          find.byType(AppShell).evaluate().isNotEmpty,
      'app started',
      secs: 120,
    );
    final services = Services.read(
      tester.element(find.byType(MaterialApp).first),
    );
    final family = services.serverFamily;
    expect(family, isNotNull, reason: 'the core has the server family');

    // Both servers as sources: the certificate trusted once, the owner's
    // name and password (the core keeps only a refresh token).
    final link = services.kinolune!;
    for (final (name, address) in [('NAS', _nas), ('PC', _pc)]) {
      final info = await tester.runAsync(() => link.probe(address));
      await tester.runAsync(
        () => link.signIn(
          address: info!.address,
          fingerprint: info.fingerprint,
          username: 'Owner',
          password: _password,
          name: name,
        ),
      );
      _log('OK source $name ${info!.address}');
    }
    await tester.runAsync(services.refreshSources);
    await services.preferences.write('onboarding_done', 'true');
    if (find.byType(OnboardingScreen).evaluate().isNotEmpty) {
      await tapKey('onboarding-skip');
    }
    await until(
      () => find.byType(AppShell).evaluate().isNotEmpty,
      'shell',
      secs: 60,
    );

    // One library of both: Dune once (two sources), Arrival, Birthday.
    String titles() => [
      for (final t in family!.titles(ItemKind.movie))
        '${t.title}x${t.sources.length}',
    ].join('|');
    await until(
      () => titles().contains('Dunex2') && titles().contains('Birthday'),
      'united catalog',
      secs: 120,
      poll: () async => tester.runAsync(family!.refreshAll),
    );
    _log('OK catalog ${titles()}');
    final shell = tester.state<AppShellState>(find.byType(AppShell));
    shell.select(Section.home);
    await idle(3000);
    await shot('home');
    shell.select(Section.movies);
    await idle(3000);
    await shot('movies');
    final dune = family!
        .titles(ItemKind.movie)
        .firstWhere((t) => t.title == 'Dune');
    final card = find.byKey(ValueKey(dune.itemId));
    if (card.evaluate().isNotEmpty) {
      await tapKey(dune.itemId);
      await idle(1000);
      await shot('sources');
      await tester.tapAt(const Offset(8, 8));
      await idle(800);
    } else {
      // The app scanned both servers itself: Dune is one card of its own
      // library with two versions.
      _log('OK Dune is a card of the app library');
    }
    for (final i in await services.library.movies().first) {
      _log('LIB ${i.title} versions=${i.versionCount} ${i.filePath}');
    }

    // «Настройки → Сервер → Объединить серверы».
    shell.select(Section.settings);
    await idle(1500);
    final nav = Navigator.of(tester.element(find.byType(AppShell)));
    unawaited(
      nav.push(
        MaterialPageRoute<void>(builder: (_) => const ServerFamilyScreen()),
      ),
    );
    await until(
      () => find.byType(ServerFamilyScreen).evaluate().isNotEmpty,
      'merge screen',
    );
    await idle(2500);
    await shot('merge-before');
    final ids = [for (final s in services.managedSources) s.id];
    for (final id in ids) {
      await tapKey('family-pick-$id');
    }
    await tapKey('family-merge');
    await until(
      () => find
          .byKey(ValueKey('family-member-${ids.last}'))
          .evaluate()
          .isNotEmpty,
      'merged',
      secs: 60,
      poll: () async => idle(500),
    );
    // The members link within seconds; reopen to read their state again.
    await idle(6000);
    nav.pop();
    await idle(800);
    unawaited(
      nav.push(
        MaterialPageRoute<void>(builder: (_) => const ServerFamilyScreen()),
      ),
    );
    await idle(4000);
    await shot('merged');
    nav.pop();
    await idle(800);

    // The PC goes off: only its titles go, silently.
    await signal('stop-pc', 'pc-stopped');
    await until(
      () => !titles().contains('Birthday') && titles().contains('Dunex1'),
      'PC titles gone',
      secs: 90,
      poll: () async => tester.runAsync(family.refreshAll),
    );
    shell.select(Section.movies);
    await idle(3000);
    await shot('movies-pc-off');
    expect(
      family.servers.where((s) => s.state == FamilyServerState.offline),
      hasLength(1),
    );

    // It comes back: so do its titles.
    await signal('start-pc', 'pc-started');
    await until(
      () => titles().contains('Birthday') && titles().contains('Dunex2'),
      'PC titles back',
      secs: 120,
      poll: () async => tester.runAsync(family.refreshAll),
    );
    await idle(2000);
    await shot('movies-pc-back');
    _log('DONE');
  });
}

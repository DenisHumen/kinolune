// SPDX-License-Identifier: MPL-2.0
//
// SYNC-023 live: two REAL apps (`main()`: Rust core, the network) that
// cannot reach each other, only the user's own Kinolune server. Both add
// the server as a source and turn sync on through it. One plays the part
// of the TV: it saves a place in Dune, then reports a playing position
// every second (the reports are made here, no video is decoded). The other
// is the phone: the card of «Продолжить просмотр», the banner and the page
// of the film must follow. Screenshots with `grim` (headless sway).
//
// Not for CI: run through tools/qa/sync023_live.sh. Environment:
//   PA_SYNC023_ROLE       player | viewer
//   PA_SYNC023_SERVER     `https://host:port`
//   PA_SYNC023_PASSWORD   the owner's password (name «Owner»)
//   PA_SYNC023_OUT        shared folder: screenshots, signals, results

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/main.dart' as app;
import 'package:kinolune/screens/onboarding_screen.dart';
import 'package:kinolune/screens/routes.dart';
import 'package:kinolune/screens/server_sync_section.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:material_ui/material_ui.dart';

final _env = Platform.environment;
final _role = _env['PA_SYNC023_ROLE'] ?? '';
final _server = _env['PA_SYNC023_SERVER'] ?? '';
final _password = _env['PA_SYNC023_PASSWORD'] ?? '';
final _out = _env['PA_SYNC023_OUT'] ?? 'build/sync023';

const _duration = 6000000;

void _log(String line) {
  // ignore: avoid_print
  print('SYNC023 $_role $line');
}

int _now() => DateTime.now().millisecondsSinceEpoch;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  tearDownAll(() async {
    // The script waits for this file: the built app does not exit itself.
    final ok = binding.failureMethodsDetails.isEmpty;
    File('$_out/$_role.result').writeAsStringSync(ok ? 'passed' : 'failed');
  });

  testWidgets('live: $_role', timeout: const Timeout(Duration(minutes: 8)), (
    tester,
  ) async {
    var n = 0;
    Future<void> idle([int ms = 400]) async {
      final end = _now() + ms;
      while (_now() < end) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> shot(String name) async {
      final file = '$_out/$_role-${++n}-$name.png';
      final r = await Process.run('grim', [file]);
      _log('SHOT $name ${r.exitCode == 0 ? 'ok' : r.stderr}');
    }

    Future<void> until(
      FutureOr<bool> Function() ok,
      String what, {
      int secs = 90,
    }) async {
      final start = _now();
      while (!await ok()) {
        if (_now() - start > secs * 1000) {
          await shot('timeout');
          fail('timed out waiting for $what');
        }
        await idle(100);
      }
      _log('OK $what after ${_now() - start} ms');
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
    final sync = services.sync;
    final info = await services.kinolune!.probe(_server);
    final source = await services.kinolune!.signIn(
      address: info.address,
      fingerprint: info.fingerprint,
      username: 'Owner',
      password: _password,
      name: 'NAS',
    );
    await services.addedMediaServer(source);
    unawaited(services.scan(sourceId: source.id));
    if (find.byType(OnboardingScreen).evaluate().isNotEmpty) {
      await tester.tap(find.byKey(const ValueKey('onboarding-skip')));
    }
    await until(() => find.byType(AppShell).evaluate().isNotEmpty, 'shell');
    LibraryItem? dune;
    final movies = services.library.movies().listen((list) {
      _log('LIB ${[for (final m in list) '${m.title}/${m.year}/${m.id}']}');
      dune = list.where((m) => m.title == 'Dune').firstOrNull ?? dune;
    });
    addTearDown(movies.cancel);
    await until(() => dune != null, 'Dune in the library', secs: 120);
    final id = dune!.id;

    // The section's own path: the owner's session, an invitation, the core.
    final session = await services.serverSetup!.signIn(
      address: info.address,
      fingerprint: info.fingerprint,
      name: 'Owner',
      password: _password,
    );
    await connectServerSync(sync, session, fingerprint: info.fingerprint);
    await until(
      () => sync.devices().any(
        (d) => d.kind == SyncDeviceKind.server && d.online,
      ),
      'server online in the family',
    );
    File('$_out/$_role.ready').writeAsStringSync('1');
    final other = _role == 'player' ? 'viewer' : 'player';
    await until(
      File('$_out/$other.ready').existsSync,
      '$other ready',
      secs: 240,
    );

    if (_role == 'player') {
      await services.library.saveProgress(
        Progress(
          itemId: id,
          positionMs: 600000,
          durationMs: _duration,
          updatedAt: DateTime.now(),
        ),
      );
      File('$_out/saved').writeAsStringSync('${_now()}');
      await until(File('$_out/mark-seen').existsSync, 'viewer saw the mark');
      await sync.startPlaying(id);
      final start = _now();
      File('$_out/start').writeAsStringSync('$start');
      while (!File('$_out/enough').existsSync() && _now() - start < 90000) {
        await sync.heartbeat(
          id,
          positionMs: 600000 + _now() - start,
          durationMs: _duration,
          state: SyncPlayState.playing,
        );
        await idle(1000);
      }
      await sync.heartbeat(
        id,
        positionMs: 600000 + _now() - start,
        durationMs: _duration,
        state: SyncPlayState.stopped,
      );
      await idle(3000);
      return;
    }

    // The viewer: first the saved mark, through the server only.
    final card = find.byKey(ValueKey('continue-$id'));
    await until(() => card.evaluate().isNotEmpty, 'the card of Dune');
    final saved = int.parse(File('$_out/saved').readAsStringSync());
    _log('RESULT the saved mark became a card ${_now() - saved} ms later');
    await shot('mark');
    File('$_out/mark-seen').writeAsStringSync('1');

    double shown() => tester
        .widget<LandscapeCard>(
          find.descendant(of: card, matching: find.byType(LandscapeCard)),
        )
        .progress!;
    await until(File('$_out/start').existsSync, 'playing');
    final start = int.parse(File('$_out/start').readAsStringSync());
    await until(() => shown() * _duration > 600500, 'the card moves');
    _log('RESULT the bar first moved ${_now() - start} ms after the start');
    final seen = <double>{};
    var worst = 0;
    final end = _now() + 15000;
    while (_now() < end) {
      seen.add(shown());
      final behind = (600000 + _now() - start) - (shown() * _duration).round();
      if (behind > worst) worst = behind;
      await idle(100);
    }
    _log(
      'RESULT 15 s: ${seen.length} places of the bar, at most $worst ms late',
    );
    await shot('home-live');
    expect(seen.length, greaterThanOrEqualTo(13));
    expect(worst, lessThanOrEqualTo(2000));

    openItem(tester.element(find.byType(AppShell)), dune!);
    await idle(2500);
    String label() => [
      for (final t in tester.widgetList<Text>(find.byType(Text)))
        if (RegExp(r'\d\d:\d\d').hasMatch(t.data ?? '')) t.data!,
    ].join(' | ');
    final before = label();
    await shot('movie-live');
    await idle(2500);
    _log('RESULT the page: «$before» → «${label()}»');
    expect(label(), isNot(before));
    File('$_out/enough').writeAsStringSync('1');
    await idle(4000);
    final stopped = label();
    await idle(3000);
    expect(label(), stopped, reason: 'the page stands once it stopped there');
    _log('DONE');
  });
}

// SPDX-License-Identifier: MPL-2.0
//
// QA-016, SMB pass (PA_E2E_SMB_REAL=1): what a user of a home NAS runs
// into besides the happy path — a wrong password in the SMB sign-in, the
// NAS going away (the stand's Samba container stopped) and coming back
// (started again): the source shows it is offline, playback says why, and
// after the restart the same source checks, plays and rescans again
// without being re-added.
//
// The stand is stopped and started by run.sh on the host: the test writes
// `stand.request` (`stop` or `start`) into PA_E2E_OUT and waits for
// `stand.<cmd>.done`.

part of 'live_test.dart';

final _smbReal = (_env['PA_E2E_SMB_REAL'] ?? '') == '1';

/// Asks run.sh to stop or start the stand; true when it did.
Future<bool> _stand(_Driver t, String cmd) async {
  final done = File('$_out/stand.$cmd.done');
  if (done.existsSync()) done.deleteSync();
  File('$_out/stand.request').writeAsStringSync(cmd);
  return t.waitUntil(done.existsSync, secs: 90);
}

/// The visible texts under [of], joined.
String _textsUnder(Finder of) => [
  for (final e
      in find.descendant(of: of, matching: find.byType(RichText)).evaluate())
    (e.widget as RichText).text.toPlainText().trim(),
].where((s) => s.isNotEmpty).join(' | ');

Future<void> _runSmbReal(_Driver t) async {
  final tester = t.tester;

  Future<void> openSources() async {
    await t.goTo(Section.settings);
    final ctx = tester.element(find.byType(Scaffold).last);
    unawaited(
      Navigator.of(ctx)
          .push(MaterialPageRoute<void>(builder: (_) => const SourcesScreen())),
    );
    await t.waitFor(find.byType(SourcesScreen), 'sources screen');
    await t.idle(2500);
  }

  Future<void> closeDialogs() async {
    for (var k = 0; k < 4; k++) {
      await t.key(LogicalKeyboardKey.escape);
      await t.idle(400);
    }
  }

  await t.step('smb: wrong password message', () async {
    await openSources();
    await t.tap(find.text(t.l10n.addSourceTitle));
    await t.idle(1000);
    await t.tap(find.byKey(const ValueKey('source-place-network')));
    await t.idle(800);
    await t.tap(find.byKey(const ValueKey('source-kind-smb')));
    await t.idle(1500);
    final server = find.byKey(const ValueKey('smb-server'));
    if (server.evaluate().isNotEmpty) {
      await t.type(server, _host);
      await t.tap(find.byKey(const ValueKey('smb-next')));
    }
    await t.waitFor(find.byKey(const ValueKey('smb-user')), 'sign-in form');
    // The real user, a wrong password: what a typo looks like.
    await t.type(find.byKey(const ValueKey('smb-user')), _user);
    await t.type(
      find.byKey(const ValueKey('smb-password')),
      'not-the-password',
    );
    await t.tap(find.byKey(const ValueKey('smb-connect')));
    final err = find.byKey(const ValueKey('smb-error'));
    final shown = await t.waitUntil(() => err.evaluate().isNotEmpty, secs: 30);
    await t.shot('smb-wrong-password');
    final text = shown ? _textsUnder(err.first) : '';
    final details = find.byKey(const ValueKey('smb-error-details'));
    if (details.evaluate().isNotEmpty) {
      await t.tap(details);
      await t.idle(800);
      await t.shot('smb-wrong-password-details');
    }
    await closeDialogs();
    expect(shown, isTrue, reason: 'no smb-error in 30 s');
    expect(
      text.toLowerCase(),
      contains('парол'),
      reason: 'the message does not name the password: «$text»',
    );
    return '«$text»';
  });

  final source = t.services.sources.first;
  final movies = await t.services.library.movies().first;
  final sintel = movies.firstWhere((m) => _isFilm(m, 'Sintel'));

  Future<void> openFilm(LibraryItem film) async {
    await t.goTo(Section.search);
    await t.type(find.byType(TextField).first, 'Sintel');
    final result = find.byKey(ValueKey('search-${film.id}'));
    await t.waitFor(result, 'search result Sintel', secs: 20);
    await t.tap(result);
    await t.waitFor(find.byType(MovieDetailScreen), 'film page');
    await t.tap(find.byKey(detailPlayKey));
  }

  await t.step('smb: the NAS goes away', () async {
    expect(await _stand(t, 'stop'), isTrue, reason: 'stand did not stop');
    final st = await t.services.checkSource(source.id);
    await openSources();
    final offline = find.textContaining(t.l10n.sourcesStatusOffline);
    final chip = await t.waitUntil(
      () => offline.evaluate().isNotEmpty,
      secs: 30,
    );
    await t.shot('smb-source-offline');
    // Playback while the NAS is off: the player has to say so.
    await openFilm(sintel);
    final player = find.byType(PlayerScreen);
    await t.waitFor(player, 'the player', secs: 30);
    final state = tester.state<PlayerScreenState>(player);
    final failed = await t.waitUntil(
      () => state.engine.state.value.error != null,
      secs: 45,
    );
    await t.idle(1500);
    await t.shot('smb-play-while-offline');
    final error = state.engine.state.value.error;
    await t.closePlayer();
    expect(st.online, isFalse, reason: 'check says online=${st.online}');
    expect(chip, isTrue, reason: 'no «${t.l10n.sourcesStatusOffline}» chip');
    expect(failed, isTrue, reason: 'no player error in 45 s');
    return 'check online=${st.online}, chip «${t.l10n.sourcesStatusOffline}», '
        'player error ${error == null ? '-' : _oneLine(error)}';
  });

  await t.step('smb: the NAS is back — check, play, rescan', () async {
    // Started again whatever happened in the previous step.
    expect(await _stand(t, 'start'), isTrue, reason: 'stand did not start');
    final back = Stopwatch()..start();
    var st = await t.services.checkSource(source.id);
    for (var i = 0; i < 20 && st.online != true; i++) {
      await t.idle(3000);
      st = await t.services.checkSource(source.id);
    }
    final onlineAfter = back.elapsed;
    await openSources();
    await t.waitUntil(
      () =>
          find.textContaining(t.l10n.sourcesStatusOnline).evaluate().isNotEmpty,
      secs: 30,
    );
    await t.shot('smb-source-back');
    await openFilm(sintel);
    final player = await t.player();
    final r = await t.watchPlayback(player, const Duration(seconds: 8));
    await t.shot('smb-playing-after-restart');
    await t.closePlayer();
    await t.services.scan(sourceId: source.id);
    await t.waitUntil(() => !t.services.scanning, secs: 300);
    final p = t.services.scanProgress;
    expect(st.online, isTrue, reason: 'source not online after restart');
    expect(r.advanced.inMilliseconds, greaterThan(5000), reason: '$r');
    expect(p?.error, isNull, reason: 'rescan error: ${p?.error}');
    return 'online again in ${onlineAfter.inSeconds}s; play $r; '
        'rescan files ${p?.filesFound}';
  });
}

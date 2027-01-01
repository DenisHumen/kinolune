// SPDX-License-Identifier: MPL-2.0
//
// PLAY-020, UI-048: a disc put into the drive of this computer or of a server
// is told about on a phone, a computer and a TV, plays with its chapters,
// angles and languages from where it was left, and takes its player with it
// when it is taken out. With KINOLUNE_SCREENSHOTS_DIR set the frames go there.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/library/disc_film.dart';
import 'package:kinolune/library/drive_discs.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/drive_disc.dart';
import 'package:kinolune/screens/sources_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/tv_mode/quick_menu/quick_menu.dart';
import 'package:kinolune/tv_mode/tv_root.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' show PlayerScreen, PlayerScreenState;
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

String _clip(String n) => 'http://127.0.0.1:1/t/-1/abc/BDMV/STREAM/$n.m2ts';

final _film = DiscTitle(
  id: '00001',
  durationMs: 5400000,
  angles: [
    [_clip('00001'), _clip('00002')],
    [_clip('00001'), _clip('00003')],
  ],
  chaptersMs: const [0, 1800000, 3600000],
  streams: const [
    DiscStream(subtitle: false, id: 0x1100, codec: 'AC-3', language: 'eng'),
    DiscStream(subtitle: false, id: 0x1101, codec: 'AC-3', language: 'ukr'),
    DiscStream(subtitle: true, id: 0x1200, codec: 'PGS', language: 'eng'),
  ],
);

DriveDisc _bluRay({
  String? server,
  bool extras = false,
  String name = 'MY_HOLIDAY',
}) => DriveDisc(
  id: 'abc',
  name: name,
  kind: DriveDiscKind.bluRay,
  sourceId: server,
  playback: DiscPlayback(
    bluRay: true,
    main: _film,
    extras: [
      if (extras)
        DiscTitle(
          id: '00002',
          durationMs: 600000,
          angles: [
            [_clip('00010')],
          ],
        ),
    ],
  ),
);

const _locked = DriveDisc(
  id: 'def',
  name: 'LOCKED_FILM',
  kind: DriveDiscKind.dvd,
  protection: 'css',
);

const _audio = DriveDisc(id: '123', kind: DriveDiscKind.audioCd);

class _Drives extends FakeLibrary implements LibraryDriveDiscs {
  _Drives() : super.demo(scanStepDelay: Duration.zero);

  final here = StreamController<List<DriveDisc>>.broadcast(sync: true);
  final changes = StreamController<String>.broadcast(sync: true);
  final servers = <String, List<DriveDisc>>{};
  final places = <String, Progress>{};
  bool relayed = false;

  /// Until it is done, nobody hears about a place or a relay.
  Future<void>? wait;

  void put(List<DriveDisc> discs) => here.add(discs);

  void putInServer(String id, List<DriveDisc> discs) {
    servers[id] = discs;
    changes.add(id);
  }

  @override
  Stream<List<DriveDisc>> driveDiscs() => here.stream;

  @override
  Stream<String> get serverDiscChanges => changes.stream;

  @override
  Future<List<DriveDisc>> serverDiscs(String sourceId) async =>
      servers[sourceId] ?? const [];

  @override
  Future<bool> discThroughRelay(DriveDisc disc) async {
    await wait;
    return relayed;
  }

  @override
  Future<Progress?> discProgress(String id) async {
    await wait;
    return places[id];
  }

  @override
  Future<void> saveDiscProgress(Progress progress) async =>
      places[progress.itemId] = progress;
}

final _banner = find.byKey(const ValueKey('in-app-notice'));
final _watch = find.byKey(const ValueKey('notice-action'));
final _notNow = find.byKey(const ValueKey('notice-dismiss'));
final _row = find.byKey(const ValueKey('drive-disc-abc'));
final _player = find.byType(PlayerScreen);
final _en = lookupAppLocalizations(const Locale('en'));

void main() {
  setUpAll(loadAppFonts);

  Future<(AppServices, _Drives, List<FakePlayerEngine>)> app(
    WidgetTester t, {
    FormFactor ff = FormFactor.desktop,
    Size size = const Size(1280, 800),
    bool kid = false,
  }) async {
    setSurface(t, size);
    final lib = _Drives();
    final engines = <FakePlayerEngine>[];
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final s = await demoServices(
      library: lib,
      engineFactory: ({bool video = true}) {
        final e = FakePlayerEngine(loadedDuration: const Duration(minutes: 90));
        engines.add(e);
        return e;
      },
      profiles: kid ? FakeProfiles.demo(kidActive: true) : null,
    );
    debugDefaultTargetPlatformOverride = null;
    s.locale.value = const Locale('en');
    await t.pumpWidget(testApp(s, formFactor: ff));
    await settle(t);
    lib.put(const []);
    await settle(t, 2);
    return (s, lib, engines);
  }

  Future<void> end(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 3);
  }

  testWidgets('a computer: the banner plays the disc with all it has, and '
      'the next time it goes on', (t) async {
    final (s, lib, engines) = await app(t);
    expect(_banner, findsNothing);
    lib.put([_bluRay()]);
    await settle(t);
    expect(_banner, findsOneWidget);
    expect(find.textContaining('My holiday'), findsWidgets);
    await capture(t, 'ui-048-computer');
    await t.tap(_watch);
    await settle(t);
    expect(_player, findsOneWidget);
    expect(engines.last.uris, [_film.angleUris.first]);
    final request = t.state<PlayerScreenState>(_player).request;
    expect(request.angles, _film.angleUris);
    expect(request.chapters!.map((c) => c.start.inMinutes), [0, 30, 60]);
    expect(request.streamLanguages, {
      0x1100: 'eng',
      0x1101: 'ukr',
      0x1200: 'eng',
    });
    expect(request.startPositionMs, 0);

    await engines.last.seek(const Duration(minutes: 20));
    await settle(t);
    expect(
      lib.places['abc']!.positionMs,
      const Duration(minutes: 20).inMilliseconds,
    );

    // Taken out: the player goes, and says why.
    lib.put(const []);
    await settle(t);
    expect(_player, findsNothing);
    expect(s.driveDiscs.discs, isEmpty);
    expect(s.notices.current!.title(_en), _en.driveDiscGone);
    expect(s.notices.current!.body!(_en), contains('20:00'));
    s.notices.dismiss();
    await settle(t, 4);

    // Put in again.
    lib.put([_bluRay()]);
    await settle(t);
    expect(s.notices.current!.actionLabel!(_en), contains('20:00'));
    await t.tap(_watch);
    await settle(t);
    expect(
      t.state<PlayerScreenState>(_player).request.startPositionMs,
      const Duration(minutes: 20).inMilliseconds,
    );
    await end(t);
  });

  testWidgets('«Not now»: the disc stays at hand while it is in', (t) async {
    final (s, lib, _) = await app(t);
    lib.put([_bluRay(extras: true)]);
    await settle(t);
    await t.tap(_notNow);
    await settle(t);
    expect(_banner, findsNothing);

    Navigator.of(
      t.element(find.byType(AppShell)),
      rootNavigator: true,
    ).push(MaterialPageRoute<void>(builder: (_) => const SourcesScreen()));
    await settle(t);
    expect(_row, findsOneWidget);
    await capture(t, 'play-020-sources');
    await t.tap(_row);
    await settle(t);
    // With extras it asks.
    expect(find.byKey(const ValueKey('drive-disc-window')), findsOneWidget);
    await capture(t, 'play-020-window');
    await t.tap(find.byKey(const ValueKey('drive-disc-extra-0')));
    await settle(t);
    expect(t.state<PlayerScreenState>(_player).request.uri, _clip('00010'));
    lib.put(const []);
    await settle(t);
    expect(_row, findsNothing);
    expect(lib.places, isEmpty, reason: 'an extra remembers nothing');
    expect(s.driveDiscs.discs, isEmpty);
    await end(t);
  });

  testWidgets('a protected disc and an audio CD say so, without a button', (
    t,
  ) async {
    final (s, lib, engines) = await app(t);
    for (final (disc, words) in [
      (_locked, _en.driveDiscProtected),
      (_audio, _en.driveDiscAudio),
    ]) {
      lib.put([disc]);
      await settle(t);
      final n = s.notices.current!;
      expect(n.body!(_en), words);
      expect(n.onAction, isNull);
      expect(n.actionLabel, isNull);
      expect(_watch, findsNothing);
      await capture(t, 'ui-048-${disc.kind.name}');
      lib.put(const []);
      await settle(t);
      expect(s.notices.current, isNull, reason: 'gone with the disc');
    }
    expect(engines.expand((e) => e.uris), isEmpty);
    await end(t);
  });

  testWidgets('a phone: a disc in the server of the family', (t) async {
    final (s, lib, engines) = await app(
      t,
      ff: FormFactor.phone,
      size: const Size(390, 844),
    );
    final id = s.managedSources.first.id;
    lib.putInServer(id, [_bluRay(server: id)]);
    await settle(t);
    expect(_banner, findsOneWidget);
    expect(
      s.notices.current!.body!(_en),
      contains(s.managedSources.first.name),
    );
    await capture(t, 'ui-048-phone');
    // Under a finger both ways are in words.
    await t.tap(find.textContaining('Disc found'));
    await settle(t);
    expect(find.text(_en.driveDiscNotNow), findsOneWidget);
    await capture(t, 'ui-048-phone-open');
    // Through a relay a film of a disc does not fit.
    lib.relayed = true;
    await t.tap(_watch);
    await settle(t);
    expect(find.text(_en.driveDiscThroughRelay), findsOneWidget);
    expect(_player, findsNothing);
    await t.tap(find.text(_en.libraryUnplayableOk));
    await settle(t);
    lib.relayed = false;
    await t.ensureVisible(_row);
    await settle(t, 3);
    await t.tap(_row);
    await settle(t);
    expect(_player, findsOneWidget);
    expect(engines.last.uris, [_film.angleUris.first]);
    // Another disc in the same drive ends it too.
    lib.putInServer(id, [_locked]);
    await settle(t);
    expect(_player, findsNothing);
    await end(t);
  });

  testWidgets('a TV: the message, «Уведомления» and Home with the remote', (
    t,
  ) async {
    final (s, lib, _) = await app(
      t,
      ff: FormFactor.tv,
      size: const Size(960, 540),
    );
    final id = s.managedSources.first.id;
    lib.putInServer(id, [_bluRay(server: id)]);
    await settle(t);
    expect(find.byKey(const ValueKey('tv-message')), findsOneWidget);
    await capture(t, 'ui-048-tv');
    expect(
      toggleTvQuickMenu(TvRoot.maybeOf(t.element(find.byType(AppShell)))),
      isTrue,
    );
    await settle(t, 6);
    await t.tap(find.byKey(const ValueKey('tv-quick-notices')));
    await settle(t, 6);
    await pressKey(t, LogicalKeyboardKey.enter);
    await settle(t);
    expect(_player, findsOneWidget);
    lib.putInServer(id, const []);
    await settle(t);
    expect(_player, findsNothing);
    lib.putInServer(id, [_bluRay(server: id)]);
    await settle(t);
    // The row on Home takes the focus and OK.
    Focus.of(
      t.element(find.descendant(of: _row, matching: find.byType(Row)).first),
    ).requestFocus();
    await settle(t, 4);
    await pressKey(t, LogicalKeyboardKey.enter);
    await settle(t);
    expect(_player, findsOneWidget);
    await end(t);
  });

  testWidgets('taken out while the player is about to open', (t) async {
    final (s, lib, _) = await app(t);
    lib.put([_bluRay()]);
    await settle(t);
    final wait = Completer<void>();
    lib.wait = wait.future;
    await t.tap(_watch);
    await settle(t, 2);
    lib.put(const []);
    wait.complete();
    await settle(t);
    expect(_player, findsNothing);
    expect(s.notices.current!.title(_en), _en.driveDiscGone);
    await end(t);
  });

  testWidgets('a disc with ordinary videos: a list, and each goes on from '
      'its own place', (t) async {
    DiscTitle file(String id) => DiscTitle(
      id: id,
      durationMs: 0,
      angles: [
        ['http://127.0.0.1:1/t/-1/abc/$id'],
      ],
    );
    final disc = DriveDisc(
      id: 'abc',
      name: 'SHOWS',
      kind: DriveDiscKind.files,
      playback: DiscPlayback(
        bluRay: false,
        main: file('One.mkv'),
        extras: [file('Two.mkv')],
      ),
    );
    final (_, lib, engines) = await app(t);
    lib.put([disc]);
    await settle(t);
    await t.tap(_watch);
    await settle(t);
    expect(find.text('One'), findsOneWidget);
    expect(find.text('Two'), findsOneWidget);
    await capture(t, 'play-020-files');
    await t.tap(find.text('Two'));
    await settle(t);
    final request = t.state<PlayerScreenState>(_player).request;
    expect(request.title, 'Two');
    expect(engines.last.uris, ['http://127.0.0.1:1/t/-1/abc/Two.mkv']);
    await engines.last.seek(const Duration(minutes: 20));
    await settle(t);
    expect(lib.places.keys, ['abc/Two.mkv']);

    Navigator.of(t.element(_player)).pop();
    await settle(t);
    await t.tap(_row);
    await settle(t);
    expect(find.textContaining('Two · '), findsOneWidget);
    expect(find.text('One'), findsOneWidget);
    await end(t);
  });

  test('videos in several folders are told apart', () {
    DiscTitle file(String id) =>
        DiscTitle(id: id, durationMs: 0, angles: const []);
    DriveDisc disc(List<String> ids) => DriveDisc(
      id: 'abc',
      kind: DriveDiscKind.files,
      playback: DiscPlayback(
        bluRay: false,
        main: file(ids.first),
        extras: [for (final id in ids.skip(1)) file(id)],
      ),
    );
    final one = disc(['S1/01.mkv', 'S1/02.mkv']);
    expect(discFileName(one, one.files.last), '02');
    final two = disc(['S1/01.mkv', 'S2/01.mkv']);
    expect(discFileName(two, two.files.last), 'S2 / 01');
  });

  testWidgets('a child profile hears nothing of a disc', (t) async {
    final (s, lib, _) = await app(t, kid: true);
    lib.put([_bluRay()]);
    await settle(t);
    expect(s.notices.current, isNull);
    expect(_row, findsNothing);
    await end(t);
  });

  group('the list', () {
    DriveDiscs discs(_Drives lib, Preferences prefs) =>
        DriveDiscs(library: lib, preferences: prefs, hasDrives: true)..start();

    test('a disc is told about once while it is in', () async {
      final lib = _Drives();
      final prefs = MemoryPreferences();
      var told = <String>[];
      var d = discs(lib, prefs);
      d.found.listen((x) => told.add(x.id));
      lib.put([_bluRay()]);
      await pumpEventQueue();
      expect(told, ['abc']);
      // The app starts again, the disc is still there.
      d.dispose();
      told = [];
      d = discs(lib, prefs);
      d.found.listen((x) => told.add(x.id));
      lib.put([_bluRay()]);
      await pumpEventQueue();
      expect(told, isEmpty);
      expect(d.discs, hasLength(1));
      lib.put(const []);
      await pumpEventQueue();
      lib.put([_bluRay()]);
      await pumpEventQueue();
      expect(told, ['abc']);
      d.dispose();
    });

    test('put in and taken out at once: it does not come back', () async {
      final lib = _Drives();
      final d = discs(lib, MemoryPreferences());
      final told = <String>[];
      d.found.listen((x) => told.add(x.id));
      final wait = Completer<void>();
      lib.wait = wait.future;
      lib.put([_bluRay()]);
      lib.put(const []);
      wait.complete();
      await pumpEventQueue();
      expect(d.discs, isEmpty);
      expect(told, isEmpty);
      d.dispose();
    });

    test('a disc found before anybody listens is told about later', () async {
      final lib = _Drives();
      final d = discs(lib, MemoryPreferences());
      lib.put([_bluRay()]);
      await pumpEventQueue();
      final told = <String>[];
      d.found.listen((x) => told.add(x.id));
      await d.tell();
      expect(told, ['abc']);
      d.dispose();
    });

    test('a server on this computer sees the same drive', () async {
      final lib = _Drives();
      final d = discs(lib, MemoryPreferences());
      final told = <String>[];
      final gone = <String>[];
      d.found.listen((x) => told.add(x.id));
      d.gone.listen((x) => gone.add(x.id));
      lib.put([_bluRay()]);
      lib.putInServer('7', [_bluRay(server: '7')]);
      await pumpEventQueue();
      expect(told, ['abc']);
      expect(d.discs.single.sourceId, isNull);
      lib.put(const []);
      await pumpEventQueue();
      expect(gone, isEmpty);
      // The server is not among the sources any more.
      d.keepSources(const []);
      await pumpEventQueue();
      expect(gone, ['abc']);
      d.dispose();
    });

    test('a film known for certain gives the disc its name', () async {
      final lib = _Drives();
      final prefs = MemoryPreferences();
      final asked = <(String, int?)>[];
      var answer = [
        const DiscFilm(title: 'The Quiet Orbit', year: 2019, posterUrl: 'p'),
        const DiscFilm(title: 'The Quiet Orbit II', year: 2022),
      ];
      DriveDiscs make() => DriveDiscs(
        library: lib,
        preferences: prefs,
        hasDrives: true,
        lookup: (title, year) async {
          asked.add((title, year));
          return answer;
        },
      )..start();
      final disc = _bluRay(name: 'THE_QUIET_ORBIT_DISC_1');
      var d = make();
      String? told;
      d.found.listen((x) => told = d.filmOf(x)?.title);
      lib.put([disc]);
      await pumpEventQueue();
      expect(asked, [('the quiet orbit', null)]);
      expect(told, 'The Quiet Orbit', reason: 'the banner has the name');
      expect(d.filmOf(disc)?.posterUrl, 'p');
      d.dispose();

      // The next start: nobody is asked.
      answer = [];
      d = make();
      lib.put([disc]);
      await pumpEventQueue();
      expect(asked, hasLength(1));
      expect(d.filmOf(disc)?.year, 2019);
      d.dispose();
    });

    test('no answer, no network: the disc keeps its own name', () async {
      final lib = _Drives();
      final d = DriveDiscs(
        library: lib,
        preferences: MemoryPreferences(),
        hasDrives: true,
        lookup: (_, _) async => throw StateError('offline'),
      )..start();
      final told = <String>[];
      d.found.listen((x) => told.add(x.id));
      lib.put([_bluRay()]);
      await pumpEventQueue();
      expect(told, ['abc']);
      expect(d.filmOf(_bluRay()), isNull);
      d.dispose();
    });

    test('what a volume is asked for', () {
      expect(discQuestion('QUIET_ORBIT_2019'), (
        title: 'quiet orbit',
        year: 2019,
      ));
      expect(discQuestion('QUIET_ORBIT_UHD_D2')?.title, 'quiet orbit');
      for (final nobodys in ['DVD_VIDEO', 'BDMV', 'NEW', '20190412', '', 'X']) {
        expect(discQuestion(nobodys), isNull, reason: nobodys);
      }
    });

    test('a doubt is no answer', () {
      const old = DiscFilm(title: 'Dune', year: 1984);
      const now = DiscFilm(title: 'Dune', year: 2021);
      expect(theFilm((title: 'dune', year: null), [old, now]), isNull);
      expect(theFilm((title: 'dune', year: 2021), [old, now]), same(now));
      expect(theFilm((title: 'dun', year: null), [now]), isNull);
      const marks = DiscFilm(title: "Ocean's: Eleven & Co.");
      expect(
        theFilm((title: 'oceans eleven and co', year: null), [marks]),
        same(marks),
      );
    });

    test('names as people write them', () {
      expect(discName('MY_HOLIDAY_2024'), 'My holiday 2024');
      expect(discName('Наше лето'), 'Наше лето');
      expect(discName('  '), '');
    });
  });

  test('the words in Russian and Ukrainian', () {
    final ru = lookupAppLocalizations(const Locale('ru'));
    expect(
      ru.driveDiscProtected,
      'Этот диск защищён — воспроизведение пока недоступно.',
    );
    final uk = lookupAppLocalizations(const Locale('uk'));
    expect(uk.driveDiscNotNow, 'Не зараз');
  });
}

// SPDX-License-Identifier: MPL-2.0
//
// PLAY-018 in the app: a Blu-ray with a menu opens it from the beginning,
// keys and the pointer reach the core, what is chosen plays with its audio
// and subtitles, the player comes back to the menu; «Straight to the film»,
// a saved position and a menu that does not open play the film.

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/screens/detail_actions.dart';
import 'package:kinolune/screens/disc_menu.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/screens/playback.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart' show Section;
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' show PlayerScreen, PlayerScreenState;
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

const _iso = LibraryItem(
  id: 'm1',
  kind: ItemKind.movie,
  title: 'Dune',
  year: 2021,
  filePath: '/media/Dune (2021).iso',
);

DiscTitle _title(String id, int ms) => DiscTitle(
  id: id,
  durationMs: ms,
  angles: [
    ['/media/Dune (2021).iso/BDMV/STREAM/$id.m2ts'],
  ],
);

final _film = _title('00800', 5400000);
final _extra = _title('00810', 600000);
final _loop = _title('00001', 20000);

const _picture = DiscMenuPicture(
  width: 1920,
  height: 1080,
  pieces: [DiscMenuPiece(image: 7, x: 960, y: 540, width: 2, height: 2)],
);

/// Three buttons, the first one selected.
class _Buttons extends _Menu {
  @override
  Future<DiscMenuStep> tick({
    required int clockMs,
    required int positionMs,
  }) async => DiscMenuStep(
    DiscMenuDo.stay,
    picture: _ticks++ > 0
        ? null
        : DiscMenuPicture(
            width: 1920,
            height: 1080,
            pieces: [
              for (var i = 0; i < 3; i++)
                DiscMenuPiece(
                  image: i,
                  x: 660,
                  y: 400 + i * 160,
                  width: 600,
                  height: 110,
                ),
            ],
          ),
  );

  @override
  Future<Uint8List?> image(int image) async => Uint8List.fromList([
    for (var i = 0; i < 600 * 110; i++)
      ...(image == 0 ? const [240, 200, 90, 255] : const [90, 100, 130, 200]),
  ]);
}

/// For the pull request: KINOLUNE_SCREENSHOTS_DIR=/tmp/shots.
final _noShots =
    (Platform.environment['KINOLUNE_SCREENSHOTS_DIR'] ?? '').isEmpty;

class _Menu implements DiscMenuSession {
  final List<String> calls = [];

  /// Answers to the next calls other than ticks.
  final List<DiscMenuStep> answers = [];
  DiscMenuStep first = DiscMenuStep(
    DiscMenuDo.play,
    title: _loop,
    buttons: true,
  );
  bool closed = false;

  Future<DiscMenuStep> _next(String call) async {
    calls.add(call);
    return answers.isEmpty
        ? const DiscMenuStep(DiscMenuDo.stay)
        : answers.removeAt(0);
  }

  @override
  Future<DiscMenuStep> start() async => first;
  @override
  Future<DiscMenuStep> topMenu(int positionMs) => _next('top:$positionMs');
  @override
  Future<DiscMenuStep> ended() => _next('ended');
  @override
  Future<DiscMenuStep> tick({
    required int clockMs,
    required int positionMs,
  }) async => _ticks++ == 0
      ? const DiscMenuStep(DiscMenuDo.stay, picture: _picture)
      : const DiscMenuStep(DiscMenuDo.stay);
  int _ticks = 0;
  @override
  Future<DiscMenuStep> press(DiscMenuKey key) => _next(key.name);
  @override
  Future<DiscMenuStep> point(int x, int y, {required bool click}) => click
      ? _next('click:$x:$y')
      : Future.value(const DiscMenuStep(DiscMenuDo.stay));
  @override
  Future<Uint8List?> image(int image) async {
    calls.add('image:$image');
    return Uint8List.fromList(List.filled(16, 255));
  }

  @override
  void close() => closed = true;
}

class _DiscLibrary extends FakeLibrary
    implements LibraryParts, LibraryDisc, LibraryDiscMenu {
  _DiscLibrary(this.menu) : super.items(const [_iso]);

  final _Menu? menu;

  @override
  Future<List<String>> playParts(LibraryItem item) async => _film.angles.first;

  @override
  Future<DiscPlayback?> discPlayback(LibraryItem item) async =>
      DiscPlayback(bluRay: true, main: _film, extras: [_extra], menu: true);

  @override
  Future<DiscMenuSession?> discMenu(
    LibraryItem item, {
    String audio = '',
    String subtitle = '',
    String menu = '',
  }) async => menu == 'eng' ? this.menu : null;
}

Future<(List<FakePlayerEngine>, AppServices)> _app(
  WidgetTester t,
  _Menu? menu,
) async {
  setSurface(t, const Size(1280, 800));
  final engines = <FakePlayerEngine>[];
  final services = AppServices(
    library: _DiscLibrary(menu),
    secureStore: MemorySecureStore(),
    playerEngineFactory: ({bool video = true}) {
      final e = FakePlayerEngine(loadedDuration: const Duration(minutes: 90));
      if (video) engines.add(e);
      return e;
    },
  );
  await services.init();
  await t.pumpWidget(testApp(services, section: Section.movies));
  await settle(t);
  return (engines, services);
}

BuildContext _context(WidgetTester t) => t.element(find.byType(Scaffold).first);
final _screen = find.byType(DiscMenuScreen);
PlayerScreenState _player(WidgetTester t) =>
    t.state<PlayerScreenState>(find.byType(PlayerScreen));

Future<void> _end(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

void main() {
  testWidgets('the film chosen in the menu plays, and the player comes back', (
    t,
  ) async {
    final menu = _Menu();
    final (engines, _) = await _app(t, menu);
    playVideo(_context(t), _iso);
    await settle(t);
    expect(_screen, findsOneWidget);
    expect(find.byType(PlayerScreen), findsNothing);
    expect(engines.single.uris, _loop.angleUris);
    // Its images are asked for once.
    expect(menu.calls, ['image:7']);

    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(t, 1);
    menu.answers.add(
      DiscMenuStep(
        DiscMenuDo.title,
        title: _film,
        startMs: 60000,
        film: true,
        audio: 0x1101,
        subtitle: 0,
      ),
    );
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(t);
    expect(menu.calls.skip(1), ['down', 'enter']);
    expect(_screen, findsNothing);
    expect(engines.first.disposed, isTrue);
    final request = _player(t).request;
    expect(request.uri, _film.angleUris.single);
    expect(request.startPositionMs, 60000);
    expect((request.audioStream, request.subtitleStream), (0x1101, 0));

    // «В меню диска».
    menu.answers.add(menu.first);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(t, 2);
    await t.tap(find.byKey(const ValueKey('osd-disc-menu')));
    await settle(t);
    expect(menu.calls.last, 'top:60000');
    expect(_screen, findsOneWidget);
    expect(find.byType(PlayerScreen), findsNothing);
    // Back closes it.
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t);
    expect(_screen, findsNothing);
    expect(menu.closed, isTrue);
    await _end(t);
  });

  testWidgets('an extra comes back to the menu, the clip repeats', (t) async {
    final menu = _Menu();
    final (engines, _) = await _app(t, menu);
    playVideo(_context(t), _iso);
    await settle(t);
    // The clip of the menu ends: again.
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 450)),
    );
    menu.answers.add(
      DiscMenuStep(DiscMenuDo.play, title: _loop, buttons: true, again: true),
    );
    engines.single.finish();
    await settle(t, 2);
    expect(menu.calls.last, 'ended');
    expect(engines.single.calls.last, 'play');
    expect(
      engines.single.calls.where((c) => c.startsWith('open')),
      hasLength(1),
    );

    // The mouse chooses an extra.
    menu.answers.add(DiscMenuStep(DiscMenuDo.title, title: _extra));
    await t.tapAt(t.getCenter(find.byKey(const ValueKey('disc-menu-buttons'))));
    await settle(t);
    expect(menu.calls.last, 'click:960:540');
    expect(_player(t).request.uri, _extra.angleUris.single);
    menu.answers.add(menu.first);
    engines.last.finish();
    await settle(t);
    expect(menu.calls.last, 'ended');
    expect(_screen, findsOneWidget);
    // A broken menu gives way to the film.
    await t.tap(find.byKey(const ValueKey('disc-menu-film')));
    await settle(t);
    expect(_player(t).request.uri, _film.angleUris.single);
    await _end(t);
  });

  testWidgets('a clip without buttons is skipped with a key', (t) async {
    final menu = _Menu()..first = DiscMenuStep(DiscMenuDo.play, title: _loop);
    await _app(t, menu);
    playVideo(_context(t), _iso);
    await settle(t);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(t, 1);
    expect(menu.calls, isNot(contains('down')));
    menu.answers.add(const DiscMenuStep(DiscMenuDo.finished));
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(t);
    expect(menu.calls.last, 'ended');
    expect(find.byType(PlayerScreen), findsOneWidget);
    await _end(t);
  });

  testWidgets('the film plays at once', (t) async {
    // The menu does not open.
    var (engines, services) = await _app(t, null);
    playVideo(_context(t), _iso);
    await settle(t);
    expect(_player(t).request.uri, _film.angleUris.single);
    await _end(t);
    // A saved position.
    final menu = _Menu();
    (engines, services) = await _app(t, menu);
    playVideo(_context(t), _iso, startPositionMs: 120000);
    await settle(t);
    expect(_player(t).request.startPositionMs, 120000);
    await _end(t);
    // «Straight to the film».
    (engines, services) = await _app(t, menu);
    await services.setDiscMenus(false);
    playVideo(_context(t), _iso);
    await settle(t);
    expect(_screen, findsNothing);
    expect(find.byType(PlayerScreen), findsOneWidget);
    expect(engines, hasLength(1));
    await _end(t);
  });

  testWidgets('the page of the film has «Disc menu»', (t) async {
    final menu = _Menu();
    final (_, services) = await _app(t, menu);
    await services.setDiscMenus(false);
    await t.tap(find.text('Dune').first);
    await settle(t, 10);
    await t.tap(find.byType(DetailMoreButton));
    await settle(t);
    await t.tap(find.byKey(detailDiscMenuKey));
    await settle(t);
    expect(_screen, findsOneWidget);
    await _end(t);
  });

  testWidgets('screenshots', skip: _noShots, (t) async {
    await loadAppFonts();
    await _app(t, _Buttons());
    playVideo(_context(t), _iso);
    await settle(t);
    for (var i = 0; i < 4; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await settle(t, 1);
    }
    await capture(t, 'disc-menu');
    await _end(t);
  });

  test('languages of the disc', () {
    expect(discLanguage('uk'), 'ukr');
    expect(discLanguage('de'), 'deu');
    expect(discLanguage(null), '');
  });
}

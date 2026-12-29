// SPDX-License-Identifier: MPL-2.0
//
// BUG-257: Back on the pages that open over the shell. The shell's own Back
// does not reach them, so with a gamepad alone they had no way out. Each is
// closed by B and by Esc, in the TV mode and in a window (BUG-320); a key
// that is still held closes one page, not all of them.

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gamepads/gamepads.dart' show GamepadButton;
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/remote/remote_protocol.dart';
import 'package:kinolune/remote/remote_target.dart';
import 'package:kinolune/screens/audiobooks/book_player_screen.dart';
import 'package:kinolune/screens/playback.dart' show openNowPlaying;
import 'package:kinolune/screens/twitch/twitch_embed_screen.dart';
import 'package:kinolune/screens/twitch/twitch_multiview_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/trailers/trailer_controller.dart';
import 'package:kinolune/trailers/trailer_platform.dart';
import 'package:kinolune/tv_mode/keyboard/tv_keyboard.dart' show TvKeyboard;
import 'package:kinolune/tv_mode/gamepad_input.dart';
import 'package:kinolune/tv_mode/pad_actions.dart';
import 'package:kinolune/twitch/twitch_embed.dart' show TwitchEmbedEngine;
import 'package:kinolune/twitch/twitch_multiview.dart';
import 'package:kinolune/twitch/twitch_service.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart'
    show
        LyricsFullscreen,
        LyricsSession,
        PlayRequest,
        PlayerEngineFactory,
        PlayerScreen;
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

class _NoPlayer extends TrailerPlatform {
  @override
  TrailerSurface? surface(
    Trailer trailer, {
    required bool muted,
    required bool loop,
    required PlayerEngineFactory engines,
    String language = 'en',
  }) => null;
}

class _Web implements TwitchEmbedSurface {
  @override
  Widget build(BuildContext context) => const SizedBox.expand();
  @override
  Future<void> runJavaScript(String script) async {}
  @override
  void dispose() {}
}

TwitchEmbedSurface _web({
  required String html,
  required Uri baseUrl,
  required void Function(String message) onMessage,
  required void Function(Uri url) onExternalLink,
  void Function(bool fullscreen)? onFullscreen,
  VoidCallback? onBack,
}) => _Web();

class _Tile implements MultiviewStream {
  final _status = ValueNotifier(MultiviewStreamStatus.playing);
  @override
  ValueListenable<MultiviewStreamStatus> get status => _status;
  @override
  void setMuted(bool m) {}
  @override
  void setQuality(String q) {}
  @override
  Widget build(BuildContext context) => const SizedBox.expand();
  @override
  void dispose() {}
}

const _ok = Text('ok');

NavigatorState _root(WidgetTester t) =>
    t.state<NavigatorState>(find.byType(Navigator).first);

void _push(WidgetTester t, Widget page) =>
    unawaited(_root(t).push(MaterialPageRoute<void>(builder: (_) => page)));

BuildContext _shellContext(WidgetTester t) =>
    t.element(find.byType(Scaffold).first);

final _pages = <String, void Function(WidgetTester, AppServices)>{
  'Now Playing': (t, _) => openNowPlaying(_shellContext(t)),
  'the book player': (t, _) => openBookPlayer(_shellContext(t)),
  'the lyrics': (t, s) => _push(
    t,
    LyricsFullscreen(
      controller: s.music,
      session: LyricsSession((_) async => null),
    ),
  ),
  'a trailer': (t, _) => _push(
    t,
    TrailerFullScreen(
      item: const LibraryItem(
        id: 'x',
        kind: ItemKind.movie,
        title: 'X',
        filePath: '/x.mkv',
      ),
      trailer: const Trailer(
        source: TrailerSource.youtube,
        url: 'https://www.youtube.com/watch?v=abcdefghijk',
        videoKey: 'abcdefghijk',
        name: 'Trailer',
        language: 'en',
      ),
      platform: _NoPlayer(),
    ),
  ),
  'a Twitch embed': (t, _) => _push(
    t,
    const TwitchEmbedScreen(
      target: TwitchPlayTarget.live('pixelheron'),
      surface: _web,
      engine: TwitchEmbedEngine.webKitGtk,
    ),
  ),
  'the multiview': (t, _) => _push(
    t,
    TwitchMultiviewScreen(
      logins: const ['alpha', 'bravo'],
      live: const [],
      streams: (_, {required muted, required quality}) => _Tile(),
    ),
  ),
  'a page with a text field': (t, _) =>
      _push(t, const Scaffold(body: TextField(autofocus: true))),
};

void main() {
  late AppServices services;

  Future<void> open(WidgetTester t, {required bool tv}) async {
    setSurface(t, const Size(1440, 900));
    services = await twitchServices();
    await t.pumpWidget(testApp(services));
    await settle(t);
    if (tv) services.tvMode.set(true);
    await settle(t);
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  for (final MapEntry(key: name, value: show) in _pages.entries) {
    testWidgets('$name: Back closes it', (t) async {
      await open(t, tv: true);
      for (final key in [
        LogicalKeyboardKey.gameButtonB,
        LogicalKeyboardKey.escape,
      ]) {
        show(t, services);
        await settle(t, 6);
        expect(_root(t).canPop(), isTrue);
        // DSN-070: the keyboard on the screen is a step of its own.
        if (TvKeyboard.current.value!.open) {
          await t.sendKeyEvent(key);
          await settle(t, 2);
          expect(TvKeyboard.current.value!.open, isFalse);
          expect(_root(t).canPop(), isTrue, reason: 'only the keyboard');
        }
        await t.sendKeyEvent(key);
        await settle(t, 6);
        expect(_root(t).canPop(), isFalse, reason: '$name, ${key.keyLabel}');
      }
      await close(t);
    });
  }

  testWidgets('in a window B of a gamepad closes them too', (t) async {
    await open(t, tv: false);
    final pad = StreamController<PadInput>.broadcast(sync: true);
    final input = GamepadInput(
      actions: ShellPadActions(
        () => services.tvMode,
        navigator: t.widget<MaterialApp>(find.byType(MaterialApp)).navigatorKey,
      ),
      input: pad.stream,
      focused: () => true,
    )..start();
    for (final MapEntry(key: name, value: show) in _pages.entries) {
      show(t, services);
      await settle(t, 6);
      pad.add(const PadInput.button(GamepadButton.b, 1));
      pad.add(const PadInput.button(GamepadButton.b, 0));
      await settle(t, 6);
      expect(_root(t).canPop(), isFalse, reason: name);
    }
    input.stop();
    await pad.close();
    await close(t);
  });

  // BUG-320: a title opened from a notice stayed open.
  for (final MapEntry(key: name, value: show) in _pages.entries) {
    testWidgets('$name: Esc closes it in a window', (t) async {
      await open(t, tv: false);
      show(t, services);
      await settle(t, 6);
      expect(_root(t).canPop(), isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(t, 6);
      expect(_root(t).canPop(), isFalse);
      await close(t);
    });
  }

  testWidgets('in a window Esc leaves a dialog that must be answered', (
    t,
  ) async {
    await open(t, tv: false);
    openNowPlaying(_shellContext(t));
    await settle(t, 6);
    for (final dismissible in [false, true]) {
      unawaited(
        showDialog<void>(
          context: _root(t).overlay!.context,
          barrierDismissible: dismissible,
          builder: (_) => AlertDialog(
            actions: [
              TextButton(autofocus: true, onPressed: () {}, child: _ok),
            ],
          ),
        ),
      );
      await settle(t, 6);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(t, 6);
      expect(
        find.byType(AlertDialog),
        dismissible ? findsNothing : findsOneWidget,
      );
      if (!dismissible) _root(t).pop();
      await settle(t, 6);
      expect(_root(t).canPop(), isTrue, reason: 'Now Playing stays open');
    }
    await close(t);
  });

  testWidgets('a held Back closes one page, the shell under it stays', (
    t,
  ) async {
    await open(t, tv: true);
    final shell = t.state<AppShellState>(find.byType(AppShell));
    shell.select(Section.movies);
    await settle(t);
    final nav = shell.navigatorOf(Section.movies)!;
    unawaited(
      nav.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('under')),
        ),
      ),
    );
    await settle(t, 6);
    openNowPlaying(_shellContext(t));
    await settle(t, 6);
    await t.sendKeyDownEvent(LogicalKeyboardKey.escape);
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 100));
      await t.sendKeyRepeatEvent(LogicalKeyboardKey.escape);
    }
    await t.sendKeyUpEvent(LogicalKeyboardKey.escape);
    await settle(t, 4);
    expect(_root(t).canPop(), isFalse);
    expect(nav.canPop(), isTrue, reason: 'the page below stays open');
    await close(t);
  });

  testWidgets('a held Back closes one dialog, also over a text field', (
    t,
  ) async {
    await open(t, tv: true);
    for (final (name, content) in [
      ('below', const TextField(autofocus: true) as Widget),
      ('top', TextButton(autofocus: true, onPressed: () {}, child: _ok)),
    ]) {
      unawaited(
        showDialog<void>(
          context: _shellContext(t),
          builder: (_) => AlertDialog(key: ValueKey(name), content: content),
        ),
      );
      await settle(t, 6);
    }
    await t.sendKeyDownEvent(LogicalKeyboardKey.escape);
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 100));
      await t.sendKeyRepeatEvent(LogicalKeyboardKey.escape);
    }
    await t.sendKeyUpEvent(LogicalKeyboardKey.escape);
    await settle(t, 4);
    expect(find.byKey(const ValueKey('top')), findsNothing);
    expect(find.byKey(const ValueKey('below')), findsOneWidget);
    await close(t);
  });

  testWidgets('a dialog that a click beside does not close', (t) async {
    await open(t, tv: true);
    unawaited(
      showDialog<void>(
        context: _shellContext(t),
        barrierDismissible: false,
        builder: (_) => AlertDialog(
          actions: [TextButton(onPressed: () {}, child: const Text('ok'))],
        ),
      ),
    );
    await settle(t, 6);
    await t.sendKeyEvent(LogicalKeyboardKey.gameButtonB);
    await settle(t, 6);
    expect(find.byType(AlertDialog), findsNothing);
    await close(t);
  });

  testWidgets('a phone: Back held closes one page, OK held opens the menu', (
    t,
  ) async {
    await open(t, tv: true);
    final target = RemoteTarget(
      sync: services.sync,
      handoff: services.handoff,
      describe: (_) async => null,
      navigator: t.widget<MaterialApp>(find.byType(MaterialApp)).navigatorKey!,
      goHome: () {},
      allowed: ValueNotifier(true),
      open: (_, {positionMs, required wanted}) async => RemoteNo.failed,
    );
    openNowPlaying(_shellContext(t));
    await settle(t, 6);
    await target.run(const RemoteCommand(RemoteButton.backHold));
    await settle(t, 6);
    expect(_root(t).canPop(), isFalse);

    var opened = 0, menus = 0;
    _push(
      t,
      Center(
        child: KFocusable(
          autofocus: true,
          onActivate: () => opened++,
          onContextMenu: (_) => menus++,
          builder: (_, _) => const SizedBox(width: 120, height: 80),
        ),
      ),
    );
    await settle(t, 6);
    await target.run(const RemoteCommand(RemoteButton.okHold));
    expect((opened, menus), (0, 1));
    await target.run(const RemoteCommand(RemoteButton.ok));
    expect((opened, menus), (1, 1));

    // Over the video player a hold is nothing yet: neither a pause nor Back.
    final engine = FakePlayerEngine();
    _push(
      t,
      PlayerScreen(
        request: const PlayRequest(uri: '/m/e1.mkv', title: 'Movie'),
        onProgress: (_, _) {},
        engineFactory: ({bool video = true}) => engine,
      ),
    );
    await settle(t);
    expect(PlayerScreen.anyOpen.value, isTrue);
    expect(engine.state.value.playing, isTrue);
    await target.run(const RemoteCommand(RemoteButton.okHold));
    await settle(t, 4);
    expect(engine.state.value.playing, isTrue);
    for (var i = 0; i < 3; i++) {
      await target.run(const RemoteCommand(RemoteButton.backHold));
      await settle(t, 4);
    }
    expect(find.byType(PlayerScreen), findsOneWidget);
    await close(t);
  });
}

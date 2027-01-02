// SPDX-License-Identifier: MPL-2.0
//
// MUS-005 in the app: the mini player is in every section (a capsule above
// the tabs on a phone, a bar on the desktop, a plate on TV), the video
// player hides it and it comes back after; Now Playing shows the format of
// the stream from the library.

import 'dart:async';

import 'package:flutter/semantics.dart' show SemanticsFlag;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/features/music/music_queue_store.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/playback.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/tv_mode/tv_input_signal.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart';

import 'support/test_app.dart';

const _bar = ValueKey('now-playing-bar');

/// Plays the first album of the demo library («Nocturne Avenue», FLAC
/// 24/96).
Future<void> _playAlbum(AppServices s) async {
  final tracks = await libraryMusic(s.library).musicTracks().first;
  final album = tracks.where((x) => x.item.album == 'Nocturne Avenue');
  await s.music.play([for (final x in album.take(3)) musicRequest(x)]);
}

Future<void> _done(WidgetTester t, AppServices s) async {
  s.music.pause();
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

/// The remote on the song [title] of the queue.
void _row(WidgetTester t, String title) => Focus.of(
  t.element(
    find.descendant(
      of: find.byType(NowPlayingQueue),
      matching: find.text(title),
    ),
  ),
).requestFocus();

void main() {
  setUpAll(loadAppFonts);
  for (final (name, size, form, styleKey) in [
    ('phone', const Size(390, 844), FormFactor.phone, 'mini-player-capsule'),
    ('desktop', const Size(1280, 800), FormFactor.desktop, 'mini-player-bar'),
  ]) {
    testWidgets('$name: the mini player is in every section', (t) async {
      setSurface(t, size);
      final s = await demoServices();
      await _playAlbum(s);
      await t.pumpWidget(testApp(s, formFactor: form));
      await settle(t);
      final shell = t.state<AppShellState>(find.byType(AppShell));
      for (final section in shell.menuSections) {
        shell.select(section);
        await settle(t, 6);
        expect(
          find.byKey(_bar),
          findsOneWidget,
          reason: 'mini player in ${section.name}',
        );
        expect(find.byKey(ValueKey(styleKey)), findsOneWidget);
      }
      await capture(t, 'mus-005-mini-player-$name');
      await _done(t, s);
    });
  }

  testWidgets('phone: the mini player stays under the keyboard (BUG-480)', (
    t,
  ) async {
    setSurface(t, const Size(375, 667));
    final s = await demoServices();
    await _playAlbum(s);
    await t.pumpWidget(testApp(s, formFactor: FormFactor.phone));
    await settle(t);
    expect(find.byKey(_bar), findsOneWidget);
    t.view.viewInsets = FakeViewPadding(bottom: 300 * t.view.devicePixelRatio);
    addTearDown(t.view.resetViewInsets);
    await settle(t, 3);
    expect(find.byKey(_bar), findsNothing);
    t.view.resetViewInsets();
    await settle(t, 3);
    expect(find.byKey(_bar), findsOneWidget);
    await _done(t, s);
  });

  testWidgets('the video player hides the mini player, closing it brings '
      'it back', (t) async {
    setSurface(t, const Size(1280, 800));
    final s = await demoServices();
    await _playAlbum(s);
    await t.pumpWidget(testApp(s, section: Section.movies));
    await settle(t);
    expect(find.byKey(_bar), findsOneWidget);

    final movie = (await s.library.movies().first).firstWhere(
      (i) => i.title == 'The Quiet Orbit',
    );
    final context = t.element(find.byType(AppShell));
    unawaited(playVideo(context, movie));
    await settle(t);
    expect(find.byType(PlayerScreen), findsOneWidget);
    expect(find.byKey(_bar), findsNothing, reason: 'hidden in the player');
    expect(s.music.playing, isFalse, reason: 'the video paused the music');

    Navigator.of(
      t.element(find.byType(PlayerScreen)),
      rootNavigator: true,
    ).pop();
    await settle(t);
    expect(find.byType(PlayerScreen), findsNothing);
    expect(find.byKey(_bar), findsOneWidget, reason: 'back after the video');
    await _done(t, s);
  });

  testWidgets('Now Playing shows the format of the stream', (t) async {
    setSurface(t, const Size(1280, 800));
    final s = await demoServices();
    await _playAlbum(s);
    await t.pumpWidget(testApp(s, section: Section.music));
    await settle(t);
    // The desktop bar shows it too.
    expect(find.text('FLAC · 24/96'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('bar-title')));
    await settle(t);
    expect(find.byType(NowPlayingScreen), findsOneWidget);
    expect(
      t.widget<Text>(find.byKey(const ValueKey('np-format'))).data,
      'FLAC · 24/96',
    );
    await capture(t, 'mus-005-now-playing-desktop');
    await _done(t, s);
  });

  testWidgets('TV: a cover in the top bar; OK opens Now Playing', (t) async {
    setSurface(t, const Size(1920, 1080));
    final s = await demoServices();
    await _playAlbum(s);
    await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
    await settle(t);
    // DSN-064: nothing lies over the page.
    expect(find.byKey(const ValueKey('mini-player-tv')), findsNothing);
    final cover = find.byKey(const ValueKey('nav-tv-playing'));
    expect(cover, findsOneWidget);
    Focus.of(
      t.element(
        find.descendant(of: cover, matching: find.byType(CustomPaint)).last,
      ),
    ).requestFocus();
    await settle(t, 3);
    await capture(t, 'mus-005-mini-player-tv');

    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await settle(t);
    expect(find.byType(NowPlayingScreen), findsOneWidget);
    await _done(t, s);
  });

  // DSN-071: the cover on the left, beside it the words, the controls and the
  // line, what plays next below.
  for (final (name, scale) in [('100', 1.0), ('130', 1.3)]) {
    testWidgets('TV, $name %: the page of what plays and the remote', (
      t,
    ) async {
      setSurface(t, Size(960 / scale, 540 / scale), dpr: 2 * scale);
      final s = await demoServices();
      final tracks = await libraryMusic(s.library).musicTracks().first;
      await s.music.play([for (final x in tracks.take(9)) musicRequest(x)]);
      await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
      await settle(t);
      openNowPlaying(t.element(find.byType(AppShell)));
      await settle(t, 20);
      expect(t.takeException(), isNull);
      Rect of(String key) => t.getRect(find.byKey(ValueKey(key)));
      final title = of('np-title'), play = of('np-play');
      final next = of('tv-queue-0');
      expect(title.left, greaterThan(360 / scale));
      expect(play.top, greaterThan(title.bottom));
      expect(next.top, greaterThan(play.bottom));
      expect(next.bottom, lessThanOrEqualTo(540 / scale));
      await capture(t, 'dsn-071-now-playing-$name');

      bool on(String key) {
        final ctx = FocusManager.instance.primaryFocus?.context;
        var found = false;
        ctx?.visitAncestorElements((e) {
          found = e.widget.key == ValueKey(key);
          return !found;
        });
        return found;
      }

      expect(on('np-play'), isTrue);
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      expect(on('tv-queue-0'), isTrue);
      await pressKey(t, LogicalKeyboardKey.arrowRight);
      expect(on('tv-queue-1'), isTrue);
      await pressKey(t, LogicalKeyboardKey.arrowUp);
      await pressKey(t, LogicalKeyboardKey.arrowUp);
      expect(on('np-play'), isTrue, reason: 'where it was');
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      await pressKey(t, LogicalKeyboardKey.arrowRight);
      expect(on('tv-queue-1'), isTrue);
      await settle(t, 6);
      await capture(t, 'dsn-071-next-$name');
      final wanted = s.music.queue.ordered[2].title;
      await pressKey(t, LogicalKeyboardKey.select);
      await settle(t, 6);
      expect(s.music.current!.title, wanted);

      // The whole queue beside a smaller cover, the words under it.
      final cover = of('np-title').left;
      await t.tap(find.byKey(const ValueKey('np-show-queue')));
      await settle(t, 20);
      expect(find.byType(NowPlayingQueue), findsOneWidget);
      expect(of('np-title').left, lessThan(cover));
      expect(t.takeException(), isNull);
      await capture(t, 'dsn-071-queue-$name');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(t, 20);
      await _done(t, s);
    });
  }

  testWidgets('TV: the remote stays on its song as the music goes on, and a '
      'screen reader hears where it is (BUG-767, BUG-768)', (t) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    final semantics = t.ensureSemantics();
    final s = await demoServices();
    final tracks = await libraryMusic(s.library).musicTracks().first;
    await s.music.play([for (final x in tracks.take(6)) musicRequest(x)]);
    await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
    await settle(t);
    openNowPlaying(t.element(find.byType(AppShell)));
    await settle(t, 20);
    String heard() => [
      for (final n in find.semantics.byFlag(SemanticsFlag.isFocused).evaluate())
        n.label,
    ].join('|');
    final songs = s.music.queue.ordered;

    await pressKey(t, LogicalKeyboardKey.arrowDown);
    expect(heard(), contains(songs[0].title), reason: 'the line');
    await pressKey(t, LogicalKeyboardKey.arrowDown);
    await pressKey(t, LogicalKeyboardKey.arrowRight);
    await pressKey(t, LogicalKeyboardKey.arrowRight);
    await settle(t, 6);
    expect(heard(), startsWith(songs[3].title));

    s.music.jumpTo(1);
    await settle(t, 6);
    expect(heard(), startsWith(songs[3].title));
    s.music.jumpTo(3);
    await settle(t, 6);
    expect(heard(), startsWith(songs[4].title), reason: 'its song plays');
    semantics.dispose();
    await _done(t, s);
  });

  testWidgets('TV: the queue opens with the remote in it, a song is moved and '
      'removed without a finger (BUG-769)', (t) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    final semantics = t.ensureSemantics();
    final s = await demoServices();
    final tracks = await libraryMusic(s.library).musicTracks().first;
    await s.music.play([for (final x in tracks.take(6)) musicRequest(x)]);
    await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
    await settle(t);
    openNowPlaying(t.element(find.byType(AppShell)));
    await settle(t, 20);
    await t.tap(find.byKey(const ValueKey('np-show-queue')));
    await settle(t, 20);
    String heard() => [
      for (final n in find.semantics.byFlag(SemanticsFlag.isFocused).evaluate())
        n.label,
    ].join('|');
    List<String> next() => [
      for (final e in s.music.queue.upNextEntries) e.request.title,
    ];
    final first = next();
    final a = first[0], b = first[1], c = first[2], d = first[3];
    expect(heard(), startsWith(a));
    Color? ink(String button, int at) => t
        .widget<Icon>(
          find.descendant(
            of: find.byKey(ValueKey('queue-$button-$at')),
            matching: find.byType(Icon),
          ),
        )
        .color;
    expect(
      ink('remove', 1),
      isNot(ink('remove', 2)),
      reason: 'dark on the white row',
    );

    // Into the row, and back out of it.
    await pressKey(t, LogicalKeyboardKey.arrowRight);
    expect(heard(), contains('Remove from queue'));
    await pressKey(t, LogicalKeyboardKey.arrowRight);
    expect(heard(), contains('Move'));
    await pressKey(t, LogicalKeyboardKey.arrowLeft);
    expect(heard(), contains('Remove from queue'));
    await pressKey(t, LogicalKeyboardKey.arrowLeft);
    expect(heard(), startsWith(a));

    // Taken up, two places down, one up, put down.
    await pressKey(t, LogicalKeyboardKey.arrowRight);
    await pressKey(t, LogicalKeyboardKey.arrowRight);
    await pressKey(t, LogicalKeyboardKey.select);
    expect(heard(), contains('Move with Up and Down'));
    await pressKey(t, LogicalKeyboardKey.arrowDown);
    await settle(t, 4);
    await pressKey(t, LogicalKeyboardKey.arrowDown);
    await settle(t, 4);
    expect(next().take(4), [b, c, a, d]);
    expect(
      ink('move', 3),
      isNot(ink('move', 2)),
      reason: 'lit in its new place',
    );
    await pressKey(t, LogicalKeyboardKey.arrowUp);
    await settle(t, 4);
    expect(next().take(4), [b, a, c, d]);
    await pressKey(t, LogicalKeyboardKey.select);
    await pressKey(t, LogicalKeyboardKey.arrowDown);
    await settle(t, 4);
    expect(next().take(4), [b, a, c, d], reason: 'it lies');

    // Removed: the next one has the remote.
    _row(t, a);
    await settle(t, 4);
    await pressKey(t, LogicalKeyboardKey.arrowRight);
    await pressKey(t, LogicalKeyboardKey.select);
    await settle(t, 4);
    expect(next().take(3), [b, c, d]);
    expect(heard(), startsWith(c));

    // BUG-810: «Back» closes it, and the remote is on its button again.
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 20);
    expect(find.byType(NowPlayingQueue), findsNothing);
    expect(heard(), contains('Show queue'));
    Color? opener() => t
        .widget<Icon>(
          find.descendant(
            of: find.byKey(const ValueKey('np-show-queue')),
            matching: find.byType(Icon),
          ),
        )
        .color;
    final lit = opener();
    await pressKey(t, LogicalKeyboardKey.arrowLeft);
    expect(heard(), isNot(contains('Show queue')));
    expect(opener(), isNot(lit), reason: 'one light on the page');
    semantics.dispose();
    await _done(t, s);
  });

  testWidgets('TV left alone keeps the cover, the name and the line', (
    t,
  ) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    final s = await demoServices();
    await _playAlbum(s);
    await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
    await settle(t);
    openNowPlaying(t.element(find.byType(AppShell)));
    await settle(t, 20);
    double seen(Finder f) => t
        .widgetList<AnimatedOpacity>(
          find.ancestor(of: f, matching: find.byType(AnimatedOpacity)),
        )
        .fold(1, (a, o) => a * o.opacity);
    final play = find.byKey(const ValueKey('np-play'));
    final title = find.byKey(const ValueKey('np-title'));
    expect(seen(play), 1);
    await t.pump(PlayingStage.restAfter);
    await settle(t, 10);
    expect(seen(play), 0);
    expect(seen(title), 1);
    expect(seen(find.byType(PlayingLine)), 1);
    await capture(t, 'dsn-071-left-alone');
    // A gamepad is no key of a keyboard.
    TvInputSignal.instance.report();
    await settle(t, 10);
    expect(seen(play), 1);
    await _done(t, s);
  });
}

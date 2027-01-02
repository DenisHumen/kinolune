// SPDX-License-Identifier: MPL-2.0
//
// UI-014: the track panels. Audio · Subtitles · Video are tabs of one
// panel that opens beside the picture on a desktop, as a bottom sheet on a
// phone and low above the bar on a TV; a remote moves through it without
// getting stuck, Back leaves a subtitle page for its tab, the video tab
// switches video streams, the subtitles tab changes the subtitle style,
// and the tracks picked in the tabs carry over to the next episode.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_design/pa_design.dart' show PaGlass;
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/src/video/osd_panels.dart'
    show SubtitleFileBrowser, localFolderOf;
import 'package:pa_player/testing.dart';

const _en = MediaTrack(id: '1', language: 'eng', channels: 6, isDefault: true);
const _ru = MediaTrack(id: '2', language: 'rus', title: 'Дубляж', channels: 2);
const _subEn = MediaTrack(id: '5', language: 'eng');
const _subRu = MediaTrack(id: '6', language: 'rus');
const _main = MediaTrack(
  id: '1',
  codec: 'hevc',
  width: 3840,
  height: 2160,
  fps: 23.976,
);
const _lite = MediaTrack(id: '2', codec: 'h264', width: 1280, height: 720);

class _Harness {
  _Harness({
    this.tv = false,
    this.loadNext,
    this.pickSubtitleFile,
    this.request = const PlayRequest(
      uri: '/tv/e1.mkv',
      title: 'E1',
      subtitles: [],
      seriesKey: 's1',
    ),
  });

  final bool tv;
  final Future<UpNextItem?> Function()? loadNext;
  final Future<String?> Function()? pickSubtitleFile;
  final PlayRequest request;
  final engine = FakePlayerEngine();
  final settings = ValueNotifier(const SubtitleSettings());
  final memories = <(String, TrackMemory)>[];

  Widget app() => MaterialApp(
    home: PlayerScreen(
      request: request,
      onProgress: (_, _) {},
      engineFactory: ({bool video = true}) => engine,
      loadNext: loadNext,
      pickSubtitleFile: pickSubtitleFile,
      captionStyleLoader: () async => null,
      subtitleSettings: settings,
      onSubtitleSettings: (s) => settings.value = s,
      onSubtitleMemory: (k, m) => memories.add((k, m)),
      tvLayout: tv,
    ),
  );

  PlayerScreenState state(WidgetTester t) =>
      t.state<PlayerScreenState>(find.byType(PlayerScreen));
}

/// Previews that are still being made.
class _Frames implements TrickplaySource {
  @override
  Future<TrickplayFrame?> frameAt(Duration position) async => null;

  @override
  void dispose() {}
}

void _surface(WidgetTester t, Size size) {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  addTearDown(t.view.reset);
}

Future<_Harness> _open(WidgetTester t, _Harness h) async {
  h.engine
    ..openAudioTracks = const [_en, _ru]
    ..embeddedSubtitles = const [_subEn, _subRu];
  await t.pumpWidget(h.app());
  await t.pump();
  await t.pump(const Duration(seconds: 2));
  return h;
}

Rect _panel(WidgetTester t) =>
    t.getRect(find.byKey(const ValueKey('osd-panel')));

String? _focusedKey() {
  for (
    BuildContext? c = FocusManager.instance.primaryFocus?.context;
    c != null;
  ) {
    final w = c.widget;
    if (w.key is ValueKey<String>) return (w.key! as ValueKey<String>).value;
    BuildContext? parent;
    c.visitAncestorElements((e) {
      parent = e;
      return false;
    });
    c = parent;
  }
  return null;
}

Future<void> _key(WidgetTester t, LogicalKeyboardKey k) async {
  await t.sendKeyEvent(k);
  await t.pumpAndSettle();
}

void main() {
  testWidgets('a desktop window: the panel opens beside the picture', (
    t,
  ) async {
    _surface(t, const Size(1280, 720));
    final h = await _open(t, _Harness());
    await t.tap(find.byKey(const ValueKey('osd-settings')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('osd-audio')));
    await t.pumpAndSettle();
    final r = _panel(t);
    // 380 wide with a 24 px margin.
    expect(r.right, 1280);
    expect(r.width, 380 + 48);
    for (final tab in ['tab-audio', 'tab-subtitles', 'tab-video']) {
      expect(find.byKey(ValueKey(tab)), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('panel-audio')), findsOneWidget);
    // A click on a tab opens it in the same panel.
    await t.tap(find.byKey(const ValueKey('tab-subtitles')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('panel-subtitles')), findsOneWidget);
    expect(h.state(t).osd.panel, OsdPanel.subtitles);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a panel is as tall as its rows, up to the room there is', (
    t,
  ) async {
    _surface(t, const Size(1280, 800));
    final h = await _open(t, _Harness());
    Rect glass() => t.getRect(
      find
          .descendant(
            of: find.byKey(const ValueKey('osd-panel')),
            matching: find.byType(PaGlass),
          )
          .first,
    );
    h.state(t).osd.openPanel(OsdPanel.info);
    await t.pumpAndSettle();
    final info = glass();
    h.state(t).osd.openPanel(OsdPanel.subtitles);
    await t.pumpAndSettle();
    final subtitles = glass();
    expect(info.height, lessThan(subtitles.height));
    // Both stand on the same line, over the bar.
    expect(info.bottom, subtitles.bottom);
    expect(subtitles.top, greaterThanOrEqualTo(24));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the white row is the focus of the keys: a click shows only the '
      'tick', (t) async {
    _surface(t, const Size(1280, 800));
    final h = await _open(t, _Harness());
    Color? fill() {
      final box = t.widget<AnimatedContainer>(
        find
            .descendant(
              of: find.byKey(const ValueKey('sub-off')),
              matching: find.byType(AnimatedContainer),
            )
            .first,
      );
      return (box.decoration as BoxDecoration?)?.color;
    }

    await t.tapAt(const Offset(640, 200));
    await t.pump(const Duration(milliseconds: 400));
    h.state(t).osd.openPanel(OsdPanel.subtitles);
    await t.pumpAndSettle();
    expect(_focusedKey(), 'sub-off');
    expect(fill(), isNot(PaTokens.focusRing));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('sub-off')),
        matching: find.byIcon(Icons.check_rounded),
      ),
      findsOneWidget,
    );
    await _key(t, LogicalKeyboardKey.arrowDown);
    await _key(t, LogicalKeyboardKey.arrowUp);
    expect(_focusedKey(), 'sub-off');
    expect(fill(), PaTokens.focusRing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('chapters show their frames when the file has previews', (
    t,
  ) async {
    _surface(t, const Size(1280, 800));
    for (final frames in [true, false]) {
      final h = _Harness(
        request: PlayRequest(
          uri: '/tv/e1.mkv',
          title: 'E1',
          trickplay: frames ? _Frames() : null,
        ),
      );
      h.engine.openChapters = const [
        PlaybackChapter(start: Duration.zero, title: 'One'),
        PlaybackChapter(start: Duration(minutes: 2), title: 'Two'),
      ];
      await _open(t, h);
      h.state(t).osd.openPanel(OsdPanel.chapters);
      await t.pumpAndSettle();
      expect(find.text('Two'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('chapter-frame-1')),
        frames ? findsOneWidget : findsNothing,
      );
      await t.pumpWidget(const SizedBox());
    }
  });

  testWidgets('every tab is whole at 200 %, the lens under the open one', (
    t,
  ) async {
    // The narrowest panel: beside the picture on a computer.
    _surface(t, const Size(1280, 800));
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    final h = await _open(t, _Harness());
    h.state(t).osd.openPanel(OsdPanel.subtitles);
    await t.pumpAndSettle();
    final panel = t.getRect(find.byKey(const ValueKey('osd-panel')));
    final close = t.getRect(find.byKey(const ValueKey('panel-close')));
    var end = panel.left;
    for (final tab in ['audio', 'subtitles', 'video']) {
      final r = t.getRect(find.byKey(ValueKey('tab-$tab')));
      expect(r.left, greaterThanOrEqualTo(end));
      expect(r.right, lessThanOrEqualTo(close.left + 1));
      end = r.right;
      final words = t.renderObject<RenderParagraph>(
        find.descendant(
          of: find.byKey(ValueKey('tab-$tab')),
          matching: find.byType(RichText),
        ),
      );
      expect(words.didExceedMaxLines, isFalse);
      // Smaller than the rest, never smaller than at 100 %.
      expect(words.textScaler.scale(10), greaterThanOrEqualTo(10));
    }
    await t.tap(find.byKey(const ValueKey('tab-video')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('panel-video')), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a TV: the statistics keep clear of the title and the bar', (
    t,
  ) async {
    _surface(t, const Size(960, 540));
    final h = await _open(t, _Harness(tv: true));
    h.state(t).setStatsVisible(true);
    await t.pump(const Duration(seconds: 1));
    // The plate itself: its place on the screen reaches the top edge.
    final stats = t.getRect(
      find
          .descendant(
            of: find.byKey(const ValueKey('osd-stats')),
            matching: find.byType(DecoratedBox),
          )
          .first,
    );
    // The film is named on the panel below (DSN-068).
    final panel = t.getRect(find.byKey(const ValueKey('tv-panel')));
    expect(stats.bottom, lessThanOrEqualTo(panel.top));
    expect(t.getRect(find.text('E1')).top, greaterThanOrEqualTo(panel.top));
    expect(stats.top, greaterThanOrEqualTo(0));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a phone: a bottom sheet that a swipe down closes', (t) async {
    _surface(t, const Size(390, 844));
    final h = await _open(t, _Harness());
    await t.tap(find.byKey(const ValueKey('osd-subtitles')));
    await t.pumpAndSettle();
    final r = _panel(t);
    expect(r.bottom, 844);
    expect(r.width, 390);
    // As tall as its rows, at most .6 of the screen.
    expect(r.height, lessThanOrEqualTo(844 * 0.6 + 1));
    expect(find.byKey(const ValueKey('panel-subtitles')), findsOneWidget);
    // Every row of the subtitles tab is reachable.
    await t.scrollUntilVisible(
      find.byKey(const ValueKey('sub-background')),
      100,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('panel-subtitles')),
        matching: find.byType(Scrollable),
      ),
    );
    await t.fling(
      find.byKey(const ValueKey('tab-subtitles')),
      const Offset(0, 300),
      1000,
    );
    await t.pumpAndSettle();
    expect(h.state(t).osd.panel, OsdPanel.none);
    expect(find.byKey(const ValueKey('osd-panel')), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a phone in landscape keeps the sheet', (t) async {
    _surface(t, const Size(844, 390));
    await _open(t, _Harness());
    await t.tap(find.byKey(const ValueKey('osd-settings')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('osd-audio')));
    await t.pumpAndSettle();
    final r = _panel(t);
    expect(r.bottom, 390);
    expect(r.height, lessThanOrEqualTo(390 * 0.85 + 1));
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a TV: a low sheet in the place of the panel, the remote never '
      'gets stuck', (t) async {
    _surface(t, const Size(960, 540));
    final h = await _open(t, _Harness(tv: true));
    final s = h.state(t);
    s.osd.openPanel(OsdPanel.audio);
    await t.pumpAndSettle();
    Rect glass() => t.getRect(
      find
          .descendant(
            of: find.byKey(const ValueKey('osd-panel')),
            matching: find.byType(PaGlass),
          )
          .first,
    );
    // DSN-068: the film stays free above it, glass does not lie on glass.
    expect(glass().left, closeTo(40, 1));
    expect(glass().right, closeTo(920, 1));
    expect(glass().bottom, closeTo(510, 1));
    expect(
      t
          .widget<AnimatedOpacity>(
            find
                .descendant(
                  of: find.byKey(const ValueKey('tv-panel')),
                  matching: find.byType(AnimatedOpacity),
                )
                .first,
          )
          .opacity,
      0,
    );
    // Focus starts on the track playing.
    expect(_focusedKey(), 'audio-1');

    // Up reaches the tabs; the arrows open a tab without a press.
    await _key(t, LogicalKeyboardKey.arrowUp);
    expect(_focusedKey(), 'track-tabs');
    expect(s.osd.panel, OsdPanel.audio);
    await _key(t, LogicalKeyboardKey.arrowRight);
    expect(s.osd.panel, OsdPanel.settings);
    // Past the last tab: the close button, and back.
    await _key(t, LogicalKeyboardKey.arrowRight);
    expect(_focusedKey(), 'panel-close');
    await _key(t, LogicalKeyboardKey.arrowLeft);
    expect(_focusedKey(), 'track-tabs');
    expect(s.osd.panel, OsdPanel.settings);
    await _key(t, LogicalKeyboardKey.arrowLeft);
    await _key(t, LogicalKeyboardKey.arrowLeft);
    expect(_focusedKey(), 'track-tabs');
    expect(s.osd.panel, OsdPanel.subtitles);
    // The font of the tests is wide and breaks lines; a third of the screen
    // is checked in the app, with its fonts (player_bar_screenshots_test).
    expect(glass().height, lessThan(540 * .4));

    // Down goes to the tiles; Select picks a track and closes the sheet.
    await _key(t, LogicalKeyboardKey.arrowDown);
    expect(_focusedKey(), startsWith('sub-'));
    var guard = 0;
    while (_focusedKey() != 'sub-5' && guard++ < 5) {
      await _key(t, LogicalKeyboardKey.arrowRight);
    }
    expect(_focusedKey(), 'sub-5');
    await _key(t, LogicalKeyboardKey.select);
    expect(h.engine.calls, contains('sub:5'));
    expect(s.osd.panel, OsdPanel.none);

    // Under the tiles: what to adjust, up to its last, and Back closes the
    // sheet from anywhere.
    s.osd.openPanel(OsdPanel.subtitles);
    await t.pumpAndSettle();
    await _key(t, LogicalKeyboardKey.arrowDown);
    for (var i = 0; i < 20; i++) {
      await _key(t, LogicalKeyboardKey.arrowRight);
    }
    expect(_focusedKey(), 'sub-background');
    await _key(t, LogicalKeyboardKey.escape);
    expect(s.osd.panel, OsdPanel.none);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a TV: the sheet opens where it was left, a page of «More» goes '
      'back to it', (t) async {
    _surface(t, const Size(960, 540));
    final h = await _open(t, _Harness(tv: true));
    final s = h.state(t);
    s.osd.openPanel(OsdPanel.settings);
    await t.pumpAndSettle();
    expect(_focusedKey(), 'osd-speed');
    await _key(t, LogicalKeyboardKey.select);
    expect(s.osd.panel, OsdPanel.speed);
    await _key(t, LogicalKeyboardKey.escape);
    expect(s.osd.panel, OsdPanel.settings);
    await _key(t, LogicalKeyboardKey.escape);
    expect(s.osd.panel, OsdPanel.none);
    // From the line of time «Down» opens it again.
    await _key(t, LogicalKeyboardKey.arrowDown);
    expect(s.osd.panel, OsdPanel.settings);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Back from a subtitle page returns to the subtitles tab', (
    t,
  ) async {
    _surface(t, const Size(1280, 720));
    final h = await _open(t, _Harness());
    final s = h.state(t);
    s.osd.openPanel(OsdPanel.subtitles);
    await t.pumpAndSettle();
    await t.ensureVisible(find.byKey(const ValueKey('sub-file')));
    await t.tap(find.byKey(const ValueKey('sub-file')));
    await t.pumpAndSettle();
    expect(s.osd.panel, OsdPanel.subtitleFile);
    await _key(t, LogicalKeyboardKey.escape);
    expect(s.osd.panel, OsdPanel.subtitles);
    // The arrow in the header does the same.
    s.osd.openPanel(OsdPanel.subtitleFile);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('panel-back')));
    await t.pumpAndSettle();
    expect(s.osd.panel, OsdPanel.subtitles);
    await _key(t, LogicalKeyboardKey.escape);
    expect(s.osd.panel, OsdPanel.none);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('BUG-729: a subtitle file from the window of the system', (
    t,
  ) async {
    _surface(t, const Size(1280, 720));
    Future<String?> Function() answer = () async => null;
    final h = await _open(t, _Harness(pickSubtitleFile: () => answer()));
    final s = h.state(t);
    Future<void> press() async {
      s.osd.openPanel(OsdPanel.subtitles);
      await t.pumpAndSettle();
      await t.ensureVisible(find.byKey(const ValueKey('sub-file')));
      await t.tap(find.byKey(const ValueKey('sub-file')));
      await t.pump();
      await t.pump();
    }

    bool loaded() => h.engine.calls.any((c) => c.startsWith('subfile:'));

    // Closed without a choice: the panel stays as it was.
    await press();
    expect(s.osd.panel, OsdPanel.subtitles);
    expect(s.feedback.value, isNull);

    answer = () async => '/tmp/Photo.jpg';
    await press();
    expect(find.text('Not a subtitle file'), findsOneWidget);
    answer = () async => throw PlatformException(code: 'busy');
    await press();
    expect(find.text('The file did not open'), findsOneWidget);
    expect(loaded(), isFalse);

    answer = () async => '/tmp/E1.SRT';
    await press();
    expect(h.engine.calls, contains('subfile:/tmp/E1.SRT'));
    expect(s.osd.panel, OsdPanel.none);

    // The next episode started behind the window.
    final chosen = Completer<String?>();
    answer = () => chosen.future;
    await press();
    s.playNext(
      UpNextItem(
        request: const PlayRequest(uri: '/tv/e2.mkv', title: 'E2'),
        onProgress: (_, _) {},
      ),
    );
    await t.pump();
    chosen.complete('/tmp/E1.ass');
    await t.pump();
    await t.pump();
    expect(h.engine.calls, isNot(contains('subfile:/tmp/E1.ass')));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the file panel names the folder from its top (BUG-480)', (
    t,
  ) async {
    _surface(t, const Size(390, 844));
    final top = Directory.systemTemp.createTempSync('documents');
    addTearDown(() => top.deleteSync(recursive: true));
    final season = Directory('${top.path}/Show/Season 1')
      ..createSync(recursive: true);
    File('${season.path}/E1.fr.srt').writeAsStringSync('');
    String? picked;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SubtitleFileBrowser(
            startDir: season.path,
            top: top.path,
            onPicked: (p) => picked = p,
          ),
        ),
      ),
    );
    expect(find.text('Show / Season 1'), findsOneWidget);
    await t.tap(find.text('E1.fr.srt'));
    expect(picked?.replaceAll(r'\', '/'), endsWith('/Show/Season 1/E1.fr.srt'));
    final up = find.byKey(const ValueKey('sub-file-up'));
    await t.tap(up);
    await t.pump();
    expect(find.text('Show'), findsOneWidget);
    await t.tap(up);
    await t.pump();
    // The top itself: nothing above it and no path.
    expect(up, findsNothing);
    expect(find.text('Show'), findsOneWidget);
    expect(find.textContaining(top.path), findsNothing);
  });

  testWidgets('the main buttons have the accent of the palette (BUG-151)', (
    t,
  ) async {
    _surface(t, const Size(1280, 720));
    await _open(t, _Harness());
    expect(PaTokens.theme.colorScheme.primary, PaTokens.accent);
    expect(
      Theme.of(t.element(find.byKey(const ValueKey('osd'))))
          .colorScheme
          .primary,
      PaTokens.accent,
    );
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('I opens «Information» and closes it (BUG-150)', (t) async {
    _surface(t, const Size(1280, 720));
    final h = await _open(t, _Harness());
    final s = h.state(t);
    await _key(t, LogicalKeyboardKey.keyI);
    expect(s.osd.panel, OsdPanel.info);
    await _key(t, LogicalKeyboardKey.keyI);
    expect(s.osd.panel, OsdPanel.none);
    await t.pumpWidget(const SizedBox());
  });

  test('«Load from file…» starts in the folder of the film (BUG-143)', () {
    String? dir(String uri) => localFolderOf(uri)?.replaceAll(r'\', '/');
    expect(dir('C:/Films/Dune (2021)/Dune.mkv'), 'C:/Films/Dune (2021)');
    expect(dir('/films/Dune/Dune.mkv'), '/films/Dune');
    expect(dir('https://nas/films/Dune.mkv'), isNull);
    expect(dir('smb://nas/films/Dune.mkv'), isNull);
    if (Platform.isWindows) {
      expect(dir(r'C:\Films\Dune\Dune.mkv'), 'C:/Films/Dune');
      expect(dir('file:///C:/Films/Dune/Dune.mkv'), 'C:/Films/Dune');
    }
  });

  testWidgets('the video tab switches the video stream', (t) async {
    _surface(t, const Size(1280, 720));
    final h = _Harness();
    h.engine.openVideoTracks = const [_main, _lite];
    await _open(t, h);
    h.state(t).osd.openPanel(OsdPanel.video);
    await t.pumpAndSettle();
    expect(find.text('3840×2160 · hevc · 23.976 fps'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('video-2')));
    await t.pumpAndSettle();
    expect(h.engine.calls, contains('video:2'));
    expect(h.engine.state.value.videoTrack, _lite);
    // Not remembered for the series: streams differ between files.
    expect(h.memories, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the video tab switches the angle of a disc title', (t) async {
    // PLAY-017: each angle of a Blu-ray title is its own list of clips.
    _surface(t, const Size(1280, 720));
    const a1 = 'edl://%10%/d/1.m2ts;%10%/d/2.m2ts';
    const a2 = 'edl://%10%/d/1.m2ts;%10%/d/3.m2ts';
    final h = _Harness(
      request: const PlayRequest(
        uri: a1,
        title: 'Disc',
        subtitles: [],
        angles: [a1, a2],
      ),
    );
    await _open(t, h);
    h.engine.advance(const Duration(minutes: 5));
    await t.pump();
    h.state(t).osd.openPanel(OsdPanel.video);
    await t.pumpAndSettle();
    expect(find.text('Angle'), findsOneWidget);
    expect(find.text('Angle 2'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('angle-1')));
    await t.pumpAndSettle();
    expect(h.engine.uris, [a2]);
    expect(h.engine.calls.last, startsWith('open:1:0:300000:'));
    expect(h.state(t).request.uri, a2);
    expect(h.state(t).request.angles, [a1, a2]);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a title without angles has no angle rows', (t) async {
    _surface(t, const Size(1280, 720));
    final h = _Harness();
    await _open(t, h);
    h.state(t).osd.openPanel(OsdPanel.video);
    await t.pumpAndSettle();
    expect(find.text('Angle'), findsNothing);
    expect(find.byKey(const ValueKey('angle-0')), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('one video stream is shown, with the zoom modes', (t) async {
    _surface(t, const Size(1280, 720));
    final h = _Harness();
    h.engine.openVideoTracks = const [_main];
    await _open(t, h);
    h.state(t).osd.openPanel(OsdPanel.video);
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('video-current')), findsOneWidget);
    expect(find.byKey(const ValueKey('video-1')), findsNothing);
    await t.tap(find.byKey(const ValueKey('zoom-fill')));
    await t.pumpAndSettle();
    expect(h.state(t).zoom.value, VideoZoom.fill);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the subtitles tab changes size, height and background', (
    t,
  ) async {
    _surface(t, const Size(1280, 900));
    final h = await _open(t, _Harness());
    h.state(t).osd.openPanel(OsdPanel.subtitles);
    await t.pumpAndSettle();
    Future<void> tap(String key) async {
      await t.ensureVisible(find.byKey(ValueKey(key)));
      await t.pumpAndSettle();
      await t.tap(find.byKey(ValueKey(key)));
      await t.pumpAndSettle();
    }

    // BUG-442: each row is an element of its own for a screen reader.
    expect(
      t.getSemantics(find.text('Background: system')).label,
      'Background: system',
    );
    expect(t.getSemantics(find.text('Text size')).label, 'Text size\nSystem');
    expect(find.text('System'), findsOneWidget);
    // The first step leaves the system style at the normal size.
    await tap('sub-size-more');
    expect(h.settings.value.useSystemStyle, isFalse);
    expect(h.settings.value.scale, 1.0);
    await tap('sub-size-more');
    expect(h.settings.value.scale, 1.25);
    expect(find.text('125 %'), findsOneWidget);
    await tap('sub-size-less');
    await tap('sub-size-less');
    expect(h.settings.value.scale, 0.75);

    await tap('sub-height-more');
    expect(h.settings.value.position, closeTo(0.10, 1e-9));
    await tap('sub-height-less');
    await tap('sub-height-less');
    expect(h.settings.value.position, closeTo(0.06, 1e-9));

    await tap('sub-background');
    expect(h.settings.value.background, SubtitleBackground.translucent);
    expect(find.text('Background: translucent'), findsOneWidget);
    // The panel stays open while the style is tuned.
    expect(h.state(t).osd.panel, OsdPanel.subtitles);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('no quick style without a way to store it', (t) async {
    _surface(t, const Size(1280, 720));
    final h = _Harness();
    h.engine
      ..openAudioTracks = const [_en]
      ..embeddedSubtitles = const [_subEn];
    await t.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          request: h.request,
          onProgress: (_, _) {},
          engineFactory: ({bool video = true}) => h.engine,
          captionStyleLoader: () async => null,
          subtitleSettings: h.settings,
        ),
      ),
    );
    await t.pump(const Duration(seconds: 2));
    h.state(t).osd.openPanel(OsdPanel.subtitles);
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('sub-size-more')), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  // ROADMAP UI-014 «done when»: a track chosen for a series is kept and
  // applied to the next episode.
  testWidgets('tracks picked in the tabs carry over to the next episode', (
    t,
  ) async {
    _surface(t, const Size(1920, 1080));
    final h = _Harness(
      tv: true,
      loadNext: () async => UpNextItem(
        request: const PlayRequest(
          uri: '/tv/e2.mkv',
          title: 'E2',
          subtitles: [],
          seriesKey: 's1',
        ),
        onProgress: (_, _) {},
      ),
    );
    await _open(t, h);
    final s = h.state(t);
    s.osd.openPanel(OsdPanel.audio);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('audio-2')));
    await t.pumpAndSettle();
    s.osd.openPanel(OsdPanel.audio);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('tab-subtitles')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('sub-5')));
    await t.pumpAndSettle();
    final remembered = h.memories.last;
    expect(remembered.$1, 's1');
    expect(remembered.$2.audio!.language, 'rus');
    expect(remembered.$2.choice!.language, 'eng');

    // The next file lists its tracks in another order and with other ids.
    h.engine
      ..openAudioTracks = const [
        MediaTrack(id: '7', language: 'eng', isDefault: true),
        MediaTrack(id: '8', language: 'rus'),
      ]
      ..embeddedSubtitles = const [
        MediaTrack(id: '9', language: 'rus'),
        MediaTrack(id: '10', language: 'eng'),
      ];
    h.engine.finish();
    await t.pump();
    s.upNext.playNow();
    await t.pump();
    await t.pump(const Duration(seconds: 2));
    expect(s.request.title, 'E2');
    expect(h.engine.state.value.audioTrack!.id, '8');
    expect(h.engine.state.value.subtitleTrack!.id, '10');

    // A new player for the next episode (the app opened it from the
    // library) starts with what the app stored for the series.
    await t.pumpWidget(const SizedBox());
    final next = _Harness(
      tv: true,
      request: PlayRequest(
        uri: '/tv/e3.mkv',
        title: 'E3',
        subtitles: const [],
        seriesKey: 's1',
        subtitleMemory: remembered.$2,
      ),
    );
    await _open(t, next);
    expect(next.engine.state.value.audioTrack, _ru);
    expect(next.engine.state.value.subtitleTrack, _subEn);
    await t.pumpWidget(const SizedBox());
  });
}

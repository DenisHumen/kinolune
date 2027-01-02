// SPDX-License-Identifier: MPL-2.0
//
// Behaviour of the music pages in «glass and light» (DSN-054): the page of
// what plays grows out of the mini player and follows a finger back; an
// album lands in its page; a library being read is not called empty, one
// that failed can be read again; on a TV the album under the remote lights
// the page; the words on the lit page keep their contrast.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/features/music/music_queue_store.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/music/music_pages.dart';
import 'package:kinolune/screens/music/music_widgets.dart';
import 'package:kinolune/screens/music/player_covers.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/shell/film_route.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/liquid_tabs.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart'
    show CoverSwap, FocusIconButton, NowPlayingScreen, ScrollFade;

import 'support/test_app.dart';

Finder _key(String k) => find.byKey(ValueKey(k));

Future<AppServices> _playing() async {
  final s = await demoServices();
  final tracks = await libraryMusic(s.library).musicTracks().first;
  await s.music.play([for (final x in tracks.take(3)) musicRequest(x)]);
  return s;
}

Future<void> _done(WidgetTester t, AppServices s) async {
  s.music.pause();
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

/// A library whose music comes when the test says so.
class _Slow extends FakeLibrary {
  _Slow(super.items) : super.items();

  final feed = StreamController<List<MusicTrack>>.broadcast();
  int asked = 0;

  @override
  Stream<List<MusicTrack>> musicTracks() {
    asked++;
    return feed.stream;
  }
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('the page grows out of the mini player, the cover flies', (
    t,
  ) async {
    setSurface(t, const Size(390, 844));
    final s = await _playing();
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.phone, section: Section.music),
    );
    await settle(t);
    await t.tap(_key('bar-title'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 16));
    final landing = find.byType(FilmLanding);
    expect(landing, findsOneWidget);
    // On the way its place in the page is empty: one cover, not two.
    await t.pump(const Duration(milliseconds: 80));
    bool shown() => t
        .widget<Visibility>(
          find.descendant(of: landing, matching: find.byType(Visibility)).first,
        )
        .visible;
    expect(shown(), isFalse);
    await settle(t, 12);
    expect(shown(), isTrue);
    expect(find.byType(NowPlayingScreen), findsOneWidget);
    expect(_key('now-playing-bar').hitTestable(), findsNothing);
    await _done(t, s);
  });

  testWidgets('the rows of an album come after its cover', (t) async {
    setSurface(t, const Size(390, 844));
    final s = await demoServices();
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.phone, section: Section.music),
    );
    await settle(t);
    await t.tap(_key('music-section-albums'));
    await settle(t, 14);
    await t.tap(find.text('Nocturne Avenue').first);
    await t.pump();
    await t.pump(const Duration(milliseconds: 60));
    // The nearest fade above a row of the page.
    double rows() => t
        .widget<SliverFadeTransition>(
          find
              .ancestor(
                of: find.text('After Hours', skipOffstage: false),
                matching: find.byType(SliverFadeTransition),
              )
              .first,
        )
        .opacity
        .value;
    expect(rows(), 0);
    await settle(t, 14);
    expect(rows(), 1);
    await _done(t, s);
  });

  testWidgets('a phone on its side: the button stands beside the cover', (
    t,
  ) async {
    setSurface(t, const Size(844, 390));
    final s = await demoServices();
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.phone, section: Section.music),
    );
    await settle(t);
    final cover = t.getRect(_key('cover-hero-art'));
    final play = t.getRect(_key('music-hero-play'));
    expect(play.left, greaterThan(cover.right));
    expect(play.bottom, lessThanOrEqualTo(cover.bottom + 24));
    await _done(t, s);
  });

  testWidgets('a phone on its side: the words of an album stand beside it', (
    t,
  ) async {
    setSurface(t, const Size(844, 390));
    final s = await demoServices();
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.phone, section: Section.music),
    );
    await settle(t);
    await t.tap(_key('music-section-albums'));
    await settle(t, 14);
    await t.tap(find.text('Nocturne Avenue').first);
    await settle(t, 20);
    final cover = t.getRect(find.byType(FilmLanding).first);
    final title = t.getRect(_key('music-header-title'));
    expect(title.left, greaterThan(cover.right));
    expect(title.top, lessThan(cover.bottom));
    // One row of buttons, not a wide one over a second row.
    expect(t.getSize(_key('detail-actions')).height, lessThan(70));
    await _done(t, s);
  });

  testWidgets('a finger pulls the page back; let go early it stays', (t) async {
    setSurface(t, const Size(390, 844));
    final s = await _playing();
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.phone, section: Section.music),
    );
    await settle(t);
    await t.tap(_key('bar-title'));
    await settle(t, 14);
    Future<void> pull(double by) async {
      final g = await t.startGesture(t.getCenter(find.byType(CoverSwap).last));
      for (var i = 0; i < 10; i++) {
        await g.moveBy(Offset(0, by / 10));
        await t.pump(const Duration(milliseconds: 40));
      }
      // Held still: no fling.
      await t.pump(const Duration(milliseconds: 300));
      await g.moveBy(const Offset(0, .1));
      await g.up();
      await settle(t, 14);
    }

    await pull(120);
    expect(find.byType(NowPlayingScreen), findsOneWidget);
    await pull(420);
    expect(find.byType(NowPlayingScreen), findsNothing);
    expect(_key('now-playing-bar'), findsOneWidget);
    expect(s.music.current, isNotNull, reason: 'the music goes on');
    await _done(t, s);
  });

  testWidgets('being read is not «No music yet»; an error can be retried', (
    t,
  ) async {
    setSurface(t, const Size(1280, 800));
    final demo = FakeLibrary.demo(scanStepDelay: Duration.zero);
    final library = _Slow(await demo.tracks().first);
    final s = await demoServices(library: library);
    await t.pumpWidget(testApp(s, section: Section.music));
    await settle(t);
    expect(_key('cover-shelf-shape'), findsOneWidget);
    expect(_key('music-empty-sources'), findsNothing);

    final asked = library.asked;
    library.feed.addError(StateError('disk'));
    await settle(t, 4);
    expect(_key('cover-shelf-shape'), findsNothing);
    await t.tap(_key('music-retry'));
    await settle(t, 4);
    expect(library.asked, greaterThan(asked));

    library.feed.add(const []);
    await settle(t, 4);
    expect(_key('music-empty-sources'), findsOneWidget);
    await _done(t, s);
  });

  testWidgets('TV: the album under the remote takes the large place', (
    t,
  ) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    final s = await demoServices();
    // Two albums were listened to, one after the other.
    final tracks = await libraryMusic(s.library).musicTracks().first;
    for (final album in ['Nocturne Avenue', 'Analog Dawn']) {
      await libraryMusic(s.library)
          .recordTrackPlay(tracks.firstWhere((x) => x.item.album == album).id);
    }
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.tv, section: Section.music),
    );
    await settle(t);
    String title() => t.widget<Text>(_key('cover-hero-title')).data!;
    Finder over(String words) =>
        find.descendant(of: _key('music-hero'), matching: find.text(words));
    final first = title();
    expect(over('Last played'), findsOneWidget);
    for (var i = 0; i < 6 && title() == first; i++) {
      await pressKey(
        t,
        i < 4 ? LogicalKeyboardKey.arrowDown : LogicalKeyboardKey.arrowRight,
      );
      await settle(t, 6);
    }
    expect(title(), isNot(first));
    // Only one album is the last one.
    expect(over('Last played'), findsNothing);
    expect(over('Recently played'), findsOneWidget);
    await _done(t, s);
  });

  testWidgets('TV: a deleted album leaves the large place', (t) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    final s = await demoServices();
    final library = s.library as FakeLibrary;
    final tracks = await library.musicTracks().first;
    for (final album in ['Nocturne Avenue', 'Analog Dawn']) {
      await library.recordTrackPlay(
        tracks.firstWhere((x) => x.item.album == album).id,
      );
    }
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.tv, section: Section.music),
    );
    await settle(t);
    String title() => t.widget<Text>(_key('cover-hero-title')).data!;
    final first = title();
    for (var i = 0; i < 6 && title() == first; i++) {
      await pressKey(
        t,
        i < 4 ? LogicalKeyboardKey.arrowDown : LogicalKeyboardKey.arrowRight,
      );
      await settle(t, 6);
    }
    final lit = title();
    expect(lit, isNot(first));
    await library.deleteMedia([
      for (final x in tracks)
        if (x.item.album == lit) x.id,
    ], permanent: false);
    await settle(t, 8);
    expect(title(), isNot(lit), reason: 'nothing of it is left to play');
    await _done(t, s);
  });

  testWidgets('TV: the devices button is one of the player bar', (t) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    final s = await _playing();
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.tv, section: Section.music),
    );
    await settle(t);
    await t.tap(_key('nav-tv-playing'));
    await settle(t, 20);
    final queue = _key('np-show-queue');
    FocusIconButton look(Finder f) => t.widget<FocusIconButton>(f);
    expect(look(_key('music-handoff-button')).size, look(queue).size);
    expect(look(_key('music-handoff-button')).iconSize, look(queue).iconSize);
    // And the remote comes to it on the way to the queue.
    bool on() => Focus.of(
      t.element(
        find.descendant(
          of: _key('music-handoff-button'),
          matching: find.byIcon(Icons.devices_outlined),
        ),
      ),
    ).hasPrimaryFocus;
    for (var i = 0; i < 8 && !on(); i++) {
      await pressKey(t, LogicalKeyboardKey.arrowRight);
    }
    expect(on(), isTrue);
    await _done(t, s);
  });

  testWidgets('TV: the remote goes from the bar into the queue', (t) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    final s = await _playing();
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.tv, section: Section.music),
    );
    await settle(t);
    await t.tap(_key('nav-tv-playing'));
    await settle(t, 20);
    await t.tap(_key('np-show-queue'));
    await settle(t, 20);
    String? on() {
      String? key;
      FocusManager.instance.primaryFocus!.context!.visitAncestorElements((e) {
        if (e.widget.key case final ValueKey<String> k) key = k.value;
        return key == null;
      });
      return key;
    }

    // It opens at its first song (BUG-769).
    expect(on(), startsWith('queue-'));
    // Down to the bar; from there the line, then the nearest row, not the
    // tabs over the list.
    for (var i = 0; i < 12 && on()!.startsWith('queue-'); i++) {
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      await settle(t, 2);
    }
    for (var i = 0; i < 2 && !on()!.startsWith('np-'); i++) {
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      await settle(t, 2);
    }
    expect(on(), startsWith('np-'));
    for (var i = 0; i < 2 && !on()!.startsWith('queue-'); i++) {
      await pressKey(t, LogicalKeyboardKey.arrowUp);
      await settle(t, 6);
    }
    expect(on(), startsWith('queue-'));
    // BUG-825: and over the songs the tab that is open.
    for (var i = 0; i < 12 && on()!.startsWith('queue-'); i++) {
      await pressKey(t, LogicalKeyboardKey.arrowUp);
      await settle(t, 2);
    }
    expect(on(), 'np-tab-queue');
    await _done(t, s);
  });

  testWidgets('TV: a chapter under the remote stands clear of the edge', (
    t,
  ) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    await t.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            height: 300,
            child: ScrollFade(
              child: ListView(
                children: [
                  for (var i = 0; i < 30; i++)
                    TextButton(
                      key: ValueKey('row-$i'),
                      onPressed: () {},
                      child: Text('$i'),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    final list = t.getRect(find.byType(ScrollFade));
    Future<Rect> press(LogicalKeyboardKey k, int times) async {
      for (var i = 0; i < times; i++) {
        await t.sendKeyEvent(k);
        await settle(t, 8);
      }
      return FocusManager.instance.primaryFocus!.rect;
    }

    await press(LogicalKeyboardKey.tab, 1);
    expect(
      (await press(LogicalKeyboardKey.arrowDown, 14)).bottom,
      lessThanOrEqualTo(list.bottom - 39),
    );
    expect(
      (await press(LogicalKeyboardKey.arrowUp, 8)).top,
      greaterThanOrEqualTo(list.top + 39),
    );
    // The first row has nothing before it.
    expect((await press(LogicalKeyboardKey.arrowUp, 8)).top, list.top + 5);
  });

  test('a playlist shows four covers of its music, or one', () {
    LibraryItem track(int i, String? cover) => LibraryItem(
      id: '$i',
      kind: ItemKind.track,
      title: 'Track $i',
      artist: 'Artist',
      album: 'Album $i',
      posterUrl: cover,
      filePath: '/music/$i.flac',
      addedAt: DateTime(2026),
    );
    expect(playlistCovers([track(1, null), track(2, '')]), isEmpty);
    expect(
      [
        for (final c in playlistCovers([
          for (final (i, u) in ['a', 'a', null, 'b', 'c'].indexed) track(i, u),
        ]))
          c.url,
      ],
      ['a'],
      reason: 'three different ones do not fill the square',
    );
    expect(
      [
        for (final c in playlistCovers([
          for (final (i, u) in ['a', 'b', 'a', 'c', 'd', 'e'].indexed)
            track(i, u),
        ]))
          c.url,
      ],
      ['a', 'b', 'c', 'd'],
    );
  });

  testWidgets('on the way a cover never covers the words beside it', (t) async {
    setSurface(t, const Size(1440, 900));
    final s = await demoServices();
    await t.pumpWidget(testApp(s, section: Section.music));
    await settle(t);
    await t.tap(_key('music-section-albums'));
    await settle(t, 14);
    await t.tap(find.text('Tides & Tunnels').first);
    await t.pump();
    await t.pump(const Duration(milliseconds: 16));
    final title = _key('music-header-title');
    final landing = find.byType(FilmLanding);
    final rest = t.getRect(landing);
    var seen = 0;
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 30));
      final v = ModalRoute.of(t.element(title))!.animation!.value;
      if (v >= 1) break;
      seen++;
      // The gap between them is the one of the page at rest.
      final at = t.getRect(title).left;
      expect(at, greaterThan(rest.right - .5), reason: 'v = $v');
    }
    expect(seen, greaterThan(3));
    await settle(t, 14);
    expect(t.getRect(title).left, closeTo(rest.right + 40, 1));
    await _done(t, s);
  });

  testWidgets('a tablet: a finger pulls the page back too', (t) async {
    setSurface(t, const Size(1112, 834));
    final s = await _playing();
    await t.pumpWidget(testApp(s, section: Section.music));
    await settle(t);
    await t.tap(_key('bar-title'));
    await settle(t, 14);
    expect(find.byType(NowPlayingScreen), findsOneWidget);
    final g = await t.startGesture(t.getCenter(find.byType(CoverSwap).last));
    for (var i = 0; i < 10; i++) {
      await g.moveBy(const Offset(0, 45));
      await t.pump(const Duration(milliseconds: 40));
    }
    await g.up();
    await settle(t, 14);
    expect(find.byType(NowPlayingScreen), findsNothing);
    await _done(t, s);
  });

  testWidgets('the name of an artist opens the page as the picture does', (
    t,
  ) async {
    setSurface(t, const Size(1280, 800));
    final s = await demoServices();
    await t.pumpWidget(testApp(s, section: Section.music));
    await settle(t);
    await t.tap(_key('music-section-artists'));
    await settle(t, 6);
    await t.tap(find.text('Mara Quill'));
    await settle(t, 14);
    expect(find.byType(ArtistScreen), findsOneWidget);
    await _done(t, s);
  });

  testWidgets('the chosen section comes to the middle of a long row', (
    t,
  ) async {
    setSurface(t, const Size(360, 720));
    final s = await demoServices();
    s.locale.value = const Locale('ru');
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.phone, section: Section.music),
    );
    await settle(t);
    // The one cut by the edge.
    await t.tapAt(Offset(350, t.getCenter(_key('music-section-artists')).dy));
    await settle(t, 14);
    final tabs = t.widgetList<LiquidTab>(find.byType(LiquidTab));
    final chosen = tabs.singleWhere((x) => x.selected);
    expect(chosen.key, isNot(const ValueKey('music-tab-home')));
    final at = t.getRect(find.byWidget(chosen));
    expect(at.left, greaterThan(16));
    expect(at.right, lessThan(344));
    await _done(t, s);
  });

  test('nearly white words keep 4.5:1 on the lit page', () {
    // The brightest grey page the ceiling allows.
    final ceiling = PlayingRoom.ceiling;
    expect(ceiling, inInclusiveRange(.03, .075));
    var v = 0.0;
    Color page() => Color.from(alpha: 1, red: v, green: v, blue: v);
    while (page().computeLuminance() < ceiling) {
      v += .002;
    }
    final words = Color.alphaBlend(
      KColors.onArt.withValues(alpha: .76),
      page(),
    ).computeLuminance();
    expect(
      (words + .05) / (page().computeLuminance() + .05),
      greaterThanOrEqualTo(4.5),
    );
  });
}

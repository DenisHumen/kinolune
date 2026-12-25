// SPDX-License-Identifier: MPL-2.0
//
// UI-080: the players on a half-open iPhone Duo — the picture (the cover) on
// one side of the fold, the controls on the other, and nothing starts anew
// when the device folds, opens or closes.
import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

const _outer = Size(466, 678);
const _inner = Size(669, 951);
const _laptop = Rect.fromLTRB(0, 455, 669, 495);
const _book = Rect.fromLTRB(455, 0, 495, 669);

final _iOS = TargetPlatformVariant.only(TargetPlatform.iOS);

void _screen(WidgetTester t, Size size, [Rect? fold]) {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  t.view.displayFeatures = [
    if (fold != null)
      DisplayFeature(
        bounds: fold,
        type: DisplayFeatureType.fold,
        state: DisplayFeatureState.postureHalfOpened,
      ),
  ];
  addTearDown(t.view.reset);
}

Rect _rect(WidgetTester t, String key) => t.getRect(find.byKey(ValueKey(key)));

Future<int Function()> _openFilm(WidgetTester t) async {
  var engines = 0;
  await t.pumpWidget(
    MaterialApp(
      home: PlayerScreen(
        request: const PlayRequest(uri: '/media/movie.mkv', title: 'Movie'),
        onProgress: (_, _) {},
        engineFactory: ({bool video = true}) {
          engines++;
          return FakePlayerEngine(loadedDuration: const Duration(minutes: 30));
        },
      ),
    ),
  );
  await t.pump(const Duration(milliseconds: 300));
  return () => engines;
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 1));
}

void main() {
  testWidgets('film: the picture above the fold, the controls below', (
    t,
  ) async {
    _screen(t, _inner);
    final engines = await _openFilm(t);
    final state = t.state(find.byType(PlayerScreen));
    final made = engines();
    expect(_rect(t, 'osd-video-box'), Offset.zero & _inner);

    _screen(t, _inner, _laptop);
    await t.pump();
    expect(_rect(t, 'osd-video-box'), const Rect.fromLTRB(0, 0, 669, 455));
    for (final key in ['osd-title', 'osd-play', 'osd-scrubber']) {
      expect(_rect(t, key).top, greaterThanOrEqualTo(495), reason: key);
    }

    _screen(t, _inner.flipped, _book);
    await t.pump();
    expect(_rect(t, 'osd-video-box'), const Rect.fromLTRB(0, 0, 455, 669));
    for (final key in ['osd-title', 'osd-play', 'osd-scrubber']) {
      expect(_rect(t, key).left, greaterThanOrEqualTo(495), reason: key);
    }

    _screen(t, _outer);
    await t.pump();
    expect(_rect(t, 'osd-video-box'), Offset.zero & _outer);
    // The same film goes on.
    expect(t.state(find.byType(PlayerScreen)), same(state));
    expect(engines(), made);
    await _close(t);
  }, variant: _iOS);

  testWidgets('film: the bar below the fold does not lift the subtitles', (
    t,
  ) async {
    _screen(t, _inner, _laptop);
    final engine = FakePlayerEngine(
      loadedDuration: const Duration(minutes: 30),
    );
    await t.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          request: const PlayRequest(uri: '/media/movie.mkv', title: 'Movie'),
          onProgress: (_, _) {},
          engineFactory: ({bool video = true}) => engine,
        ),
      ),
    );
    await t.pump(const Duration(milliseconds: 300));
    final osd = t.state<PlayerScreenState>(find.byType(PlayerScreen)).osd;
    await engine.setSubtitleTrack(const MediaTrack(id: '1', language: 'eng'));
    engine.showSubtitle(['A line']);
    osd.hide();
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    final low = _rect(t, 'subtitle-window');
    expect(low.bottom, lessThanOrEqualTo(_laptop.top));

    osd.show();
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(_rect(t, 'subtitle-window'), low);

    // On a flat screen the line stands above the bar (BUG-288).
    _screen(t, _inner);
    await t.pump();
    osd.show();
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(
      _rect(t, 'subtitle-window').bottom,
      lessThan(_rect(t, 'osd-bar').top),
    );
    await _close(t);
  }, variant: _iOS);

  testWidgets('film: an Android foldable keeps the whole screen', (t) async {
    _screen(t, _inner, _laptop);
    await _openFilm(t);
    expect(_rect(t, 'osd-video-box'), Offset.zero & _inner);
    await _close(t);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('music: the title and the buttons keep off the fold', (t) async {
    final music = MusicPlayerController(
      engineFactory: ({bool video = true}) => FakePlayerEngine(),
    );
    await music.play([
      for (var i = 0; i < 4; i++)
        PlayRequest(uri: '/music/$i.flac', title: 'Track $i', artist: 'Artist'),
    ]);
    music.next();
    _screen(t, _inner, _laptop);
    await t.pumpWidget(MaterialApp(home: NowPlayingScreen(controller: music)));
    await t.pump(const Duration(milliseconds: 500));
    expect(_rect(t, 'np-title').top, greaterThanOrEqualTo(_laptop.bottom));
    expect(_rect(t, 'np-play').top, greaterThanOrEqualTo(_laptop.bottom));

    // The queue opens over the fold. It is the same one on every page: its
    // History tab stays.
    await t.tap(find.byKey(const ValueKey('np-show-queue')));
    await t.pump();
    await t.pump(const Duration(seconds: 2));
    expect(_rect(t, 'np-tab-history').bottom, lessThanOrEqualTo(_laptop.top));
    await t.tap(find.byKey(const ValueKey('np-tab-history')));
    await t.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('np-history')), findsOneWidget);

    _screen(t, _inner.flipped, _book);
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('np-history')), findsOneWidget);
    expect(_rect(t, 'np-title').left, greaterThanOrEqualTo(_book.right));
    expect(_rect(t, 'np-play').left, greaterThanOrEqualTo(_book.right));
    expect(_rect(t, 'np-tab-history').right, lessThanOrEqualTo(_book.left));

    // The camera at the side leaves less than 900 px.
    t.view.padding = const FakeViewPadding(left: 59);
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(_rect(t, 'np-title').left, greaterThanOrEqualTo(_book.right));
    expect(_rect(t, 'np-play').left, greaterThanOrEqualTo(_book.right));
    expect(_rect(t, 'np-tab-history').right, lessThanOrEqualTo(_book.left));
    await _close(t);
  }, variant: _iOS);
}

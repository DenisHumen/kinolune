// SPDX-License-Identifier: MPL-2.0
//
// DSN-075: subtitles for the part heard again after a skip back on a TV.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/src/video/tv/tv_captions.dart';
import 'package:pa_player/testing.dart';

const _en = MediaTrack(id: '1', language: 'eng');
const _enSdh = MediaTrack(id: '2', language: 'en', hearingImpaired: true);
const _enForced = MediaTrack(id: '3', language: 'en', forced: true);
const _ru = MediaTrack(id: '4', language: 'rus');

void main() {
  group('which track', () {
    MediaTrack? pick(
      List<MediaTrack> tracks, {
      String? audio,
      bool sdh = false,
    }) => captionsAfterSkipTrack(
      tracks,
      audioLanguage: audio,
      languages: const ['ru', 'uk'],
      sdhFirst: sdh,
    );

    test('the language of the audio, then of the person, then none', () {
      expect(pick([_ru, _en], audio: 'en'), _en);
      expect(pick([_ru, _enForced], audio: 'en'), _ru);
      expect(pick([_enForced], audio: 'en'), isNull);
      expect(pick([_en], audio: 'ja'), isNull);
      expect(pick([_ru]), _ru);
    });

    test('for the hard of hearing only where they come first', () {
      expect(pick([_enSdh, _en], audio: 'en'), _en);
      expect(pick([_en, _enSdh], audio: 'en', sdh: true), _enSdh);
      expect(pick([_enSdh], audio: 'en'), _enSdh);
    });
  });

  group('when', () {
    late List<String> chosen;
    late CaptionsAfterSkip captions;
    setUp(() {
      chosen = [];
      captions = CaptionsAfterSkip(
        pick: (_) => _en,
        select: (t) => chosen.add(t.id),
      );
    });
    EngineState at(int seconds, [MediaTrack? track]) =>
        const EngineState().copyWith(
          position: Duration(seconds: seconds),
          subtitleTrack: track,
        );
    Duration s(int seconds) => Duration(seconds: seconds);

    test('one stretch: to two seconds past the place of the first skip', () {
      captions.skip(at(100), s(90));
      expect(chosen, ['1']);
      // The engine has not told of the track yet.
      captions.tick(at(100));
      captions.tick(at(90, _en));
      captions.skip(at(91, _en), s(81));
      captions.tick(at(95, _en));
      captions.tick(at(101, _en));
      expect(chosen, ['1']);
      captions.tick(at(102, _en));
      expect(chosen, ['1', MediaTrack.off.id]);
      expect(captions.active, isFalse);
    });

    test('what a person chose is left alone', () {
      captions.skip(at(100, _enForced), s(90));
      captions.skip(at(100, _ru), s(90));
      expect(chosen, isEmpty);
      captions.skip(at(100, MediaTrack.off), s(90));
      captions.tick(at(90, _en));
      captions.tick(at(92, _ru));
      captions.tick(at(110, _ru));
      expect(chosen, ['1']);
    });

    test('forward, and far back, is not a line somebody missed', () {
      captions.skip(at(100), s(110));
      captions.skip(at(1000), s(100));
      expect(chosen, isEmpty);
      captions.skip(at(1000), s(990));
      captions.skip(at(990, _en), s(400));
      expect(chosen, ['1', MediaTrack.off.id]);
    });

    test('a skip forward past the stretch ends it', () {
      captions.skip(at(100), s(90));
      captions.tick(at(91, _en));
      captions.skip(at(92, _en), s(102));
      expect(chosen, ['1', MediaTrack.off.id]);
    });
  });

  for (final on in [false, true]) {
    testWidgets('the remote on a TV, the setting ${on ? 'on' : 'off'}', (
      t,
    ) async {
      final engine = FakePlayerEngine(loadedDuration: const Duration(hours: 1))
        ..embeddedSubtitles = const [_en];
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(960, 540);
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            request: const PlayRequest(uri: '/films/a.mkv', title: 'A'),
            engineFactory: ({bool video = true}) => engine,
            tvLayout: true,
            captionsAfterSkip: on,
            onProgress: (_, _) {},
            subtitleLanguages: const ['en'],
          ),
        ),
      );
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      final screen = t.state<PlayerScreenState>(find.byType(PlayerScreen));
      await screen.selectSubtitle(MediaTrack.off);
      engine.seek(const Duration(minutes: 10));
      await t.pump(const Duration(seconds: 6));
      engine.calls.clear();
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await t.pump();
      expect(engine.calls.contains('sub:1'), on);
      if (on) {
        // The track first: the lines are read from the new place at once.
        expect(
          engine.calls.indexOf('sub:1'),
          lessThan(engine.calls.indexWhere((c) => c.startsWith('seek'))),
        );
        engine.seek(const Duration(minutes: 10, seconds: 3));
        await t.pump();
        expect(engine.state.value.subtitleTrack?.isOff, isTrue);
      }
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 5));
    });
  }
}

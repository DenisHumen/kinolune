// SPDX-License-Identifier: MPL-2.0
//
// PLAY-017 (ADR-0140): the REAL app on Linux and on an Android emulator
// plays generated discs from a network share: a Blu-ray image with two
// angles, one whose film is a single clip, a disc folder and a DVD image.
// Every one opens in the standard player (on Android with «Плеер: Media3
// (бета)» chosen too), its time moves, and the player knows the languages
// of the disc's streams, the chapters and the angles.
//
// Not for CI. Make the clips and the discs with tools/qa/media/discs.sh,
// share them over Samba, then:
//
//   flutter test integration_test/disc_live_test.dart -d <device> \
//     --dart-define=PA_E2E_SMB=smb://10.0.2.2:<port>/<share> \
//     --dart-define=PA_E2E_SMB_USER=<user> --dart-define=PA_E2E_SMB_PASS=<pass>
//
// Lines starting with `E2E ` are for the runner.

import 'dart:io' show Platform;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:kinolune/config.dart';
import 'package:kinolune/integration/android_player.dart';
import 'package:kinolune/main.dart' as app;
import 'package:kinolune/screens/playback.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' show PlayerScreen, PlayerScreenState;

const _smb = String.fromEnvironment('PA_E2E_SMB');
const _user = String.fromEnvironment('PA_E2E_SMB_USER');
const _pass = String.fromEnvironment('PA_E2E_SMB_PASS');

typedef _Disc = ({
  String title,
  List<String> audio,
  int subtitles,
  int chapters,
  int angles,
  int seconds,
});

const _blurayAudio = ['eng', 'rus', 'ukr'];

const List<_Disc> _discs = [
  (
    title: 'Two Angles',
    audio: _blurayAudio,
    subtitles: 2,
    chapters: 4,
    angles: 2,
    seconds: 240,
  ),
  (
    title: 'One Clip',
    audio: _blurayAudio,
    subtitles: 2,
    chapters: 3,
    angles: 0,
    seconds: 180,
  ),
  (
    title: 'Disc Folder',
    audio: _blurayAudio,
    subtitles: 2,
    chapters: 4,
    angles: 2,
    seconds: 240,
  ),
  (
    title: 'Old Dvd',
    audio: ['en', 'ru'],
    subtitles: 1,
    chapters: 2,
    angles: 0,
    seconds: 180,
  ),
];

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('discs play with every track, chapter and angle', (t) async {
    expect(_smb, isNotEmpty, reason: 'pass --dart-define=PA_E2E_SMB=…');
    final errorBuilder = ErrorWidget.builder;
    addTearDown(() => ErrorWidget.builder = errorBuilder);
    AppConfig.askNotifications = false;
    await app.main(const []);
    final root = find.byType(Navigator);
    for (var i = 0; i < 120 && root.evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 500));
    }
    final context = t.element(root.first);
    final services = Services.read(context);
    if (Platform.isAndroid) {
      await services.setAndroidPlayer(AndroidPlayer.media3);
    }
    final source = await services.createSource(
      SourceDraft(
        type: SourceType.smb,
        name: 'Discs e2e',
        address: _smb,
        username: _user,
        password: _pass,
      ),
    );
    await services.scan(sourceId: source.id);

    // An emulator without a GPU decodes slowly: up to two minutes a step.
    Future<void> until(bool Function() done, String what) async {
      for (var i = 0; i < 480 && !done(); i++) {
        await t.pump(const Duration(milliseconds: 100));
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 150)),
        );
      }
      expect(done(), isTrue, reason: what);
    }

    for (final disc in _discs) {
      final found = await services.library.search(disc.title);
      expect(found, isNotEmpty, reason: 'the scan found no "${disc.title}"');
      final done = playVideo(context, found.first);
      final player = find.byType(PlayerScreen);
      await until(() => player.evaluate().isNotEmpty, '${disc.title}: player');
      final screen = t.state<PlayerScreenState>(player);
      final state = screen.engine.state;
      await until(
        () =>
            state.value.error != null ||
            state.value.position > const Duration(seconds: 1),
        '${disc.title}: plays',
      );
      expect(state.value.error, isNull);
      await until(
        () =>
            state.value.audioTracks.length == disc.audio.length &&
            state.value.audioTracks.every((a) => a.language != null),
        '${disc.title}: languages, got '
        '${[for (final a in state.value.audioTracks) a.language]}',
      );
      // ignore: avoid_print
      print(
        'E2E ${disc.title}: ${state.value.duration.inSeconds} s, audio '
        '${[for (final a in state.value.audioTracks) a.language]}, subtitles '
        '${[for (final s in state.value.subtitleTracks) s.language]}, chapters '
        '${screen.request.chapters?.length}, angles '
        '${screen.request.angles.length}, '
        '${state.value.videoWidth}x${state.value.videoHeight}',
      );
      expect([for (final a in state.value.audioTracks) a.language], disc.audio);
      expect(state.value.subtitleTracks, hasLength(disc.subtitles));
      expect(screen.request.chapters, hasLength(disc.chapters));
      expect(screen.request.angles, hasLength(disc.angles));
      expect(state.value.duration.inSeconds, closeTo(disc.seconds, 3));

      if (disc.angles > 1) {
        // The last minute differs between the angles; the place is kept.
        await screen.engine.seek(const Duration(seconds: 200));
        await until(
          () => state.value.position >= const Duration(seconds: 200),
          '${disc.title}: seek',
        );
        await screen.selectAngle(screen.request.angles.last);
        final changed = Stopwatch()..start();
        await until(
          () =>
              state.value.error != null ||
              state.value.position >= const Duration(seconds: 201),
          '${disc.title}: the second angle plays on from the same place',
        );
        expect(state.value.error, isNull);
        // ignore: avoid_print
        print(
          'E2E ${disc.title}: angle 2 at ${state.value.position} '
          'after ${changed.elapsed.inSeconds} s',
        );
      }
      Navigator.of(t.element(player), rootNavigator: true).pop();
      for (var i = 0; i < 8; i++) {
        await t.pump(const Duration(milliseconds: 250));
      }
      await t.runAsync(() => done);
    }
  });
}

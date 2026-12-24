// SPDX-License-Identifier: MPL-2.0
//
// BUG-291: a video that is not a title of the library («Open with», the file
// browser, «Мои видео», a personal library) plays with the viewer's settings
// and gives the music back.
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/integration/player.dart';
import 'package:kinolune/platform/app_links.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

void main() {
  for (final (form, size) in [
    (FormFactor.desktop, const Size(1280, 800)),
    (FormFactor.tv, const Size(960, 540)),
  ]) {
    testWidgets('a file from outside on ${form.name}', (t) async {
      setSurface(t, size, dpr: form == FormFactor.tv ? 2 : 1);
      final s = await demoServices();
      final track = (await libraryMusic(s.library).musicTracks().first).first;
      await s.music.play([
        PlayRequest(uri: track.item.playbackUri, title: track.item.title),
      ]);
      await t.pumpWidget(testApp(s, formFactor: form));
      await settle(t);
      final shell = t.state<AppShellState>(find.byType(AppShell));
      openAppLink(shell, const FileLink('/films/a.mkv')).ignore();
      await settle(t);

      final player = t.widget<PlayerScreen>(find.byType(PlayerScreen));
      expect(player.request.uri, '/films/a.mkv');
      expect(player.tvLayout, form == FormFactor.tv);
      expect(player.trackPolicy, s.trackPolicy.value);
      expect(player.audioProcessing, same(s.audioProcessing));
      expect(player.onAudioProcessing, isNotNull);
      expect(player.onSubtitleSettings, isNotNull);
      expect(player.sleepTimer, same(s.sleepTimer));
      expect(player.filmHaptics, isTrue);
      expect(s.music.playing, isFalse);

      Navigator.of(t.element(find.byType(PlayerScreen))).pop();
      await settle(t);
      expect(find.byType(PlayerScreen), findsNothing);
      await t.tap(find.byKey(const ValueKey('music-resume')));
      await settle(t, 4);
      expect(s.music.playing, isTrue);
      s.music.pause();
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }
}

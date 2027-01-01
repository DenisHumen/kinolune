// SPDX-License-Identifier: MPL-2.0
//
// BUG-427: the graphics device is gone. The film is paused, so that its place
// is saved, and the next start gets what opens it again.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/integration/player.dart';
import 'package:kinolune/platform/app_links.dart';
import 'package:kinolune/platform/graphics_lost.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/tv_mode/tv_mode.dart';
import 'package:kinolune/twitch/twitch_watch_remote.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

Future<(AppServices, LibraryItem)> _open(WidgetTester t) async {
  setSurface(t, const Size(1280, 800));
  final s = await demoServices();
  await t.pumpWidget(testApp(s));
  await settle(t);
  final film = (await s.library.movies().first).firstWhere(
    (i) => i.unplayable == null,
  );
  final shell = t.state<AppShellState>(find.byType(AppShell));
  openAppLink(shell, PlayLink(film.id)).ignore();
  await settle(t);
  expect(find.byType(PlayerScreen), findsOneWidget);
  return (s, film);
}

Future<void> _close(WidgetTester t) async {
  Navigator.of(t.element(find.byType(PlayerScreen))).pop();
  await settle(t);
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

void main() {
  testWidgets('a film that plays goes on, paused meanwhile', (t) async {
    final (s, film) = await _open(t);
    final engine = s.handoff.engine!;
    await engine.play();
    await settle(t, 2);
    expect(engine.state.value.playing, isTrue);

    final args = (await t.runAsync(() => startAgainWith(s)))!;
    expect(args, [AppLink.play(film.id)]);
    expect(engine.state.value.playing, isFalse);
    expect((AppLink.fromArguments(args).single as PlayLink).id, film.id);
    await _close(t);
  });

  testWidgets('a paused film waits on its page', (t) async {
    final (s, film) = await _open(t);
    await s.handoff.engine!.pause();
    await settle(t, 2);
    expect(await t.runAsync(() => startAgainWith(s)), [AppLink.item(film.id)]);
    await _close(t);
  });

  testWidgets('with nothing open nothing opens, a live stream does', (t) async {
    setSurface(t, const Size(1280, 800));
    final s = await demoServices();
    await t.pumpWidget(testApp(s));
    await settle(t);
    expect(await t.runAsync(() => startAgainWith(s)), isEmpty);

    s.twitchWatch.startWatching(const TwitchWatchState(login: 'somebody'));
    final args = (await t.runAsync(() => startAgainWith(s)))!;
    expect(
      (AppLink.fromArguments(args).single as TwitchLiveLink).login,
      'somebody',
    );
    s.twitchWatch.stopWatching();
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  test('the arguments for the app itself are no links', () {
    expect(
      AppLink.fromArguments([kTvModeArgument, kFullWindowArgument]),
      isEmpty,
    );
  });
}

// SPDX-License-Identifier: MPL-2.0
//
// The shell of a TV and of the TV mode of a computer (moved out of
// app_shell.dart by DSN-061): the page fills the screen, the sections and
// the tools float over it, what plays stands in the corner. How it looks
// belongs to DSN-064; where the focus goes stays with [AppShellState].

import 'package:material_ui/material_ui.dart';

import '../../shell/app_shell.dart';
import '../../shell/mini_player_space.dart';
import '../../integration/player.dart';
import 'tv_back.dart';
import 'tv_hold_hint.dart';
import 'tv_top_bar.dart';

class TvLayout extends StatelessWidget {
  const TvLayout({super.key, required this.shell, required this.content});

  final AppShellState shell;
  final Widget content;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return TvBack(
      back: shell.back,
      child: Scaffold(
        key: const ValueKey('nav-top-menu'),
        floatingActionButtonLocation: MiniPlayerSpace.location,
        floatingActionButton: MiniPlayerSpace(
          height: shell.miniHeight,
          gap: 24,
        ),
        // DSN-053: the picture fills the screen and the menu floats over it.
        body: Stack(
          children: [
            Positioned.fill(
              child: MediaQuery(
                data: media.copyWith(
                  padding: media.padding.copyWith(top: TvTopBar.bottom),
                ),
                child: Focus(
                  canRequestFocus: false,
                  skipTraversal: true,
                  onKeyEvent: shell.tvPageKey,
                  child: TvHoldHint(
                    child: ClearOfMiniPlayer(
                      height: shell.miniHeight,
                      gap: 24,
                      child: content,
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              height: TvTopBar.bottom + TvTopBar.shade,
              child: TvTopBar(shell: shell),
            ),
            Positioned(
              right: 40,
              bottom: 24,
              child: Focus(
                focusNode: shell.tvMini,
                onKeyEvent: shell.tvMiniKey,
                child: PlayerBarHeight(
                  height: shell.miniHeight,
                  child: const ShellMiniPlayer(
                    maxWidth: 420,
                    style: MiniPlayerStyle.tv,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

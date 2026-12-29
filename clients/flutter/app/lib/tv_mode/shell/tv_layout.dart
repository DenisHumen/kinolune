// SPDX-License-Identifier: MPL-2.0
//
// The shell of a TV and of the TV mode of a computer (moved out of
// app_shell.dart by DSN-061): the page fills the screen, the sections and
// the tools float over it, what plays stands in the corner. How it looks
// belongs to DSN-064; where the focus goes stays with [AppShellState].

import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../../network/network_panel.dart';
import '../../os_update/os_update_ui.dart';
import '../../shell/app_shell.dart';
import '../../shell/glass_nav_bar.dart';
import '../../shell/mini_player_space.dart';
import '../../integration/player.dart';
import '../../theme/kinolune_theme.dart';
import '../../widgets/logo.dart';
import 'tv_clock.dart';

class TvLayout extends StatelessWidget {
  const TvLayout({super.key, required this.shell, required this.content});

  final AppShellState shell;
  final Widget content;

  static const _top = 16.0;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final media = MediaQuery.of(context);
    final bar = GlassNavBar.heightOf(d);
    final tabs = [
      for (final s in shell.menuSections)
        if (s != Section.search && s != Section.settings) s,
    ];
    final tools = [Section.search, Section.settings];
    final at = tabs.indexOf(shell.section);
    final tool = tools.indexOf(shell.section);
    GlassNavItem item(Section s) => GlassNavItem(
      icon: barIcon(s),
      label: s.label(l),
      focusNode: shell.menuFocus[s],
      autofocus: s == shell.section,
      onTap: () => shell.select(s),
      onFocus: (f) {
        if (f && shell.section != s) shell.select(s);
      },
    );
    return Scaffold(
      key: const ValueKey('nav-top-menu'),
      floatingActionButtonLocation: MiniPlayerSpace.location,
      floatingActionButton: MiniPlayerSpace(height: shell.miniHeight, gap: 24),
      // DSN-053: the picture fills the screen and the menu floats over it.
      body: Stack(
        children: [
          Positioned.fill(
            child: MediaQuery(
              data: media.copyWith(
                padding: media.padding.copyWith(top: _top + bar),
              ),
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onKeyEvent: shell.tvPageKey,
                child: ClearOfMiniPlayer(
                  height: shell.miniHeight,
                  gap: 24,
                  child: content,
                ),
              ),
            ),
          ),
          BarShade(over: shell.barsOver, height: _top + bar + 40),
          Positioned(
            left: d.pageInsets.left,
            right: d.pageInsets.right,
            top: _top,
            child: Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onKeyEvent: shell.tvMenuKey,
              child: FocusTraversalGroup(
                child: Row(
                  children: [
                    Expanded(
                      child: GlassNavBar(
                        back: shell.barsBack,
                        lead: 130,
                        logo: const KinoluneLogo(size: 22, onPicture: true),
                        tabs: [for (final s in tabs) item(s)],
                        tools: [for (final s in tools) item(s)],
                        selectedTab: at < 0 ? null : at,
                        selectedTool: tool < 0 ? null : tool,
                      ),
                    ),
                    // DIST-032 / DIST-036: Kinolune OS update, Wi-Fi and
                    // network (Linux).
                    const SystemStatusButtons(
                      network: NetworkStatusButton(size: 20),
                    ),
                    const SizedBox(width: 6),
                    // DSN-064: the quick menu, with the way out of the mode.
                    const TvClockButton(),
                  ],
                ),
              ),
            ),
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
    );
  }
}

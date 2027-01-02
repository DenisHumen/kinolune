// SPDX-License-Identifier: MPL-2.0
//
// «Оформление» (DSN-030): «Уменьшить прозрачность» — liquid glass becomes
// opaque panels without blur and the drifting light under pages goes out,
// on every screen at once (app.dart passes it to PaGlassSettings). The
// system high-contrast flag does the same without this setting.
// DSN-031 (ADR-0232 №5): three values — «Как в системе» (default: the
// system «reduce transparency» flag on iOS, iPadOS, macOS and Windows; off
// on Android and Linux), «Вкл», «Выкл».
// «Приглушать просмотренное» (UI-068): cards of watched titles are a little
// greyer until focused (widgets/watched_dim.dart); on by default.
// «Просмотренное в конце списка» (UI-069): the sections and smart shelves
// list fully watched titles last (the core sorts); off by default.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../platform/desktop_panel.dart';
import '../platform/system_transparency.dart';
import '../services/app_services.dart';
import '../services/settings_group.dart';
import '../shell/breakpoints.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/settings_tiles.dart';
import 'palette_settings.dart';

/// A wide window can keep its sections at its side.
bool hasSidebarChoice(BuildContext context) =>
    !KDensity.of(context).isTv &&
    WindowSize.of(context).index >= WindowSize.expanded.index;

class AppearanceSettingsSection extends StatelessWidget {
  const AppearanceSettingsSection({super.key});

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    return SettingsSection(
      key: const ValueKey('settings-section-appearance'),
      icon: Icons.blur_on_rounded,
      title: l.settingsAppearanceTitle,
      children: [
        // A TV has it with its mode, as «Вид стекла».
        if (!KDensity.of(context).isTv)
          ValueListenableBuilder<ReduceTransparencyMode>(
            valueListenable: services.reduceTransparencyMode,
            builder: (context, mode, _) =>
                SettingsChoiceTile<ReduceTransparencyMode>(
                  // Options: `settings-reduce-transparency-<0|1|2>` (system,
                  // on, off).
                  key: const ValueKey('settings-reduce-transparency'),
                  icon: Icons.opacity_rounded,
                  title: l.settingsReduceTransparency,
                  hint: l.settingsReduceTransparencySubtitle,
                  value: mode,
                  options: ReduceTransparencyMode.values,
                  label: (m) => switch (m) {
                    ReduceTransparencyMode.system =>
                      l.settingsReduceTransparencySystem,
                    ReduceTransparencyMode.on => l.settingsReduceTransparencyOn,
                    ReduceTransparencyMode.off =>
                      l.settingsReduceTransparencyOff,
                  },
                  onChanged: (m) =>
                      unawaited(services.setReduceTransparencyMode(m)),
                ),
          ),
        // DSN-053: where a wide window keeps its sections.
        if (hasSidebarChoice(context))
          ValueListenableBuilder<bool>(
            valueListenable: services.navSidebar,
            builder: (context, on, _) => SettingsSwitchTile(
              key: const ValueKey('settings-nav-sidebar'),
              icon: Icons.view_sidebar_outlined,
              title: l.settingsNavSidebar,
              subtitle: l.settingsNavSidebarSubtitle,
              value: on,
              onChanged: services.setNavSidebar,
            ),
          ),
        ValueListenableBuilder<bool>(
          valueListenable: services.dimWatched,
          builder: (context, on, _) => SettingsSwitchTile(
            key: const ValueKey('settings-dim-watched'),
            icon: Icons.visibility_outlined,
            title: l.settingsDimWatched,
            subtitle: l.settingsDimWatchedSubtitle,
            value: on,
            onChanged: services.setDimWatched,
          ),
        ),
        ValueListenableBuilder<bool>(
          valueListenable: services.watchedLast,
          builder: (context, on, _) => SettingsSwitchTile(
            key: const ValueKey('settings-watched-last'),
            icon: Icons.low_priority_rounded,
            title: l.settingsWatchedLast,
            subtitle: l.settingsWatchedLastSubtitle,
            value: on,
            onChanged: services.setWatchedLast,
          ),
        ),
        // DSN-078: only where there is a panel that shows them.
        if (DesktopPanel.present)
          ValueListenableBuilder<bool>(
            valueListenable: services.desktopPanel,
            builder: (context, on, _) => SettingsSwitchTile(
              key: const ValueKey('settings-desktop-panel'),
              icon: Icons.call_to_action_outlined,
              title: l.settingsDesktopPanel,
              subtitle: l.settingsDesktopPanelSubtitle,
              value: on,
              onChanged: services.setDesktopPanel,
            ),
          ),
        // DSN-036: palettes side by side, only with «Дополнительно» of the
        // «Язык и интерфейс» group open (DSN-029, ADR-0232).
        ValueListenableBuilder<Set<SettingsGroup>>(
          valueListenable: services.advancedSettingsGroups,
          builder: (context, open, _) => open.contains(SettingsGroup.interface)
              ? const PaletteCompareTile()
              : const SizedBox.shrink(),
        ),
      ],
    );
  }
}

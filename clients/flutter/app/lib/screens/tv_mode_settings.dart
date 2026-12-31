// SPDX-License-Identifier: MPL-2.0
//
// «Режим ТВ» (TV-005): on a computer open or leave it, open it on start; there
// and on a TV box what belongs to the TV alone (DSN-073).

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../platform/system_transparency.dart';
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import '../tv_mode/tv_mode.dart';
import '../widgets/settings_tiles.dart';

class TvModeSettingsSection extends StatelessWidget {
  const TvModeSettingsSection({super.key});

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final services = Services.of(context);
    final tv = services.tvMode;
    return ListenableBuilder(
      listenable: Listenable.merge([
        tv,
        tv.onStart,
        tv.livingStills,
        tv.captionsAfterSkip,
        tv.denseHome,
        services.reduceTransparencyMode,
      ]),
      builder: (context, _) => SettingsSection(
        key: const ValueKey('settings-section-tv-mode'),
        icon: Icons.tv_rounded,
        title: l.tvModeTitle,
        children: [
          if (tv.supported)
            SettingsTile(
              key: const ValueKey('settings-tv-mode'),
              icon: tv.on ? Icons.close_fullscreen_rounded : Icons.tv_rounded,
              title: tv.on ? l.tvModeLeave : l.tvModeOpen,
              onTap: tv.toggle,
            ),
          // BUG-257: for a television far away.
          const InterfaceSizeTile(),
          // DSN-074.
          SettingsChoiceTile<int>(
            key: const ValueKey('settings-tv-ambient'),
            icon: Icons.nightlight_outlined,
            title: l.tvAmbientAfter,
            value: tv.ambientMinutes,
            options: TvMode.ambientChoices,
            label: (m) => m == 0 ? l.settingsTrailersNever : l.formatMinutes(m),
            onChanged: tv.setAmbientMinutes,
          ),
          SettingsChoiceTile<bool>(
            key: const ValueKey('settings-tv-home'),
            icon: Icons.view_agenda_outlined,
            title: l.navHome,
            value: tv.denseHome.value,
            options: const [false, true],
            label: (dense) => dense ? l.tvHomeDense : l.tvHomeLarge,
            onChanged: tv.setDenseHome,
          ),
          SettingsSwitchTile(
            key: const ValueKey('settings-tv-living-stills'),
            icon: Icons.animation_rounded,
            title: l.tvLivingStills,
            value: tv.livingStills.value,
            onChanged: tv.setLivingStills,
          ),
          SettingsSwitchTile(
            key: const ValueKey('settings-tv-captions-after-skip'),
            icon: Icons.closed_caption_outlined,
            title: l.tvCaptionsAfterSkip,
            value: tv.captionsAfterSkip.value,
            onChanged: tv.setCaptionsAfterSkip,
          ),
          // The one switch of the glass, in the words of a TV; elsewhere it
          // is «Уменьшить прозрачность».
          if (KDensity.of(context).isTv)
            SettingsChoiceTile<ReduceTransparencyMode>(
              key: const ValueKey('settings-tv-glass'),
              icon: Icons.blur_on_rounded,
              title: l.tvGlassLevel,
              value: services.reduceTransparencyMode.value,
              options: const [
                ReduceTransparencyMode.system,
                ReduceTransparencyMode.off,
                ReduceTransparencyMode.on,
              ],
              label: (m) => switch (m) {
                ReduceTransparencyMode.system => l.tvGlassAuto,
                ReduceTransparencyMode.off => l.tvGlassFull,
                ReduceTransparencyMode.on => l.tvGlassQuiet,
              },
              onChanged: (m) =>
                  unawaited(services.setReduceTransparencyMode(m)),
            ),
          if (tv.supported)
            SettingsSwitchTile(
              key: const ValueKey('settings-tv-mode-on-start'),
              icon: Icons.power_settings_new_rounded,
              title: l.tvModeOnStart,
              value: tv.onStart.value,
              onChanged: tv.setOnStart,
            ),
        ],
      ),
    );
  }
}

/// «Размер интерфейса»: in the TV mode of a computer and on a TV box.
class InterfaceSizeTile extends StatelessWidget {
  const InterfaceSizeTile({super.key});

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final tv = Services.of(context).tvMode;
    return ListenableBuilder(
      listenable: tv,
      builder: (context, _) => SettingsChoiceTile<double>(
        key: const ValueKey('settings-tv-mode-size'),
        icon: Icons.format_size_rounded,
        title: l.tvModeSize,
        value: tv.interfaceSize,
        options: TvModeScale.sizes,
        label: (size) => l.tvModeSizeValue((size * 100).round()),
        onChanged: tv.setInterfaceSize,
      ),
    );
  }
}

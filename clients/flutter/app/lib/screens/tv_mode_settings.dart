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
import '../tv_mode/entry/tv_display_picker.dart' show tvDisplayName;
import '../tv_mode/entry/tv_displays.dart';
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
        tv.personalTab,
        tv.openOnDevice,
        tv.padOkRight,
        tv.hints,
        services.uiSounds.enabled,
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
          if (tv.displays case final displays?)
            _DisplayTile(tv: tv, displays: displays),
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
          if (services.personal != null)
            SettingsSwitchTile(
              key: const ValueKey('settings-tv-personal-tab'),
              icon: Icons.folder_special_outlined,
              title: l.tvPersonalTab,
              subtitle: l.tvPersonalTabOff,
              value: tv.personalTab.value,
              onChanged: tv.setPersonalTab,
            ),
          SettingsSwitchTile(
            key: const ValueKey('settings-tv-hints'),
            icon: Icons.lightbulb_outline_rounded,
            title: l.tvHints,
            value: tv.hints.value,
            onChanged: tv.setHints,
          ),
          // Android gives the buttons of a gamepad by itself.
          if (tv.supported)
            SettingsChoiceTile<bool>(
              key: const ValueKey('settings-tv-pad-ok'),
              icon: Icons.sports_esports_outlined,
              title: l.tvPadOk,
              value: tv.padOkRight.value,
              options: const [false, true],
              label: (right) => right ? l.tvPadOkRight : l.tvPadOkLower,
              onChanged: tv.setPadOkRight,
            ),
          // A TV box has them in a section of their own, with phones.
          if (services.soundsOfTvMode && services.uiSounds.backend.available)
            SettingsSwitchTile(
              key: const ValueKey('settings-tv-sounds'),
              icon: Icons.volume_up_rounded,
              title: l.settingsUiSoundsTitle,
              value: services.uiSounds.enabled.value,
              onChanged: services.setUiSoundsEnabled,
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
          if (tv.supported)
            SettingsSwitchTile(
              key: const ValueKey('settings-tv-open-on-device'),
              icon: Icons.cable_rounded,
              title: tv.displays == null ? l.tvOpenOnPad : l.tvOpenOnDevice,
              value: tv.openOnDevice.value,
              onChanged: tv.setOpenOnDevice,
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

/// DSN-063: the monitor of the TV mode; nothing with one monitor.
class _DisplayTile extends StatefulWidget {
  const _DisplayTile({required this.tv, required this.displays});

  final TvMode tv;
  final TvDisplays displays;

  @override
  State<_DisplayTile> createState() => _DisplayTileState();
}

class _DisplayTileState extends State<_DisplayTile> {
  List<TvDisplay> _all = const [];

  @override
  void initState() {
    super.initState();
    unawaited(
      widget.displays.list().then((all) {
        if (mounted) setState(() => _all = all);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_all.length < 2) return const SizedBox.shrink();
    final l = context.l10n;
    final chosen = widget.tv.display;
    return SettingsChoiceTile<String>(
      key: const ValueKey('settings-tv-display'),
      icon: Icons.monitor_outlined,
      title: l.tvDisplay,
      // Not chosen yet, or not there today: the one the window is on.
      value:
          (_all.where((d) => d.id == chosen).firstOrNull ??
                  _all.where((d) => d.current).firstOrNull ??
                  _all.first)
              .id,
      options: [for (final d in _all) d.id],
      label: (id) => tvDisplayName(_all.firstWhere((d) => d.id == id)),
      onChanged: widget.tv.setDisplay,
    );
  }
}

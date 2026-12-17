// SPDX-License-Identifier: MPL-2.0
//
// «Режим ТВ» (TV-005) on a computer: open or leave it, open it on start.

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../widgets/settings_tiles.dart';

class TvModeSettingsSection extends StatelessWidget {
  const TvModeSettingsSection({super.key});

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final tv = Services.of(context).tvMode;
    return ListenableBuilder(
      listenable: Listenable.merge([tv, tv.onStart]),
      builder: (context, _) => SettingsSection(
        key: const ValueKey('settings-section-tv-mode'),
        icon: Icons.tv_rounded,
        title: l.tvModeTitle,
        subtitle: l.tvModeSubtitle,
        children: [
          SettingsTile(
            key: const ValueKey('settings-tv-mode'),
            icon: tv.on ? Icons.close_fullscreen_rounded : Icons.tv_rounded,
            title: tv.on ? l.tvModeLeave : l.tvModeOpen,
            onTap: tv.toggle,
          ),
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

// SPDX-License-Identifier: MPL-2.0
//
// «Экспериментальные функции»: what is not finished yet, off until the user
// turns it on, on this device only (owner 2026-12-17). Now — achievements
// (SUB-023). The section is there only while it has something to offer.

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../widgets/settings_tiles.dart';

class ExperimentalSettingsSection extends StatelessWidget {
  const ExperimentalSettingsSection({super.key});

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final achievements = Services.of(context).achievements;
    return SettingsSection(
      key: const ValueKey('settings-section-experimental'),
      icon: Icons.science_outlined,
      title: l.settingsExperimentalTitle,
      subtitle: l.settingsExperimentalSubtitle,
      children: [
        ValueListenableBuilder<bool>(
          valueListenable: achievements.enabled,
          builder: (context, on, _) => SettingsSwitchTile(
            key: const ValueKey('settings-experimental-achievements'),
            icon: Icons.workspace_premium_outlined,
            title: l.achievementsTitle,
            subtitle: l.settingsExperimentalAchievements,
            value: on,
            onChanged: achievements.setEnabled,
          ),
        ),
      ],
    );
  }
}

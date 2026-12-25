// SPDX-License-Identifier: MPL-2.0
//
// «Экспериментальные функции»: what is not finished yet, off until the user
// turns it on, on this device only (owner 2026-12-17). Now — achievements
// (SUB-023), the Apple engine of the player (PLAY-APL-014) and the own music
// engine (MUS-011). The section is there only while it has something to offer.

import 'package:material_ui/material_ui.dart';

import '../integration/player.dart' show AppleEngine;
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../services/own_music_engine.dart';
import '../widgets/settings_tiles.dart';

class ExperimentalSettingsSection extends StatelessWidget {
  const ExperimentalSettingsSection({super.key});

  /// Whether there is anything in the section.
  static bool offered(AppServices services) =>
      services.achievements.available ||
      AppleEngine.available.value ||
      OwnMusicEngine.available;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final services = Services.of(context);
    final achievements = services.achievements;
    final music = services.ownMusicEngine;
    return SettingsSection(
      key: const ValueKey('settings-section-experimental'),
      icon: Icons.science_outlined,
      title: l.settingsExperimentalTitle,
      subtitle: l.settingsExperimentalSubtitle,
      children: [
        if (achievements.available)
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
        // Only in a build that has the engine.
        ListenableBuilder(
          listenable: Listenable.merge([
            AppleEngine.available,
            services.appleEngine,
          ]),
          builder: (context, _) => AppleEngine.available.value
              ? SettingsSwitchTile(
                  key: const ValueKey('settings-experimental-apple-engine'),
                  icon: Icons.movie_filter_outlined,
                  title: l.settingsExperimentalAppleEngine,
                  subtitle: l.settingsExperimentalAppleEngineHint,
                  value: services.appleEngine.value,
                  onChanged: services.setAppleEngine,
                )
              : const SizedBox.shrink(),
        ),
        if (OwnMusicEngine.available)
          ValueListenableBuilder<bool>(
            valueListenable: music.enabled,
            builder: (context, on, _) => SettingsSwitchTile(
              key: const ValueKey('settings-experimental-own-audio'),
              icon: Icons.graphic_eq,
              title: l.settingsExperimentalOwnAudio,
              subtitle: l.settingsExperimentalOwnAudioSubtitle,
              value: on,
              onChanged: music.setEnabled,
            ),
          ),
      ],
    );
  }
}

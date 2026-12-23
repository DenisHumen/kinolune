// SPDX-License-Identifier: MPL-2.0
//
// «Тактильная отдача» (UI-062): on phones only — the switch and the
// strength. The system «Touch feedback» / «System Haptics» switch wins: the
// native part plays nothing when it is off.
// «Вибрация в такт звуку» (PLAY-023) is there where the motor can do it.

import 'package:material_ui/material_ui.dart';
import 'package:pa_haptics/pa_haptics.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../widgets/k_slider.dart';
import '../widgets/settings_tiles.dart';

String hapticIntensityLabel(AppLocalizations l, HapticIntensity i) =>
    switch (i) {
      HapticIntensity.light => l.settingsHapticsLight,
      HapticIntensity.medium => l.settingsHapticsMedium,
      HapticIntensity.strong => l.settingsHapticsStrong,
    };

class HapticsSettingsSection extends StatelessWidget {
  const HapticsSettingsSection({super.key});

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final haptics = services.haptics;
    final l = context.l10n;
    return SettingsSection(
      key: const ValueKey('settings-section-haptics'),
      icon: Icons.vibration_rounded,
      title: l.settingsHapticsTitle,
      subtitle: l.settingsHapticsSubtitle,
      children: [
        ValueListenableBuilder<bool>(
          valueListenable: haptics.enabled,
          builder: (context, on, _) => SettingsSwitchTile(
            key: const ValueKey('settings-haptics'),
            icon: Icons.vibration_rounded,
            title: l.settingsHapticsSwitch,
            subtitle: l.settingsHapticsSwitchSubtitle,
            value: on,
            onChanged: services.setHapticsEnabled,
          ),
        ),
        ValueListenableBuilder<bool>(
          valueListenable: haptics.enabled,
          builder: (context, on, _) => !on
              ? const SizedBox.shrink()
              : ValueListenableBuilder<HapticIntensity>(
                  valueListenable: haptics.intensity,
                  builder: (context, level, _) =>
                      SettingsChoiceTile<HapticIntensity>(
                        key: const ValueKey('settings-haptics-intensity'),
                        icon: Icons.tune_rounded,
                        title: l.settingsHapticsIntensity,
                        value: level,
                        options: HapticIntensity.values,
                        label: (i) => hapticIntensityLabel(l, i),
                        onChanged: services.setHapticsIntensity,
                      ),
                ),
        ),
        const _FilmHapticsRows(),
      ],
    );
  }
}

class _FilmHapticsRows extends StatelessWidget {
  const _FilmHapticsRows();

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final film = services.filmHaptics;
    final l = context.l10n;
    return ListenableBuilder(
      listenable: film.changes,
      builder: (context, _) {
        if (!film.supported.value || !services.haptics.enabled.value) {
          return const SizedBox.shrink();
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SettingsSwitchTile(
              key: const ValueKey('settings-haptics-film'),
              icon: Icons.movie_outlined,
              title: l.settingsHapticsFilm,
              subtitle: l.settingsHapticsFilmSubtitle,
              value: film.enabled.value,
              onChanged: services.setFilmHaptics,
            ),
            if (film.enabled.value) ...[
              _StrengthRow(
                value: film.strength.value,
                onChanged: (v) => film.strength.value = v,
                onChangeEnd: services.setFilmHapticsStrength,
              ),
              SettingsSwitchTile(
                key: const ValueKey('settings-haptics-film-loud'),
                icon: Icons.volume_up_outlined,
                title: l.settingsHapticsFilmLoudOnly,
                value: film.loudOnly.value,
                onChanged: services.setFilmHapticsLoudOnly,
              ),
            ],
          ],
        );
      },
    );
  }
}

class _StrengthRow extends StatelessWidget {
  const _StrengthRow({
    required this.value,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final double value;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;

  static String _percent(double v) => '${(v * 100).round()} %';

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(l.settingsHapticsFilmStrength)),
              Text(_percent(value)),
            ],
          ),
          KSlider(
            key: const ValueKey('settings-haptics-film-strength'),
            value: value,
            min: 0.1,
            divisions: 9,
            semanticLabel: l.settingsHapticsFilmStrength,
            semanticFormatterCallback: _percent,
            onChanged: onChanged,
            onChangeEnd: onChangeEnd,
          ),
        ],
      ),
    );
  }
}

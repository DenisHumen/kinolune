// SPDX-License-Identifier: MPL-2.0
//
// SUB-023: the square picture of an achievement. Colour when unlocked, grey
// until then; rare ones glow (owner 2026-12-17: laid out like the
// achievements of Steam, with our own pictures). The same one on the page,
// on a title and in the unlock window.

import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../theme/achievement_colors.dart';
import '../theme/kinolune_theme.dart';

/// Levels whose picture glows.
bool achievementGlows(AchievementLevel level) =>
    level.index >= AchievementLevel.rare.index;

String achievementLevelName(AppLocalizations l, AchievementLevel level) =>
    switch (level) {
      AchievementLevel.common => l.achievementLevelCommon,
      AchievementLevel.uncommon => l.achievementLevelUncommon,
      AchievementLevel.rare => l.achievementLevelRare,
      AchievementLevel.epic => l.achievementLevelEpic,
      AchievementLevel.legendary => l.achievementLevelLegendary,
    };

IconData achievementSign(String name) => switch (name) {
  'anime' => Icons.auto_awesome_rounded,
  'calendar' => Icons.calendar_month_rounded,
  'cassette' => Icons.album_rounded,
  'clock' => Icons.schedule_rounded,
  'episodes' => Icons.video_library_rounded,
  'film' => Icons.movie_rounded,
  'ghost' => Icons.nights_stay_rounded,
  'globe' => Icons.public_rounded,
  'heart' => Icons.favorite_rounded,
  'hourglass' => Icons.hourglass_bottom_rounded,
  'laugh' => Icons.sentiment_very_satisfied_rounded,
  'lightning' => Icons.bolt_rounded,
  'moon' => Icons.dark_mode_rounded,
  'mountain' => Icons.terrain_rounded,
  'return' => Icons.replay_rounded,
  'rocket' => Icons.rocket_launch_rounded,
  'seasons' => Icons.layers_rounded,
  'show' => Icons.live_tv_rounded,
  'sofa' => Icons.weekend_rounded,
  'sunrise' => Icons.wb_twilight_rounded,
  'tickets' => Icons.confirmation_number_rounded,
  'vintage' => Icons.camera_roll_rounded,
  // A set newer than the app.
  _ => Icons.workspace_premium_rounded,
};

class AchievementIcon extends StatelessWidget {
  const AchievementIcon({
    super.key,
    required this.achievement,
    this.size = 64,
    this.glow = 1,
  });

  final Achievement achievement;
  final double size;

  /// Strength of a rare one's glow (the window animates it).
  final double glow;

  @override
  Widget build(BuildContext context) {
    final a = achievement;
    final color = achievementColor(a.level);
    final rare = a.unlocked && achievementGlows(a.level);
    final radius = BorderRadius.circular(size * .12);
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          borderRadius: radius,
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: a.unlocked
                ? achievementGradient(a.level)
                : [KColors.overlay(.1), KColors.overlay(.05)],
          ),
          border: Border.all(
            color: rare ? color : KColors.overlay(.14),
            width: rare ? size * .03 : 1,
          ),
          boxShadow: rare
              ? [
                  BoxShadow(
                    color: color.withValues(alpha: .55 * glow),
                    blurRadius: size * .3 * glow,
                  ),
                ]
              : null,
        ),
        child: Icon(
          a.hidden && !a.unlocked
              ? Icons.question_mark_rounded
              : achievementSign(a.icon),
          size: size * .56,
          color: a.unlocked
              ? achievementSignColor(a.level)
              : KColors.overlay(.34),
        ),
      ),
    );
  }
}

/// How much is done: a flat bar.
class AchievementBar extends StatelessWidget {
  const AchievementBar({super.key, required this.part, this.height = 6});

  final double part;
  final double height;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(height / 2),
    child: SizedBox(
      height: height,
      width: double.infinity,
      child: DecoratedBox(
        decoration: BoxDecoration(color: KColors.overlay(.1)),
        child: FractionallySizedBox(
          alignment: AlignmentDirectional.centerStart,
          widthFactor: part.clamp(0, 1),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: KColors.accent,
              borderRadius: BorderRadius.circular(height / 2),
            ),
          ),
        ),
      ),
    ),
  );
}

// SPDX-License-Identifier: MPL-2.0
//
// SUB-023: the picture of an achievement. Colour when unlocked, grey until
// then; rare ones glow (owner 2026-12-17: laid out like the achievements of
// Steam, with our own pictures). The same one on the page, on a title and in
// the unlock window. DSN-054: a disc of glass.

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaEdgeLight, PaMoonRing, PaSpectralEdge;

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

/// An achievement as a small thing of glass (DSN-054). Locked: a dim disc,
/// the ring on it is how far it is. Unlocked: light in the depth of the
/// glass; the rarer it is, the more of it gathers on the rim, up to the full
/// ring of light. The word beside it says the same, so it is not told by
/// colour alone.
class AchievementIcon extends StatelessWidget {
  const AchievementIcon({
    super.key,
    required this.achievement,
    this.size = 64,
    this.glow = 1,
    this.fresh = false,
  });

  final Achievement achievement;
  final double size;

  /// Strength of a rare one's glow (the window animates it).
  final double glow;

  /// Just unlocked: the light goes round it once.
  final bool fresh;

  @override
  Widget build(BuildContext context) {
    final a = achievement;
    final color = achievementColor(a.level);
    final rare = a.unlocked && achievementGlows(a.level);
    final disc = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: a.unlocked ? KColors.lens : KColors.overlay(.05),
        gradient: a.unlocked
            ? RadialGradient(
                center: const Alignment(0, .95),
                radius: 1.15,
                colors: [
                  color.withValues(alpha: .92),
                  color.withValues(alpha: .38),
                  Color.lerp(color, KColors.lens, .88)!,
                ],
                stops: const [0, .46, 1],
              )
            : null,
        border: a.unlocked ? null : Border.all(color: KColors.overlay(.12)),
        boxShadow: rare
            ? [
                BoxShadow(
                  color: color.withValues(alpha: .34 * glow),
                  blurRadius: size * .34 * glow,
                ),
              ]
            : null,
      ),
      child: Icon(
        a.hidden && !a.unlocked
            ? Icons.question_mark_rounded
            : achievementSign(a.icon),
        size: size * .46,
        color: a.unlocked ? KColors.onArt : KColors.overlay(.42),
      ),
    );
    final scale = size / 52;
    final Widget body;
    if (!a.unlocked) {
      body = a.need > 1 && a.have > 0
          ? PaMoonRing(
              progress: a.have / a.need,
              inset: 1.5,
              scale: scale,
              gain: .8,
              child: disc,
            )
          : disc;
    } else if (fresh || a.level == AchievementLevel.legendary) {
      body = PaMoonRing(
        greet: fresh,
        inset: size * .06,
        scale: scale * 1.15,
        child: disc,
      );
    } else {
      body = PaSpectralEdge(
        radius: size / 2,
        light: rare ? PaEdgeLight.lit : PaEdgeLight.quiet,
        scale:
            switch (a.level) {
              AchievementLevel.common => .8,
              AchievementLevel.uncommon => 1.3,
              AchievementLevel.rare => 1.1,
              _ => 1.8,
            } *
            scale,
        child: disc,
      );
    }
    return ExcludeSemantics(
      child: SizedBox.square(dimension: size, child: body),
    );
  }
}

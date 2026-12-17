// SPDX-License-Identifier: MPL-2.0
//
// SUB-023: the colours of the five levels of achievements, from quiet steel
// to gold. The same on every palette: a level is known by its colour.

import 'package:material_ui/material_ui.dart';

import '../integration/library.dart' show AchievementLevel;

Color achievementColor(AchievementLevel level) => switch (level) {
  AchievementLevel.common => const Color(0xFF9AA7B8),
  AchievementLevel.uncommon => const Color(0xFF7FC09F),
  AchievementLevel.rare => const Color(0xFF7FB0EA),
  AchievementLevel.epic => const Color(0xFFBE93EE),
  AchievementLevel.legendary => const Color(0xFFF0C25A),
};

/// The background of an unlocked one's picture.
List<Color> achievementGradient(AchievementLevel level) {
  final color = achievementColor(level);
  return [
    Color.lerp(color, Colors.black, .28)!,
    Color.lerp(color, Colors.black, .72)!,
  ];
}

/// The sign on that background.
Color achievementSignColor(AchievementLevel level) =>
    Color.lerp(achievementColor(level), Colors.white, .72)!;

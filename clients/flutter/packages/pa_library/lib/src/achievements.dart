// SPDX-License-Identifier: MPL-2.0
//
// SUB-020: achievements of the active profile. The core computes and keeps
// them on the device for everybody; what the app shows is SUB-023.

/// How rare an achievement is meant to be.
enum AchievementLevel { common, uncommon, rare, epic, legendary }

class Achievement {
  const Achievement({
    required this.id,
    required this.title,
    required this.text,
    required this.icon,
    required this.level,
    required this.have,
    required this.need,
    this.hidden = false,
    this.ladder,
    this.unlockedAt,
  });

  final String id;
  final String title;
  final String text;

  /// Icon name (`moon`); an unknown one is a medal.
  final String icon;
  final AchievementLevel level;

  /// Progress; never more than [need].
  final int have;
  final int need;

  /// Shown as «???» until unlocked.
  final bool hidden;

  /// Steps of one ladder (ten films, fifty films) share it.
  final String? ladder;
  final DateTime? unlockedAt;

  bool get unlocked => unlockedAt != null;
}

/// A library that counts achievements.
abstract interface class LibraryAchievements {
  /// All of them with the progress of the active profile, texts in
  /// [language] (`ru`, `en-US`).
  Future<List<Achievement>> achievements(String language);

  /// Those about the title of [itemId]; usually none.
  Future<List<Achievement>> itemAchievements(String itemId, String language);

  /// Unlocks what is done now: what is new and worth a banner.
  Future<List<Achievement>> checkAchievements(String language);

  /// Something that can unlock one happened: watched to the end, marked,
  /// scanned. May come often; the app thins it out.
  Stream<void> get achievementsDue;

  /// Tells the core the local time zone («at night» is the clock on the
  /// wall). On start and when the app comes back.
  void updateTimeZone(Duration offset);
}

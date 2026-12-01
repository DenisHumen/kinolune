// SPDX-License-Identifier: MPL-2.0

/// What happened in the UI (UI-062). Widgets fire an event; each platform
/// plays its own pattern for it (see the README for the table).
enum HapticEvent {
  /// A button, an icon button, a list row.
  tap,

  /// A poster or a card (softer and shorter than [tap]).
  cardTap,

  /// A switch turned on: a firm click.
  toggleOn,

  /// A switch turned off: a lighter tick.
  toggleOff,

  /// Another option picked in a list, a dialog or a segmented control.
  selection,

  /// A step of a picker: a letter of the A–Z strip, a wheel value.
  pickerTick,

  /// Another section of the app (the bottom tabs).
  pageChange,

  /// A swipe that did something: an item swiped away.
  swipe,

  /// A long press that opened a menu or started 2× playback.
  longPress,

  /// Pull-to-refresh went past its threshold.
  refresh,

  /// Something worked: a link copied, a source added.
  success,

  /// Something to be careful about: an item removed with «Отменить».
  warning,

  /// Something failed: an error screen.
  error,

  /// The playhead passed a step while scrubbing.
  scrubTick,

  /// The playhead passed a chapter start while scrubbing.
  scrubChapter,

  /// Playback started.
  play,

  /// Playback paused.
  pause;

  /// Ornamental feedback that «Уменьшить движение» (reduce motion) turns
  /// off; the rest confirms what the user did and stays.
  bool get decorative => switch (this) {
    cardTap || pageChange || swipe || scrubTick || pickerTick => true,
    _ => false,
  };

  /// The shortest gap between two of these; a faster repeat is dropped so
  /// that a fast drag does not turn into a buzz.
  Duration get minGap => switch (this) {
    scrubTick || pickerTick || selection => const Duration(milliseconds: 35),
    _ => const Duration(milliseconds: 70),
  };
}

/// «Сила отдачи» of the settings.
enum HapticIntensity {
  light,
  medium,
  strong;

  static HapticIntensity fromName(String? name) => HapticIntensity.values
      .firstWhere((i) => i.name == name, orElse: () => HapticIntensity.medium);
}

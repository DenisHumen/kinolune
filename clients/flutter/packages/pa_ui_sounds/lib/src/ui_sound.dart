// SPDX-License-Identifier: MPL-2.0

/// What happened in the interface (UI-065). The files are synthesised by
/// `design/sounds/generate.py` and live in `assets/sounds/`.
enum UiSound {
  /// The D-pad moved focus: a very soft tick, three slightly different
  /// pitches in turn.
  focus(
    ['focus.wav', 'focus_2.wav', 'focus_3.wav'],
    0,
    Duration(milliseconds: 70),
  ),

  /// Back: a page, a dialog or a row went back. The remote's Back reaches
  /// the app twice (the key, then the system's back): the second is dropped.
  back(['back.wav'], 1, Duration(milliseconds: 150)),

  /// OK / Select / Enter pressed on an element (a button that closes a
  /// dialog is a select, not a back).
  select(['select.wav'], 2),

  /// Another section or tab.
  page(['page.wav'], 3),

  /// A long press opened a context menu.
  longPress(['long_press.wav'], 4),

  /// A switch turned on.
  toggleOn(['toggle_on.wav'], 5),

  /// A switch turned off.
  toggleOff(['toggle_off.wav'], 5),

  /// Something is unavailable or failed: gentle, never harsh.
  error(['error.wav'], 6),

  /// An achievement unlocked (SUB-023): has its own setting and plays over
  /// a film too, see `UiSounds.playOver`.
  unlock(['unlock.wav'], 7),

  /// The TV mode of a computer begins, with the lights going down (DSN-073).
  lightsDown(['lights_down.wav'], 8),

  /// It ends.
  lightsUp(['lights_up.wav'], 8);

  const UiSound(
    this.files,
    this.priority, [
    this.minGap = const Duration(milliseconds: 40),
  ]);

  /// Files of this sound in `assets/sounds/` (variants played in turn).
  final List<String> files;

  /// Several sounds asked for by one key press (OK on a switch: select and
  /// toggle) play only the one of the highest priority.
  final int priority;

  /// A repeat faster than this is dropped (a held arrow).
  final Duration minGap;

  /// Asset path of [file] inside this package.
  static String asset(String file) => 'assets/sounds/$file';
}

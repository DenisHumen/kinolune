// SPDX-License-Identifier: MPL-2.0

/// Haptic feedback of Kinolune (UI-062): `Haptics.play(HapticEvent.tap)`,
/// and the vibration with the sound of a film (PLAY-023): [FilmHaptics].
library;

export 'src/backends.dart';
export 'src/film/envelope_analyzer.dart';
export 'src/film/film_haptics.dart';
export 'src/film/film_haptics_backend.dart';
export 'src/film/film_haptics_gate.dart';
export 'src/film/haptic_scheduler.dart';
export 'src/film/sound_window.dart';
export 'src/haptic_event.dart';
export 'src/haptic_on_show.dart';
export 'src/haptics.dart';

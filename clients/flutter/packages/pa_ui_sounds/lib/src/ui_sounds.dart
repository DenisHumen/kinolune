// SPDX-License-Identifier: MPL-2.0

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'backends.dart';
import 'ui_sound.dart';

/// The one place the app asks for an interface sound (UI-065). Widgets call
/// [fire] with what happened; the service decides whether to play it:
///
/// * only where it is [supported] (the app sets it: Android, any form
///   factor; the setting is on by default on TV only) and the backend
///   plays anything;
/// * only while the setting «Звуки интерфейса» is [enabled];
/// * never while [quiet] says a video is playing;
/// * several sounds asked for by one key press (OK on a switch is a select
///   and a toggle) play once, the one of the highest [UiSound.priority];
/// * a repeat faster than [UiSound.minGap] is dropped, and a focus tick
///   right after another sound too (a held arrow ticks at most ~14 times a
///   second).
class UiSounds {
  UiSounds({UiSoundsBackend? backend, DateTime Function()? clock})
    : backend = backend ?? platformUiSoundsBackend(),
      _clock = clock ?? DateTime.now {
    enabled.addListener(_maybePreload);
  }

  /// The app's service. Tests replace it (see [debugReplace]).
  static UiSounds instance = UiSounds();

  /// Replaces [instance] for a test and returns the previous one.
  @visibleForTesting
  static UiSounds debugReplace(UiSounds sounds) {
    final previous = instance;
    instance = sounds;
    return previous;
  }

  /// Fires [sound] on [instance].
  static void play(UiSound sound) => instance.fire(sound);

  final UiSoundsBackend backend;
  final DateTime Function() _clock;

  /// The setting «Звуки интерфейса»; the app sets the default by the form
  /// factor (on for TV).
  final ValueNotifier<bool> enabled = ValueNotifier(false);

  /// Whether «Звуки интерфейса» is on when the user never changed it (the
  /// app sets it: on for TV, off elsewhere).
  bool onByDefault = false;

  /// True while a video plays (the app wires the player): no sounds then.
  bool Function() quiet = _never;

  /// True while music plays where the sounds would be heard over it (a TV).
  bool Function() music = _never;

  /// Screens that play video on their own (not through [quiet]) hold the
  /// sounds off while they are open: call the returned function on close.
  VoidCallback holdQuiet() {
    _holds++;
    var released = false;
    return () {
      if (released) return;
      released = true;
      _holds--;
    };
  }

  int _holds = 0;

  bool get _silent => _holds > 0 || quiet() || music();

  bool _supported = false;
  bool _loaded = false;
  final _pending = <UiSound>[];
  final _last = <UiSound, DateTime>{};
  DateTime? _lastAny;
  int _variant = 0;

  /// The device plays interface sounds: the setting is shown and [fire]
  /// may play.
  bool get supported => _supported && backend.available;
  set supported(bool value) {
    _supported = value;
    _maybePreload();
  }

  /// Whether [fire] plays anything at all now.
  bool get active => supported && enabled.value;

  /// Plays [sound] if it is wanted now (see the class comment).
  void fire(UiSound sound) {
    if (!active || _silent) return;
    if (_pending.isEmpty) scheduleMicrotask(_flush);
    _pending.add(sound);
  }

  /// Plays [sound] at once whatever the throttle says: the switch of the
  /// setting itself. A computer has the sounds in its TV mode only, and the
  /// switch outside of it too.
  void preview(UiSound sound) {
    if (!backend.available) return;
    _load();
    unawaited(_play(sound, 0));
  }

  /// Plays [sound] at once, as a mode begins or ends: [supported] is about to
  /// change. The setting and the silence over a film hold.
  void change(UiSound sound) {
    if (!enabled.value || _silent) return;
    preview(sound);
  }

  /// Plays [sound] over a video and whatever «Звуки интерфейса» says: it has
  /// a setting of its own.
  void playOver(UiSound sound) {
    if (!supported) return;
    _load();
    unawaited(_play(sound, 0));
  }

  void _flush() {
    if (_pending.isEmpty) return;
    var sound = _pending.first;
    for (final s in _pending) {
      if (s.priority > sound.priority) sound = s;
    }
    _pending.clear();
    if (!active || _silent) return;
    final now = _clock();
    final last = _last[sound];
    if (last != null && now.difference(last) < sound.minGap) return;
    final any = _lastAny;
    if (sound == UiSound.focus &&
        any != null &&
        now.difference(any) < UiSound.focus.minGap) {
      return;
    }
    _last[sound] = now;
    _lastAny = now;
    var variant = 0;
    if (sound.files.length > 1) {
      _variant = (_variant + 1) % sound.files.length;
      variant = _variant;
    }
    unawaited(_play(sound, variant));
  }

  void _maybePreload() {
    if (supported && enabled.value) _load();
  }

  void _load() {
    if (_loaded) return;
    _loaded = true;
    unawaited(
      backend.preload().catchError((Object e) {
        debugPrint('UiSounds: preload: $e');
      }),
    );
  }

  Future<void> _play(UiSound sound, int variant) async {
    try {
      await backend.play(sound, variant);
    } catch (e) {
      debugPrint('UiSounds: ${sound.name}: $e');
    }
  }

  static bool _never() => false;
}

// SPDX-License-Identifier: MPL-2.0
//
// SUB-023: what the app does with achievements. The core counts them for
// everybody (SUB-020); this asks it to check when something could have
// changed, keeps the queue of the unlock window and the two settings.
// Showing them in full is Kinolune+ (ADR-0228 §1): without it what unlocks
// stays quiet, and where Kinolune+ is not on sale nothing is shown at all.

import 'dart:async';
import 'dart:collection';

import 'package:flutter/widgets.dart';

import '../integration/library.dart';
import '../plus/plus_availability.dart';
import '../plus/plus_store.dart';
import '../services/preferences.dart';
import '../widgets/kinolune_plus.dart';

/// The entitlement's name (`Feature::Achievements` of the core).
const kAchievementsFeature = 'achievements';

/// How much of the achievements this user sees.
enum AchievementsView {
  /// Nothing: no Kinolune+ in this build, or a library without them.
  none,

  /// Blurred shapes and the invitation to Kinolune+.
  silhouettes,
  full,
}

class AchievementsController extends ChangeNotifier
    with WidgetsBindingObserver {
  AchievementsController({
    required this.library,
    required this.preferences,
    required this.language,
    required this.kid,
    this.sound,
    this.gap = const Duration(seconds: 15),
  });

  final Library library;
  final Preferences preferences;

  /// Language of the texts (BCP 47).
  final String Function() language;

  /// The active profile is a kid's: nobody sells it anything.
  final bool Function() kid;

  /// Plays the unlock sound.
  final VoidCallback? sound;

  /// Two checks are at least this far apart: the player reports every
  /// second.
  final Duration gap;

  final ValueNotifier<bool> windowEnabled = ValueNotifier(true);
  final ValueNotifier<bool> soundEnabled = ValueNotifier(true);

  final _queue = Queue<Achievement>();
  StreamSubscription<void>? _sub;
  Timer? _timer;
  bool _checking = false;
  bool _again = false;
  bool _started = false;
  bool _disposed = false;

  LibraryAchievements? get _core => switch (library) {
    final LibraryAchievements a => a,
    _ => null,
  };

  AchievementsView get view {
    if (_core == null) return AchievementsView.none;
    if (kinolunePlusAllows(kAchievementsFeature)) return AchievementsView.full;
    return kinolunePlusLaunched && !kid()
        ? AchievementsView.silhouettes
        : AchievementsView.none;
  }

  /// What the unlock window shows now.
  Achievement? get current => _queue.firstOrNull;

  Future<void> start() async {
    final core = _core;
    if (core == null || _started || _disposed) return;
    _started = true;
    windowEnabled.value =
        await preferences.read(Preferences.achievementWindow) != 'false';
    soundEnabled.value =
        await preferences.read(Preferences.achievementSound) != 'false';
    if (!_started || _disposed) return;
    WidgetsBinding.instance.addObserver(this);
    plusEntitlements.addListener(_onPlus);
    plusAvailability.addListener(_onPlus);
    _tellTimeZone(core);
    _sub = core.achievementsDue.listen((_) => due());
    due();
  }

  void _tellTimeZone(LibraryAchievements core) =>
      core.updateTimeZone(DateTime.now().timeZoneOffset);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    // The user may have flown to another time zone.
    if (_core case final core?) _tellTimeZone(core);
    due();
  }

  void _onPlus() {
    if (view != AchievementsView.full) _queue.clear();
    if (!_disposed) notifyListeners();
  }

  /// Another profile: what waited in the queue was about the previous one.
  void profileChanged() {
    _queue.clear();
    if (!_disposed) notifyListeners();
    due();
  }

  /// Something that could unlock happened: checks now, or after [gap].
  void due() {
    if (!_started || _core == null) return;
    if (_checking || _timer != null) {
      _again = true;
      return;
    }
    unawaited(_check());
  }

  Future<void> _check() async {
    _checking = true;
    _again = false;
    var fresh = const <Achievement>[];
    try {
      fresh = await _core!.checkAchievements(language());
    } catch (e) {
      // A library that is closing or busy: the next event asks again.
      debugPrint('Achievements: $e');
    }
    _checking = false;
    if (!_started) return;
    _timer = Timer(gap, () {
      _timer = null;
      if (_again) due();
    });
    if (view == AchievementsView.full && windowEnabled.value) {
      _queue.addAll(fresh);
    }
    notifyListeners();
  }

  /// The window went away: the next one's turn.
  void shown(Achievement a) {
    if (!identical(current, a)) return;
    _queue.removeFirst();
    notifyListeners();
  }

  void playSound() {
    if (soundEnabled.value) sound?.call();
  }

  Future<List<Achievement>> all() async =>
      await _core?.achievements(language()) ?? const [];

  Future<List<Achievement>> of(String itemId) async =>
      await _core?.itemAchievements(itemId, language()) ?? const [];

  Future<void> setWindowEnabled(bool on) {
    windowEnabled.value = on;
    if (!on) {
      _queue.clear();
      notifyListeners();
    }
    return preferences.write(
      Preferences.achievementWindow,
      on ? null : 'false',
    );
  }

  Future<void> setSoundEnabled(bool on) {
    soundEnabled.value = on;
    if (on) sound?.call();
    return preferences.write(Preferences.achievementSound, on ? null : 'false');
  }

  /// The app closes or shows another library; [start] begins again.
  void stop() {
    if (!_started) return;
    _started = false;
    WidgetsBinding.instance.removeObserver(this);
    plusEntitlements.removeListener(_onPlus);
    plusAvailability.removeListener(_onPlus);
    _timer?.cancel();
    _timer = null;
    unawaited(_sub?.cancel());
    _sub = null;
    _queue.clear();
  }

  @override
  void dispose() {
    stop();
    _disposed = true;
    windowEnabled.dispose();
    soundEnabled.dispose();
    super.dispose();
  }
}

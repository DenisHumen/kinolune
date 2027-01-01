// SPDX-License-Identifier: MPL-2.0
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show WidgetBuilder;

import '../l10n/pa_player_strings.dart';
import '../play_request.dart';
import 'progress_reporter.dart';

/// What plays after the current video (the next episode), with its own
/// progress callback and the loader of the item after it, so continuous
/// playback can go on through a season.
@immutable
class UpNextItem {
  const UpNextItem({
    required this.request,
    required this.onProgress,
    this.onStart,
    this.loadNext,
    this.franchiseTitle,
    this.episode = true,
    this.picture,
  });

  /// A frame of the item, 16:9, for the card (DSN-054); null: words only.
  final WidgetBuilder? picture;

  final PlayRequest request;
  final ProgressCallback onProgress;

  /// The player went on to this item; the last one had its final report.
  final VoidCallback? onStart;
  final Future<UpNextItem?> Function()? loadNext;

  /// The name of another title of the franchise (META-044) that [request]
  /// starts: it is offered, never started by itself.
  final String? franchiseTitle;

  bool get franchise => franchiseTitle != null;

  /// [request] is an episode. False: another video of a playlist, which is
  /// not promised as «Next Episode» (BUG-689).
  final bool episode;

  /// What the player calls it.
  String headingIn(PaPlayerStrings l) => franchise
      ? l.upNextFranchise
      : episode
      ? l.nextEpisode
      : l.upNext;
}

/// State of the Up Next card.
enum UpNextPhase {
  hidden,

  /// Counting down; plays the item at zero.
  countdown,

  /// Shown without a countdown; waits for "Play now".
  offered,
}

/// The Up Next card at the end of a video (PLAY-005). Mirrors `UpNext` of
/// the core playback session (`pa-playback` `session`): with continuous
/// playback it counts [countdown] down and calls [onPlay]; "Play now" skips
/// the wait, "Cancel" hides the card; going to the background stops the
/// countdown and keeps the card.
class UpNextController extends ChangeNotifier {
  UpNextController({
    required this.onPlay,
    this.onAutoPlay,
    this.countdown = const Duration(seconds: 10),
    this.continuous = true,
  });

  final void Function(UpNextItem item) onPlay;

  /// The countdown ran out (no press): plays the item instead of [onPlay]
  /// (the sleep timer counts these, PLAY-022). Null: [onPlay].
  final void Function(UpNextItem item)? onAutoPlay;
  final Duration countdown;
  final bool continuous;

  UpNextItem? _item;
  UpNextPhase _phase = UpNextPhase.hidden;
  Duration _remaining = Duration.zero;
  Timer? _timer;

  /// [pauseCountdown] stopped it: [resumeCountdown] goes on with it.
  bool _paused = false;

  UpNextItem? get item => _item;
  UpNextPhase get phase => _phase;
  bool get visible => _phase != UpNextPhase.hidden;

  /// Time left in [UpNextPhase.countdown].
  Duration get remaining => _remaining;

  /// Whether the countdown to [item] is on, or waits for [resumeCountdown].
  bool counts(UpNextItem item) =>
      _item == item && (_phase == UpNextPhase.countdown || _paused);

  /// Shows the card for [item] (restarts the countdown).
  void show(UpNextItem item) {
    _timer?.cancel();
    _item = item;
    _paused = false;
    if (continuous && !item.franchise) {
      _remaining = countdown;
      _count();
    } else {
      _phase = UpNextPhase.offered;
    }
    notifyListeners();
  }

  void _count() {
    _phase = UpNextPhase.countdown;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  void _tick() {
    _remaining -= const Duration(seconds: 1);
    if (_remaining <= Duration.zero) {
      final item = _item;
      final auto = onAutoPlay;
      if (item == null || auto == null) {
        playNow();
        return;
      }
      hide();
      auto(item);
    } else {
      notifyListeners();
    }
  }

  /// "Play now".
  void playNow() {
    final item = _item;
    if (item == null || !visible) return;
    hide();
    onPlay(item);
  }

  /// "Cancel" (or the card is no longer relevant).
  void hide() {
    _timer?.cancel();
    _timer = null;
    _paused = false;
    if (_phase == UpNextPhase.hidden) return;
    _phase = UpNextPhase.hidden;
    notifyListeners();
  }

  /// The app went to the background: no autoplay while nobody watches.
  void stopCountdown() {
    _paused = false;
    _stop();
  }

  /// The video was paused with the card up (BUG-233): the card stays, the
  /// countdown waits for [resumeCountdown].
  void pauseCountdown() {
    if (_phase != UpNextPhase.countdown) return;
    _paused = true;
    _stop();
  }

  /// The video plays again.
  void resumeCountdown() {
    if (!_paused) return;
    _paused = false;
    _count();
    notifyListeners();
  }

  void _stop() {
    if (_phase != UpNextPhase.countdown) return;
    _timer?.cancel();
    _timer = null;
    _phase = UpNextPhase.offered;
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

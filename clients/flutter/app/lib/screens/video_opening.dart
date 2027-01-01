// SPDX-License-Identifier: MPL-2.0
//
// UI-076: a film between the press on «Смотреть» and its player. On the
// first screen it waits for the services, and the person may go elsewhere
// meanwhile: another page, another section, Back, another video. Then it
// must not open over what they are doing.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../widgets/k_waiting.dart';

/// One in the app.
class VideoOpening {
  VideoOpening._(this._what, this._still);

  /// After this long a second press tries again.
  static const _patience = Duration(seconds: 10);

  static VideoOpening? _now;

  /// A film waits for the services: Back takes the press back.
  static final ValueNotifier<bool> waits = ValueNotifier(false);

  final Object _what;
  final bool Function()? _still;
  final _since = Stopwatch()..start();
  bool _dropped = false;
  bool _gaveWay = false;
  OverlayEntry? _busy;
  Timer? _soon;

  /// Null when [what] is being opened already and is still wanted (a link
  /// opened twice calls off its first turn, BUG-272); another film takes the
  /// place of the first. [wanted]: false once whoever asked for it does not need it
  /// any more.
  static VideoOpening? of(Object what, {bool Function()? wanted}) {
    if (_now case final now?
        when now._what == what &&
            now.wanted &&
            now._since.elapsed < _patience) {
      return null;
    }
    drop(forVideo: true);
    return _now = VideoOpening._(what, wanted);
  }

  /// The person did something else: the film does not open. True when there
  /// was one waiting. [forVideo]: another video plays in its place.
  static bool drop({bool forVideo = false}) {
    final now = _now;
    if (now == null) return false;
    final waited = waits.value;
    now
      .._dropped = true
      .._gaveWay = forVideo;
    now.end();
    return waited;
  }

  /// Nobody did something else since.
  bool get wanted => !_dropped && (_still?.call() ?? true);

  /// Another video took the place: the music it paused stays paused.
  bool get gaveWay => _gaveWay;

  /// Shows that the press was heard, when it takes a while.
  void waiting(BuildContext context) {
    waits.value = true;
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    _soon = Timer(const Duration(milliseconds: 250), () {
      if (!wanted || !overlay.mounted) return;
      overlay.insert(
        _busy = OverlayEntry(
          builder: (_) => const IgnorePointer(
            child: Center(
              child: KWaiting(key: ValueKey('video-opening'), size: 44),
            ),
          ),
        ),
      );
    });
  }

  void ready() {
    _soon?.cancel();
    _busy?.remove();
    _busy?.dispose();
    _busy = null;
    if (identical(_now, this)) waits.value = false;
  }

  void end() {
    ready();
    if (identical(_now, this)) _now = null;
  }
}

/// A page opened over the one where the film was asked for (another player,
/// a detail page) drops it. Dialogs and menus do not: some come by
/// themselves, and the choice of a version is one.
///
/// What the page is cannot be seen from here (Now Playing and the remote are
/// full-screen dialogs as well as the players), so a video calls
/// [VideoOpening.drop] with `forVideo` itself, before its page: otherwise
/// the music is offered back over it.
class VideoOpeningWatch extends NavigatorObserver {
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PageRoute && previousRoute != null) VideoOpening.drop();
  }
}

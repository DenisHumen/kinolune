// SPDX-License-Identifier: MPL-2.0
//
// UI-076: a film between the press on «Смотреть» and its player. On the
// first screen it waits for the services, and the person may go elsewhere
// meanwhile: another page, another section, Back, another video. Then it
// must not open over what they are doing.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

/// One in the app.
class VideoOpening {
  VideoOpening._(this._what);

  /// After this long a second press tries again.
  static const _patience = Duration(seconds: 10);

  static VideoOpening? _now;

  /// A film waits for the services: Back takes the press back.
  static final ValueNotifier<bool> waits = ValueNotifier(false);

  final Object _what;
  final _since = Stopwatch()..start();
  bool _dropped = false;
  OverlayEntry? _busy;
  Timer? _soon;

  /// Null when [what] is being opened already; another film takes the place
  /// of the first.
  static VideoOpening? of(Object what) {
    if (_now case final now?
        when now._what == what && now._since.elapsed < _patience) {
      return null;
    }
    drop();
    return _now = VideoOpening._(what);
  }

  /// The person did something else: the film does not open. True when there
  /// was one waiting.
  static bool drop() {
    final now = _now;
    if (now == null) return false;
    final waited = waits.value;
    now._dropped = true;
    now.end();
    return waited;
  }

  /// Nobody did something else since.
  bool get wanted => !_dropped;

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
              child: CircularProgressIndicator(key: ValueKey('video-opening')),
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
class VideoOpeningWatch extends NavigatorObserver {
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PageRoute && previousRoute != null) VideoOpening.drop();
  }
}

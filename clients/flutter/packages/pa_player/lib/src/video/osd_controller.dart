// SPDX-License-Identifier: MPL-2.0
import 'dart:async';

import 'package:flutter/foundation.dart';

/// Side panels of the OSD. [audio], [subtitles] and [video] are the tabs
/// of one track panel (UI-014).
enum OsdPanel {
  none,

  /// What does not stand on the bar (DSN-047): sound, speed, picture,
  /// sleep timer, details.
  settings,
  audio,
  subtitles,
  video,
  subtitleFile,
  subtitleSearch,
  speed,
  zoom,
  chapters,
  info,

  /// The sleep timer (PLAY-022).
  sleepTimer,
}

/// Where an OSD panel opens (UI-014): next to the picture on a desktop or
/// tablet, as a bottom sheet on a phone, low above the bar on a TV, over the
/// buttons that open it (tabs a remote reaches with Up and Left/Right).
///
/// [sheet] (DSN-068): the film of a TV goes on above a low sheet, which takes
/// the place of the panel; [corner] is left to a broadcast.
enum OsdPanelPlacement { side, bottom, corner, sheet }

extension OsdPanelTabs on OsdPanel {
  /// One of the Audio · Subtitles · Video tabs.
  bool get isTrackTab =>
      this == OsdPanel.audio ||
      this == OsdPanel.subtitles ||
      this == OsdPanel.video;

  /// A page opened from [settings]: Back returns there.
  bool get isSettingsPage =>
      this == OsdPanel.speed ||
      this == OsdPanel.zoom ||
      this == OsdPanel.sleepTimer ||
      this == OsdPanel.info;

  /// A page opened from the subtitles tab ("Find subtitles", a file):
  /// Back returns to the tab.
  bool get isSubtitlePage =>
      this == OsdPanel.subtitleSearch || this == OsdPanel.subtitleFile;
}

/// Visibility logic of the player OSD: shown on interaction, auto-hidden
/// after [autoHide] while playing; stays up while paused or a panel is open.
class OsdController extends ChangeNotifier {
  OsdController({this.autoHide = const Duration(seconds: 4)});

  final Duration autoHide;
  bool _visible = true;
  bool _playing = false;
  OsdPanel _panel = OsdPanel.none;

  /// The open page was reached through [OsdPanel.settings], not by a key:
  /// Back returns there.
  bool get fromSettings => _fromSettings;
  bool _fromSettings = false;
  Timer? _timer;

  /// A pause nobody has touched for [restAfter]: a TV keeps only the ring
  /// and the time of its panel (DSN-068).
  bool get resting => _resting;
  bool _resting = false;
  Timer? _rest;
  static const restAfter = Duration(seconds: 30);

  void _restartRest() {
    _rest?.cancel();
    _resting = false;
    if (_playing || _panel != OsdPanel.none || _holdVisible || _dragging) {
      return;
    }
    _rest = Timer(restAfter, () {
      _resting = true;
      notifyListeners();
    });
  }

  bool get visible => _visible;

  /// Keeps the OSD up while a screen reader is on (UI-021): its controls
  /// must stay reachable by swiping, so the auto-hide timer does not run.
  bool get holdVisible => _holdVisible;
  bool _holdVisible = false;
  set holdVisible(bool v) {
    if (v == _holdVisible) return;
    _holdVisible = v;
    if (v) {
      show();
    } else {
      _restartTimer();
    }
  }

  /// The timeline is held: the OSD stays under the finger (BUG-729).
  bool _dragging = false;
  set dragging(bool v) {
    if (v == _dragging) return;
    _dragging = v;
    show();
  }

  OsdPanel get panel => _panel;

  /// Shows the OSD and restarts the auto-hide timer.
  void show() {
    final changed = !_visible || _resting;
    _visible = true;
    _restartTimer();
    if (changed) notifyListeners();
  }

  void hide() {
    if (_panel != OsdPanel.none || _holdVisible || _dragging) return;
    _timer?.cancel();
    if (_visible) {
      _visible = false;
      notifyListeners();
    }
  }

  void toggle() => _visible ? hide() : show();

  /// The film stands still for something of its own over it (the thread of a
  /// TV): that is no pause of the person's.
  bool quiet = false;

  /// Feed the engine's playing flag.
  set playing(bool v) {
    if (v == _playing) return;
    _playing = v;
    if (!v) {
      if (!quiet) show();
    } else {
      _restartTimer();
    }
  }

  void openPanel(OsdPanel p) {
    _fromSettings =
        p.isSettingsPage && (_panel == OsdPanel.settings || _fromSettings);
    _panel = p;
    _visible = true;
    _timer?.cancel();
    _restartRest();
    notifyListeners();
    if (p == OsdPanel.none) _restartTimer();
  }

  void closePanel() => openPanel(OsdPanel.none);

  void _restartTimer() {
    _timer?.cancel();
    _restartRest();
    if (!_playing || _panel != OsdPanel.none || _holdVisible || _dragging) {
      return;
    }
    _timer = Timer(autoHide, hide);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _rest?.cancel();
    super.dispose();
  }
}

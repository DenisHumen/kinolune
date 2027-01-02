// SPDX-License-Identifier: MPL-2.0
//
// BUG-267: what the lock screen and the media notification of a phone say of
// a film while the app asks for a PIN. They are seen without it, so the film
// goes there under the app's name: no title, no show, no poster. The same
// rule as for the remote on the lock screen
// ([ProfileController.mayLeaveApp], ADR-0255); the keys work.
//
// Linux too (DSN-078): the panel of Kinolune OS shows what plays all the
// time, and the lock screen of GNOME and KDE has it as well. There a
// children's profile is covered too, as on the panel
// ([ProfileController.mayShowOnDesktop]).
//
// Not on a Mac or Windows: the media panel is on the desk of the user who has
// just started the film. A TV has no lock screen. Music keeps its names, in
// the car too.

import 'package:flutter/foundation.dart';

import '../branding.dart';
import '../integration/player.dart' show SystemMediaSession;
import '../profiles/profile_controller.dart';

/// Keeps the titles of films out of the system's media session while
/// [profiles] says that they may not leave the app.
class SessionCover {
  SessionCover(this.profiles, {SystemMediaSession? session})
    : _session = session ?? SystemMediaSession.instance;

  final ProfileController profiles;
  final SystemMediaSession _session;
  bool _on = false;

  static bool get _seen =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.linux);

  void start() {
    if (_on || !_seen) return;
    _on = true;
    _session.coverVideo = _name;
    profiles.addListener(_session.coverChanged);
    _session.coverChanged();
  }

  void dispose() {
    if (!_on) return;
    _on = false;
    profiles.removeListener(_session.coverChanged);
    // Tear-offs of one method are equal: only its own is taken back.
    if (_session.coverVideo == _name) _session.coverVideo = null;
  }

  String? _name() {
    final shown = defaultTargetPlatform == TargetPlatform.linux
        ? profiles.mayShowOnDesktop
        : profiles.mayLeaveApp;
    return shown ? null : kAppName;
  }
}

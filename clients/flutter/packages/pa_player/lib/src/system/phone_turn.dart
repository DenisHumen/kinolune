// SPDX-License-Identifier: MPL-2.0
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// A phone turned by the app for a film, and given back to its owner.
///
/// iOS goes back to the last side it was asked for and agreed to when every
/// side is allowed again: with the rotation lock on, the whole app would stay
/// on its side after the film (BUG-737). It refuses to be asked for a side
/// the page does not allow yet. So every side is allowed first, then the
/// phone is asked to stand, if it stood before, and then it turns as its
/// owner set it. Android turns back by itself.
abstract final class PhoneTurn {
  /// Long enough for iOS to learn which sides the page allows.
  @visibleForTesting
  static const learn = Duration(milliseconds: 150);

  /// Long enough for iOS to finish the turn.
  @visibleForTesting
  static const settle = Duration(milliseconds: 900);

  static const onSide = [
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ];
  static const upright = [DeviceOrientation.portraitUp];

  static bool _stood = false;
  static bool _held = false;
  static Timer? _letGo;

  /// Turns the phone; [now] is the size of the window before the turn.
  static void hold(List<DeviceOrientation> sides, Size now) {
    // Turned again before it was given back: what was before still counts.
    if (!_held && _letGo == null) _stood = now.height >= now.width;
    _letGo?.cancel();
    _letGo = null;
    _held = true;
    unawaited(SystemChrome.setPreferredOrientations(sides));
  }

  /// The phone turns as its owner set it again.
  static void release() {
    if (!_held) return;
    _held = false;
    unawaited(SystemChrome.setPreferredOrientations(const []));
    if (!_stood || defaultTargetPlatform != TargetPlatform.iOS) return;
    _letGo = Timer(learn, () {
      unawaited(SystemChrome.setPreferredOrientations(upright));
      _letGo = Timer(settle, () {
        _letGo = null;
        unawaited(SystemChrome.setPreferredOrientations(const []));
      });
    });
  }
}

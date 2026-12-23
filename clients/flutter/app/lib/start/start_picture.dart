// SPDX-License-Identifier: MPL-2.0
//
// UI-076: what is on the screen while the library is being opened, and only
// when that takes a while (a migration after an update, a repair, a slow
// disk): a quick start goes straight to Home. The picture itself and its
// animation are DSN-058: they go into [startPicture].

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../theme/kinolune_theme.dart' show KColors;

/// A start shorter than this shows no picture: a flash is worse than none.
const startPictureAfter = Duration(milliseconds: 400);

Widget startPicture() => ColoredBox(color: KColors.bgBase);

/// Waits for [work]; calls [show] once if it is not done after [after].
Future<T> showIfSlow<T>(
  Future<T> work, {
  required void Function() show,
  Duration after = startPictureAfter,
}) async {
  final slow = Timer(after, show);
  try {
    return await work;
  } finally {
    slow.cancel();
  }
}

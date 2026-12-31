// SPDX-License-Identifier: MPL-2.0
//
// The system share menu with a text (a link) through the shell's share
// channel, `shareText`: ShareBridge.kt on Android, ShareSheet.swift on an
// iPhone, an iPad and a Mac (BUG-458). Windows and Linux have none: the
// caller copies the text instead (TWI-040 clips, UI-063 card menu).
// `shareFile` hands over a file; only on Apple systems (BUG-480).

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The share channel of the shell.
const _shareChannel = MethodChannel('app.kinolune/share');

/// Hands [text] to the system share menu; false where there is none. [title]
/// says what it is at the top of the menu of an iPhone and an iPad.
Future<bool> shareText(String text, {String? title}) async {
  final apple =
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.macOS;
  try {
    return await _shareChannel.invokeMethod<bool>(
          'shareText',
          apple ? {'text': text, 'title': ?title} : text,
        ) ??
        false;
  } on MissingPluginException {
    return false;
  } on PlatformException {
    return false;
  }
}

/// Hands the file at [path] to the system share menu of an iPhone, an iPad or
/// a Mac; false where there is none.
Future<bool> shareFile(String path) async {
  try {
    return await _shareChannel.invokeMethod<bool>('shareFile', {
          'path': path,
        }) ??
        false;
  } on MissingPluginException {
    return false;
  } on PlatformException {
    return false;
  }
}

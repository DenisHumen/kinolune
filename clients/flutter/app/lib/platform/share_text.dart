// SPDX-License-Identifier: MPL-2.0
//
// The system share menu with a text (a link) through the shell's share
// channel, `shareText`: ShareBridge.kt on Android, ShareSheet.swift on an
// iPhone, an iPad and a Mac (BUG-458). Windows and Linux have none: the
// caller copies the text instead (TWI-040 clips, UI-063 card menu).

import 'package:flutter/services.dart';

/// The share channel of the shell.
const _shareChannel = MethodChannel('app.kinolune/share');

/// Hands [text] to the system share menu; false where there is none.
Future<bool> shareText(String text) async {
  try {
    return await _shareChannel.invokeMethod<bool>('shareText', text) ?? false;
  } on MissingPluginException {
    return false;
  } on PlatformException {
    return false;
  }
}
